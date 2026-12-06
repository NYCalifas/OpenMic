import AVFoundation
import Observation
import OpenMicCore
import os

/// Records a short 16 kHz mono sample of the user's voice for "Your voice" setup.
/// The samples stay in memory; only the resulting voice profile is saved.
@MainActor
@Observable
final class VoiceSampleRecorder {
    static let duration: TimeInterval = 30

    private(set) var isRecording = false
    /// 0...1 of `duration`.
    private(set) var progress: Double = 0
    /// 0...1 input level, for the pulsing mic.
    private(set) var level: Float = 0

    private let log = Logger(subsystem: "app.openmic", category: "voice-setup")
    private var engine: AVAudioEngine?
    private let buffer = SampleBuffer()
    private var timer: Task<Void, Never>?

    /// Records for `duration` seconds (or until `stop()`), then returns the samples.
    func record() async throws -> [Float] {
        guard !isRecording else { return [] }
        buffer.reset()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .defaultToSpeaker])
        try session.setActive(true)

        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AudioFormat.sampleRate,
                                         channels: 1, interleaved: false) else { throw OpenMicError.microphoneUnavailable }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, let converter = AVAudioConverter(from: format, to: target) else {
            throw OpenMicError.microphoneUnavailable
        }
        let levels: @Sendable (Float) -> Void = { [weak self] value in
            Task { @MainActor in self?.level = value }
        }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format,
                         block: Self.tapBlock(converter: RecorderConverterBox(converter), format: target,
                                              sink: buffer, level: levels))
        engine.prepare()
        try engine.start()
        self.engine = engine
        isRecording = true
        progress = 0

        let started = Date.now
        while isRecording {
            try? await Task.sleep(for: .milliseconds(100))
            progress = min(1, Date.now.timeIntervalSince(started) / Self.duration)
            if progress >= 1 { break }
        }
        teardown()
        return buffer.take()
    }

    /// Ends early; `record()` returns what was heard so far.
    func stop() { isRecording = false }

    private func teardown() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        isRecording = false
        level = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Runs on the real-time audio thread, so it's built nonisolated (Swift 6).
    private nonisolated static func tapBlock(converter: RecorderConverterBox, format: AVAudioFormat, sink: SampleBuffer,
                                             level: @escaping @Sendable (Float) -> Void) -> AVAudioNodeTapBlock {
        { @Sendable buffer, _ in
            let ratio = format.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1
            guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
            var consumed = false
            var error: NSError?
            converter.value.convert(to: output, error: &error) { _, status in
                if consumed {
                    status.pointee = .noDataNow
                    return nil
                }
                consumed = true
                status.pointee = .haveData
                return buffer
            }
            guard error == nil, output.frameLength > 0, let channel = output.floatChannelData?[0] else { return }
            let samples = Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
            sink.append(samples)
            let rms = (samples.reduce(0) { $0 + $1 * $1 } / Float(max(samples.count, 1))).squareRoot()
            level(min(1, rms * 12))
        }
    }
}

/// Thread-safe sample accumulator shared with the audio thread.
private final class SampleBuffer: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [Float]())
    func append(_ samples: [Float]) { lock.withLock { $0.append(contentsOf: samples) } }
    func reset() { lock.withLock { $0.removeAll(keepingCapacity: true) } }
    func take() -> [Float] { lock.withLock { let all = $0; $0 = []; return all } }
}

/// AVAudioConverter isn't Sendable; it's only used from the single audio thread.
private final class RecorderConverterBox: @unchecked Sendable {
    let value: AVAudioConverter
    init(_ value: AVAudioConverter) { self.value = value }
}
