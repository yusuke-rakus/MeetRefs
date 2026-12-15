@preconcurrency import AVFoundation
import Foundation
import os

// AVAudioConverter calls its input block synchronously. The caller does not mutate the input
// buffer until conversion completes.
private struct ReadOnlyPCM: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
}

public func audioMeterLevel(for samples: UnsafeBufferPointer<Float>) -> Float {
    guard !samples.isEmpty else { return 0 }
    let meanSquare = samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)
    guard meanSquare.isFinite, meanSquare > 0 else { return 0 }
    // Map -55 through -16 dBFS onto the meter; lower levels stay flat.
    let decibels = 10 * log10(meanSquare)
    return min(1, max(0, (decibels + 55) / 39))
}

public func convertPCM(
    _ source: AVAudioPCMBuffer, to format: AVAudioFormat, using converter: inout AVAudioConverter?
) -> AVAudioPCMBuffer? {
    // Copy even a matching format because the mixer reuses its working storage.
    if source.format == format {
        guard let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: source.frameLength) else { return nil }
        copy.frameLength = source.frameLength
        let sourceBuffers = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
        let destination = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (from, to) in zip(sourceBuffers, destination) {
            guard let input = from.mData, let output = to.mData else { return nil }
            memcpy(output, input, Int(from.mDataByteSize))
        }
        return copy
    }
    if converter?.inputFormat != source.format {
        converter = AVAudioConverter(from: source.format, to: format)
        converter?.primeMethod = .none
        converter?.downmix = true
    }
    let capacity = AVAudioFrameCount(ceil(Double(source.frameLength) * format.sampleRate / source.format.sampleRate)) + 16
    guard let converter, let result = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
    let once = OSAllocatedUnfairLock(initialState: false)
    let sendableSource = ReadOnlyPCM(buffer: source)
    var error: NSError?
    let status = converter.convert(to: result, error: &error) { _, output in
        let sent = once.withLock { state in
            let wasSent = state
            state = true
            return wasSent
        }
        output.pointee = sent ? .noDataNow : .haveData
        return sent ? nil : sendableSource.buffer
    }
    return status == .error || result.frameLength == 0 ? nil : result
}
