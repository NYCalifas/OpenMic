import AVFoundation
import Observation
import OpenMicCore
import os
import Speech

/// On-device dictation for Ask (SpeechAnalyzer, volatile results). Shows live text and
/// ends on its own after a short pause (Settings › Ask › Send after pause) (`DictationEndpointer`).
@MainActor
@Observable
final class DictationService {
    enum State: Equatable { case idle, starting, listening, finishing }

    private(set) var state: State = .idle
    /// Live transcript: finalized words plus the current best guess.
    private(set) var text = ""
    /// 0...1 input level, for the pulsing mic.
    private(set) var level: Float = 0

    private let log = Logger(subsystem: "app.openmic", category: "dictation")
    private var engine: AVAudioEngine?
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var endpointer = DictationEndpointer(startedAt: .now)
    private var finalized = ""
    private var onFinish: ((String?) -> Void)?

    var isActive: Bool { state != .idle }

    /// Starts listening. `onFinish` gets the question, or nil when nothing was said or it was cancelled.
    func start(vocabulary: [String], sendDelay: AskSendDelay = .fast, onFinish: @escaping (String?) -> Void) async throws {
        guard state == .idle else { return }
        state = .starting
        self.onFinish = onFinish
        text = ""
        finalized = ""
        do {
            try await begin(vocabulary: vocabulary)
        } catch {
            log.error("Dictation couldn't start: \(String(describing: error), privacy: .public)")
            teardown()
            state = .idle
            throw error
        }
        endpointer = DictationEndpointer(startedAt: .now, silence: sendDelay.seconds)
        state = .listening
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, self.state == .listening else { return }
                switch self.endpointer.decision(at: .now) {
                case .submit: await self.finish(submit: true)
                case .noSpeech: await self.finish(submit: false)
                case nil: break
                }
            }
        }
    }

    /// Ends now: `submit` sends what was heard, otherwise it's discarded.
    func finish(submit: Bool) async {
        guard state == .listening || state == .starting else { return }
        state = .finishing
        timer?.cancel()
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        input?.finish()
        if submit {
            try? await analyzer?.finalizeAndFinishThroughEndOfInput()
            _ = await resultsTask?.value          // collect the last final words
        } else {
            await analyzer?.cancelAndFinishNow()
        }
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        teardown()
        state = .idle
        let callback = onFinish
        onFinish = nil
        callback?(submit && !question.isEmpty ? question : nil)
    }

    // MARK: Pipeline

    private func begin(vocabulary: [String]) async throws {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) else {
            throw OpenMicError.speechModelUnavailable(locale: Locale.current.identifier)
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults], attributeOptions: [])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        if !vocabulary.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings = [.general: vocabulary]
            try await analyzer.setContext(context)
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw OpenMicError.speechModelUnavailable(locale: locale.identifier)
        }

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .defaultToSpeaker])
        try session.setActive(true)

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        input = continuation
        try await analyzer.start(inputSequence: stream)
        self.analyzer = analyzer

        resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    let piece = String(result.text.characters)
                    await MainActor.run { self?.receive(piece, isFinal: result.isFinal) }
                }
            } catch {
                await MainActor.run { self?.log.error("Dictation results failed: \(error.localizedDescription)") }
            }
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, let converter = AVAudioConverter(from: inputFormat, to: format) else {
            throw OpenMicError.microphoneUnavailable
        }
        let levels: @Sendable (Float) -> Void = { [weak self] value in
            Task { @MainActor in self?.level = value }
        }
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: inputFormat,
                             block: Self.tapBlock(converter: ConverterBox(converter), format: format,
                                                  continuation: continuation, level: levels))
        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    private func receive(_ piece: String, isFinal: Bool) {
        if isFinal {
            finalized += piece
            text = finalized
        } else {
            text = finalized + piece
        }
        endpointer.update(text: text, at: .now)
    }

    private func teardown() {
        timer?.cancel()
        timer = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        input?.finish()
        input = nil
        resultsTask?.cancel()
        resultsTask = nil
        analyzer = nil
        level = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Runs on the real-time audio thread: built nonisolated so it doesn't inherit
    /// main-actor isolation (Swift 6 runtime check).
    private nonisolated static func tapBlock(converter: ConverterBox, format: AVAudioFormat,
                                             continuation: AsyncStream<AnalyzerInput>.Continuation,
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
            guard error == nil, output.frameLength > 0 else { return }
            continuation.yield(AnalyzerInput(buffer: output))
            if let samples = buffer.floatChannelData?[0] {
                var sum: Float = 0
                for index in 0..<Int(buffer.frameLength) { sum += samples[index] * samples[index] }
                let rms = (sum / Float(max(buffer.frameLength, 1))).squareRoot()
                level(min(1, rms * 12))
            }
        }
    }
}

/// AVAudioConverter isn't Sendable; it's only used from the single audio thread.
private final class ConverterBox: @unchecked Sendable {
    let value: AVAudioConverter
    init(_ value: AVAudioConverter) { self.value = value }
}
