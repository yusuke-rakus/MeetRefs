import AppKit
import Foundation
import MeetDocsCore
import Observation
import Security
import Speech

struct QuestionRow: Identifiable {
    let id = UUID()
    let text: String
    let detectedAt: ContinuousClock.Instant
    let transcriptionMS: Int?
    let judgementMS: Int
    var stage: SearchStage?
    var stageSince: ContinuousClock.Instant?
    var timings: [(stage: SearchStage, milliseconds: Int)] = []
    var result: Result<Answer, SearchFailure>?
    var totalMS: Int?

    mutating func advance(to next: SearchStage?, now: ContinuousClock.Instant) {
        if let stage, let stageSince { timings.append((stage, milliseconds(stageSince.duration(to: now)))) }
        stage = next
        stageSince = next == nil ? nil : now
    }
}

func milliseconds(_ duration: Duration) -> Int {
    let parts = duration.components
    return Int(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)
}

@MainActor
enum StudioToken {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Meet Docs LM Studio",
        kSecAttrAccount as String: "local",
    ]

    static func read() -> String {
        var result: CFTypeRef?
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func store(_ token: String) -> Bool {
        if token.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let data = Data(token.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        let item = query.merging([kSecValueData as String: data]) { _, new in new }
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}

@Observable @MainActor
final class AudioMeter {
    private(set) var levels = Array(repeating: Float.zero, count: 13)

    func append(_ level: Float) {
        guard level > 0 || levels.contains(where: { $0 > 0 }) else { return }
        levels.removeFirst()
        levels.append(level)
    }

    func reset() {
        levels = Array(repeating: 0, count: levels.count)
    }
}

@Observable @MainActor
final class Meeting {
    enum Phase { case idle, starting, running, stopping, stopped }
    var browsers: [Browser] = []
    var browserID: pid_t?
    var projects: [CodexProject] = []
    var projectID = ""
    var projectName: String?
    var projectIssue = false
    var phase: Phase = .idle
    var status = ""
    var problem: String?
    var needsScreenPermission = false
    var microphone = false
    var microphoneBusy = false
    var microphoneProblem = false
    var questions: [QuestionRow] = []
    var loadingProjects = false
    let audioMeter = AudioMeter()

    @ObservationIgnored private let clock = ContinuousClock()
    @ObservationIgnored private var meetingTask: Task<Void, Never>?
    @ObservationIgnored private var microphoneTask: Task<Void, Never>?
    @ObservationIgnored private var projectsTask: Task<Void, Never>?
    @ObservationIgnored private var capture: BrowserCapture?
    @ObservationIgnored private var startedAt: ContinuousClock.Instant?

    var busy: Bool { phase == .starting || phase == .running || phase == .stopping }

    func refreshBrowsers() {
        browsers = Browser.running()
        if busy {
            if let browserID, !browsers.contains(where: { $0.id == browserID }) {
                stop(message: "対象のブラウザが終了しました。")
            }
        } else if browserID == nil || !browsers.contains(where: { $0.id == browserID }) {
            browserID = browsers.first?.id
        }
    }

    func loadProjects() {
        projectsTask?.cancel()
        projectIssue = false
        loadingProjects = true
        projectsTask = Task {
            do {
                let projects = try await Self.codex().projects()
                try Task.checkCancellation()
                self.projects = projects
                if !projects.contains(where: { $0.id == projectID }) { projectID = "" }
                loadingProjects = false
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                projectIssue = true
                loadingProjects = false
            }
        }
    }

    func start() {
        guard !busy, let browser = browsers.first(where: { $0.id == browserID }) else { return }
        phase = .starting
        problem = nil
        needsScreenPermission = false
        microphone = false
        microphoneProblem = false
        audioMeter.reset()
        questions.removeAll()
        projectName = projects.first(where: { $0.id == projectID })?.name
        startedAt = nil
        meetingTask = Task { await run(browser: browser) }
    }

    func setMicrophone(_ enabled: Bool) {
        guard phase == .running, let capture, !microphoneBusy else { return }
        microphoneBusy = true
        microphoneProblem = false
        microphoneTask = Task {
            do {
                let changed = try await capture.setMicrophone(enabled)
                guard !Task.isCancelled else { return }
                microphone = capture.microphone
                microphoneProblem = !changed
            } catch {
                guard !Task.isCancelled else { return }
                microphone = false
                if !enabled {
                    stop(message: "マイクを停止できなかったため、音声取得を終了しました。")
                } else {
                    microphoneProblem = true
                }
            }
            microphoneBusy = false
        }
    }

    func stop(message: String? = nil) {
        guard phase == .starting || phase == .running else { return }
        phase = .stopping
        status = "停止中"
        problem = message
        microphoneTask?.cancel()
        capture?.quiesce()
        meetingTask?.cancel()
    }

    func waitForStop() async { await meetingTask?.value }

    private static func codex() throws -> Codex {
        guard let schema = Bundle.main.url(forResource: "answer-schema", withExtension: "json") else {
            throw SearchFailure.unavailable
        }
        return try Codex(schema: schema)
    }

    private func run(browser: Browser) async {
        let (inputs, audio) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(40))
        let (levels, levelUpdates) = AsyncStream<Float>.makeStream(bufferingPolicy: .bufferingNewest(1))
        var recognizer: SpeechAnalyzer?
        var studio: StudioSession?
        var searches: MeetingSearch?
        var speechTask: Task<Void, Never>?
        var renderTask: Task<Void, Never>?

        do {
            status = "音声取得の権限を確認中"
            try BrowserCapture.requirePermission()
            try Task.checkCancellation()
            status = "Codex のログインを確認中"
            let codex = try Self.codex()
            try await codex.checkLogin()

            let transcriber = try await prepareSpeech()
            let model = UserDefaults.standard.string(forKey: "LMStudioModel") ?? ""
            let local = try StudioSession(configuration: .init(model: model, token: StudioToken.read()))
            studio = local
            try await local.prepare { [weak self] detail in await self?.setProgress(detail) }

            let analyzer = SpeechAnalyzer(modules: [transcriber])
            recognizer = analyzer
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
            else { throw CaptureProblem.audioFormat }
            try await analyzer.prepareToAnalyze(in: format)
            try Task.checkCancellation()

            let search = MeetingSearch(provider: codex.search)
            searches = search
            renderTask = Task { for await event in search.events { display(event) } }

            let (turns, utterances) = AsyncStream<(String, Int?)>.makeStream(bufferingPolicy: .bufferingNewest(3))
            speechTask = Task {
                defer { utterances.finish() }
                do {
                    for try await result in transcriber.results where result.isFinal {
                        guard !Task.isCancelled else { return }
                        let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { continue }
                        let latency = startedAt.map { milliseconds($0.duration(to: clock.now)) }
                        let ended = result.range.end.seconds
                        let timing = latency.flatMap { duration in
                            ended.isFinite && ended >= 0 && ended < Double(duration) / 1000
                                ? duration - Int(ended * 1000) : nil
                        }
                        utterances.yield((text, timing))
                    }
                } catch {
                    if !Task.isCancelled { stop(message: "日本語の文字起こしが中断されました。") }
                }
            }
            try await analyzer.start(inputSequence: inputs)

            let capture = try await BrowserCapture(
                browser: browser, format: format, input: audio, levels: levelUpdates, started: { [weak self] in
                    Task { @MainActor in self?.startedAt = .now }
                }, interrupted: { [weak self] error in
                    Task { @MainActor in self?.stop(message: error.errorDescription) }
                }
            )
            self.capture = capture
            try Task.checkCancellation()
            try await capture.start()
            try Task.checkCancellation()
            phase = .running
            status = "ブラウザの音声を待機中"

            let meterTask = Task {
                for await level in levels {
                    guard !Task.isCancelled, phase == .running else { return }
                    audioMeter.append(level)
                    if level > 0, status == "ブラウザの音声を待機中" { status = "音声取得中" }
                }
            }
            defer { meterTask.cancel() }

            for await (text, transcriptionMS) in turns {
                try Task.checkCancellation()
                let judging = clock.now
                do {
                    if let topic = try await local.topic(for: text) {
                        try Task.checkCancellation()
                        status = "音声取得中"
                        let row = QuestionRow(text: text, detectedAt: judging, transcriptionMS: transcriptionMS,
                                              judgementMS: milliseconds(judging.duration(to: clock.now)))
                        questions.append(row)
                        await search.submit(row.id, question: text, topic: topic)
                    } else {
                        status = "音声取得中"
                    }
                } catch {
                    try Task.checkCancellation()
                    status = "質問判定に失敗しました。音声取得を続けています。"
                }
            }
        } catch is CancellationError {
            // The user or the capture delegate has already set the stop state.
        } catch {
            if !Task.isCancelled {
                if let captureProblem = error as? CaptureProblem, case .screenPermission = captureProblem {
                    needsScreenPermission = true
                }
                if let search = error as? SearchFailure {
                    problem = search == .unavailable
                        ? "Codex CLI をインストールし、ChatGPT でログインしてください。" : search.message
                } else {
                    problem = (error as? LocalizedError)?.errorDescription
                        ?? "会議を開始できませんでした。ブラウザと LM Studio を確認してください。"
                }
            }
        }

        phase = .stopping
        audio.finish()
        levelUpdates.finish()
        let currentCapture = capture
        currentCapture?.quiesce()
        let currentMicTask = microphoneTask
        currentMicTask?.cancel()
        speechTask?.cancel()
        // Release capture and cancel searches immediately, then finish local service cleanup.
        await withTaskGroup(of: Void.self) { group in
            group.addTask { [searches] in await searches?.stop() }
            group.addTask { [recognizer] in await recognizer?.cancelAndFinishNow() }
            group.addTask { [studio] in await studio?.finish() }
            await currentCapture?.stop()
        }
        await renderTask?.value
        await currentMicTask?.value
        capture = nil
        microphoneTask = nil
        microphone = false
        microphoneBusy = false
        meetingTask = nil
        phase = .stopped
        status = "停止中"
        refreshBrowsers()
    }

    private func prepareSpeech() async throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "ja-JP"))
        else { throw CaptureProblem.noJapaneseSpeech }
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        if let download = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            status = "日本語の音声認識モデルを準備中"
            let displayProgress = Task {
                while !Task.isCancelled {
                    let percent = Int(download.progress.fractionCompleted * 100)
                    setProgress("日本語の音声認識モデルを準備中（\(percent)%）")
                    try? await Task.sleep(for: .milliseconds(300))
                }
            }
            defer { displayProgress.cancel() }
            try await download.downloadAndInstall()
        }
        return transcriber
    }

    private func setProgress(_ message: String) { if phase == .starting { status = message } }

    private func display(_ event: SearchEvent) {
        let now = clock.now
        switch event {
        case let .progress(id, stage):
            if let index = questions.firstIndex(where: { $0.id == id }) {
                questions[index].advance(to: stage, now: now)
            }
        case let .finished(id, result):
            if let index = questions.firstIndex(where: { $0.id == id }) {
                questions[index].advance(to: nil, now: now)
                questions[index].result = result
                questions[index].totalMS = milliseconds(questions[index].detectedAt.duration(to: now))
                    + (questions[index].transcriptionMS ?? 0)
            }
        }
    }
}
