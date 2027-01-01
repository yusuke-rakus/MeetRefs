import AppKit
@preconcurrency import AVFoundation
import CoreMedia
import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit
import MeetDocsCore
import Speech

struct Browser: Identifiable, Hashable {
    let id: pid_t
    let name: String
    let bundleID: String

    @MainActor static func running() -> [Browser] {
        let browsers: Set<String> = [
            "com.apple.Safari", "com.apple.SafariTechnologyPreview",
            "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
            "org.chromium.Chromium", "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition",
            "com.microsoft.edgemac", "com.microsoft.edgemac.Beta", "com.brave.Browser",
            "company.thebrowser.Browser", "company.thebrowser.dia", "com.operasoftware.Opera",
            "com.vivaldi.Vivaldi", "com.kagi.kagimacOS",
        ]
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard let bundle = app.bundleIdentifier, browsers.contains(bundle) else { return nil }
            return Browser(id: app.processIdentifier, name: app.localizedName ?? bundle, bundleID: bundle)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

enum CaptureProblem: LocalizedError {
    case screenPermission, browserUnavailable, noJapaneseSpeech, audioFormat, audioInterrupted

    var errorDescription: String? {
        switch self {
        case .screenPermission:
            "「画面とシステムオーディオ収録」で Meet Docs を許可し、アプリを開き直してください。"
        case .browserUnavailable: "選んだブラウザを取得できません。ブラウザを開き直してから再試行してください。"
        case .noJapaneseSpeech: "この Mac で日本語のオンデバイス文字起こしを利用できません。"
        case .audioFormat: "音声の形式を処理できませんでした。入力機器を確認して再試行してください。"
        case .audioInterrupted: "音声取得が中断されました。ブラウザと macOS の収録設定を確認してください。"
        }
    }
}

@MainActor
final class BrowserCapture {
    static func requirePermission() throws {
        if !CGPreflightScreenCaptureAccess(), !CGRequestScreenCaptureAccess() {
            throw CaptureProblem.screenPermission
        }
    }

    private let stream: SCStream
    private let output: AudioOutput
    private var closed = false
    private(set) var microphone = false

    init(
        browser: Browser, format: AVAudioFormat, input: AsyncStream<AnalyzerInput>.Continuation,
        micInput: AsyncStream<AnalyzerInput>.Continuation,
        levels: AsyncStream<Float>.Continuation, started: @escaping @Sendable () -> Void,
        interrupted: @escaping @Sendable (CaptureProblem) -> Void
    ) async throws {
        let shareable = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        guard let app = shareable.applications.first(where: { $0.processID == browser.id }) else {
            throw CaptureProblem.browserUnavailable
        }
        let window = shareable.windows.first { $0.owningApplication?.processID == browser.id && $0.isOnScreen }
        let display = shareable.displays.first { candidate in
            guard let window else { return candidate.displayID == CGMainDisplayID() }
            return candidate.frame.intersects(window.frame)
        } ?? shareable.displays.first
        guard let display else { throw CaptureProblem.browserUnavailable }

        let filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
        output = AudioOutput(format: format, input: input, micInput: micInput, levels: levels, started: started, interrupted: interrupted)
        stream = SCStream(filter: filter, configuration: Self.configuration(microphone: false), delegate: output)
        try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: output.queue)
        try stream.addStreamOutput(output, type: .microphone, sampleHandlerQueue: output.queue)
    }

    func start() async throws {
        do {
            try await stream.startCapture()
        } catch {
            if !CGPreflightScreenCaptureAccess() { throw CaptureProblem.screenPermission }
            throw CaptureProblem.audioInterrupted
        }
        output.start()
    }

    func setMicrophone(_ enabled: Bool) async throws -> Bool {
        if !enabled { output.setMicrophone(false) }
        if enabled {
            let status = AVCaptureDevice.authorizationStatus(for: .audio)
            if status == .notDetermined {
                guard await AVCaptureDevice.requestAccess(for: .audio) else { return false }
            } else if status != .authorized { return false }
        }
        guard !closed, !Task.isCancelled else { return false }
        try await stream.updateConfiguration(Self.configuration(microphone: enabled))
        guard !closed, !Task.isCancelled else { return false }

        microphone = enabled
        return true
    }

    func confirmMicrophone(_ enabled: Bool) { output.setMicrophone(enabled) }

    func quiesce() {
        closed = true
        output.stop()
    }

    func stop() async {
        quiesce()
        try? await stream.stopCapture()
    }

    private static func configuration(microphone: Bool) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 1
        configuration.captureMicrophone = microphone
        return configuration
    }
}

private final class AudioOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    // ScreenCaptureKit callbacks, the channel buffers and the timer share this serial queue.
    let queue = DispatchQueue(label: "Meet Docs audio")
    private let micInput: AsyncStream<AnalyzerInput>.Continuation
    private var micAnalysisConverter: AVAudioConverter?
    private var confirmed: ContinuousClock.Instant?
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let levels: AsyncStream<Float>.Continuation
    private let started: @Sendable () -> Void
    private let interrupted: @Sendable (CaptureProblem) -> Void
    private let mixFormat = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    private let analysisFormat: AVAudioFormat
    private var browserConverter: AVAudioConverter?
    private var microphoneConverter: AVAudioConverter?
    private var analysisConverter: AVAudioConverter?
    private let block = 1600
    private var browserBlocks: [Int64: [Float]] = [:]
    private var microphoneBlocks: [Int64: [Float]] = [:]
    private var startPTS: Double?
    private var readyAt: ContinuousClock.Instant?
    private let clock = ContinuousClock()
    private var position: Int64 = 0
    private var timer: DispatchSourceTimer?
    private var microphoneAllowed = false
    private var stopped = false
    private var sentAudio = false

    init(
        format: AVAudioFormat, input: AsyncStream<AnalyzerInput>.Continuation,
        micInput: AsyncStream<AnalyzerInput>.Continuation,
        levels: AsyncStream<Float>.Continuation, started: @escaping @Sendable () -> Void,
        interrupted: @escaping @Sendable (CaptureProblem) -> Void
    ) {
        analysisFormat = format
        self.input = input
        self.micInput = micInput
        self.levels = levels
        self.started = started
        self.interrupted = interrupted
    }

    func start() {
        queue.async { [self] in
            guard !self.stopped else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(100), leeway: .milliseconds(15))
            timer.setEventHandler { [weak self] in self?.flush() }
            self.timer = timer
            timer.resume()
        }
    }

    func setMicrophone(_ allowed: Bool) {
        queue.sync {
            if !allowed || confirmed.map({ $0.duration(to: clock.now) > .milliseconds(300) }) == true {
                microphoneBlocks.removeAll()
                microphoneConverter = nil
            }
            confirmed = allowed ? clock.now : nil
            microphoneAllowed = allowed
        }
    }

    func stop() {
        queue.sync {
            if !stopped { flush(draining: true) }
            stopOnQueue()
        }
    }

    private func stopOnQueue() {
        stopped = true
        timer?.cancel()
        timer = nil
        browserBlocks.removeAll()
        microphoneBlocks.removeAll()
        input.finish()
        micInput.finish()
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async {
            guard !self.stopped else { return }
            self.stopOnQueue()
            self.interrupted(.audioInterrupted)
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !stopped, type == .audio || (type == .microphone && microphoneAllowed),
              sample.isValid, CMSampleBufferDataIsReady(sample) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        let count = CMSampleBufferGetNumSamples(sample)
        guard pts.isFinite, count > 0,
              let description = CMSampleBufferGetFormatDescription(sample),
              let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let format = AVAudioFormat(streamDescription: streamDescription),
              let source = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
        else { return }
        source.frameLength = source.frameCapacity
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(count),
                                                          into: source.mutableAudioBufferList) == noErr else { return }

        let mic = type == .microphone
        // Convert sample rates before placing both inputs on the shared ScreenCaptureKit timeline.
        let buffer = mic ? convertPCM(source, to: mixFormat, using: &microphoneConverter)
                         : convertPCM(source, to: mixFormat, using: &browserConverter)
        guard let buffer, let samples = buffer.floatChannelData?[0] else {
            stopOnQueue()
            interrupted(.audioFormat)
            return
        }
        if startPTS == nil {
            startPTS = pts
            readyAt = clock.now + .milliseconds(250)
        }
        guard let startPTS else { return }
        let start = Int64(((pts - startPTS) * mixFormat.sampleRate).rounded())
        let frames = UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength))
        if mic {
            place(frames, at: start, into: &microphoneBlocks)
        } else {
            place(frames, at: start, into: &browserBlocks)
        }
    }

    private func place(_ frames: UnsafeBufferPointer<Float>, at start: Int64, into blocks: inout [Int64: [Float]]) {
        let end = start + Int64(frames.count)
        let lower = max(start, position)
        let upper = min(end, position + Int64(block * 20))
        guard lower < upper else { return }
        var index = lower
        while index < upper {
            let sliceStart = index / Int64(block) * Int64(block)
            let offset = Int(index - sliceStart)
            let length = min(block - offset, Int(upper - index))
            if blocks[sliceStart] == nil { blocks[sliceStart] = [Float](repeating: 0, count: block) }
            for frame in 0..<length {
                blocks[sliceStart]?[offset + frame] = frames[Int(index - start) + frame]
            }
            index += Int64(length)
        }
    }

    private func flush(draining: Bool = false) {
        guard !stopped, let readyAt,
              let buffer = AVAudioPCMBuffer(pcmFormat: mixFormat, frameCapacity: AVAudioFrameCount(block)),
              let samples = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = buffer.frameCapacity
        let last = max(browserBlocks.keys.max() ?? -1, microphoneBlocks.keys.max() ?? -1)
        while draining ? position <= last : self.readyAt.map({ $0 <= clock.now }) == true {
            let browser = browserBlocks.removeValue(forKey: position)
            let microphone = microphoneBlocks.removeValue(forKey: position)
            // Only forward delayed mic blocks if a later observation still confirmed unmute.
            let end = (self.readyAt ?? readyAt) - .milliseconds(150)
            let verified = confirmed.map { $0 >= end && $0.duration(to: clock.now) < .milliseconds(300) } ?? false
            var level: Float = 0
            for mic in [false,true] {
                let frames = mic ? (verified ? microphone : nil) : browser
                for i in 0..<block { samples[i] = frames?[i] ?? 0 }
                level = max(level, audioMeterLevel(for: UnsafeBufferPointer(start: samples, count: block)))
                let converted = mic ? convertPCM(buffer, to: analysisFormat, using: &micAnalysisConverter)
                                    : convertPCM(buffer, to: analysisFormat, using: &analysisConverter)
                guard let converted else { stopOnQueue(); interrupted(.audioFormat); return }
                if case .dropped = (mic ? micInput : input).yield(AnalyzerInput(buffer: converted)) {
                    stopOnQueue()
                    interrupted(.audioInterrupted)
                    return
                }
            }
            if !sentAudio { started(); sentAudio = true }
            levels.yield(level)
            position += Int64(block)
            self.readyAt = self.readyAt.map { $0 + .milliseconds(100) }
        }
    }
}
