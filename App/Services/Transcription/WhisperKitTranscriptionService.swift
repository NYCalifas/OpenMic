import Foundation
import os
import WhisperKit

import OpenMicCore

/// On-device speech-to-text with OpenAI Whisper large-v3 turbo, run by WhisperKit
/// (Argmax, MIT license) on the Neural Engine. Audio never leaves the iPhone.
///
/// - The model is loaded on first use and unloaded after 2 idle minutes, so its
///   memory (several hundred MB) isn't held while the app just listens. Speaker
///   labeling frees it sooner (`releaseMemory`), unless a transcription is running.
/// - Names and corrected words go in as Whisper's prompt, which nudges spelling.
actor WhisperKitTranscriptionService: TranscriptionProviding {
    static let idleUnload: Duration = .seconds(120)

    private var pipe: WhisperPipe?
    /// The load in progress, shared by calls that start together so only one copy is made.
    private var loading: Task<WhisperPipe, any Error>?
    private var unloadTask: Task<Void, Never>?
    /// Transcriptions running now (awaits let calls overlap). The model stays loaded while above 0.
    private var running = 0
    private let log = Logger(subsystem: "app.openmic", category: "whisper")

    func prepare() async throws {
        running += 1
        defer { finishedOne() }
        _ = try await loadedPipe()
    }

    func transcribe(fileURL: URL, vocabulary: [String]) async throws -> [TranscribedLine] {
        running += 1
        defer { finishedOne() }
        let pipe = try await loadedPipe()
        let lines = try await pipe.transcribe(path: fileURL.path(percentEncoded: false), vocabulary: vocabulary)
        try Task.checkCancellation()    // WhisperKit returns what it has when cancelled, often nothing
        return lines
    }

    func transcribe(samples: [Float], vocabulary: [String]) async throws -> [TranscribedLine] {
        guard !samples.isEmpty else { return [] }
        running += 1
        defer { finishedOne() }
        let pipe = try await loadedPipe()
        let lines = try await pipe.transcribe(samples: samples, vocabulary: vocabulary)
        try Task.checkCancellation()
        return lines
    }

    func releaseMemory() async {
        await unload(reason: "to free memory")
    }

    private func finishedOne() {
        running -= 1
        scheduleUnload()
    }

    private func loadedPipe() async throws -> WhisperPipe {
        unloadTask?.cancel()
        if let pipe { return pipe }
        if let loading { return try await loading.value }
        guard let folder = WhisperModelStore.modelFolder() else {
            throw OpenMicError.transcriptionFailed("Whisper isn't downloaded")
        }
        let started = ContinuousClock.now
        let task = Task { try await WhisperPipe.load(folder: folder) }
        loading = task
        defer { loading = nil }
        let loaded = try await task.value
        log.info("Whisper loaded in \(ContinuousClock.now - started)")
        pipe = loaded
        return loaded
    }

    private func scheduleUnload() {
        unloadTask?.cancel()
        unloadTask = Task { [weak self] in
            try? await Task.sleep(for: Self.idleUnload)
            guard !Task.isCancelled else { return }
            await self?.unload(reason: "after idle")
        }
    }

    private func unload(reason: String) async {
        guard running == 0, let pipe else { return }
        unloadTask?.cancel()
        self.pipe = nil
        await pipe.unload()
        log.info("Whisper unloaded \(reason, privacy: .public)")
    }
}

/// Wraps the WhisperKit pipeline (a non-Sendable class) so the actor above can await it.
/// The actor is the only caller, one call at a time.
private final class WhisperPipe: @unchecked Sendable {
    private let kit: WhisperKit

    private init(kit: WhisperKit) { self.kit = kit }

    static func load(folder: URL) async throws -> WhisperPipe {
        let config = WhisperKitConfig(model: WhisperModelInfo.variant,
                                      modelFolder: folder.path(percentEncoded: false),
                                      verbose: false,
                                      logLevel: .error,
                                      prewarm: true,
                                      load: true,
                                      download: false)
        config.segmentSeeker = PromptAwareSegmentSeeker()   // right word times when there are name hints
        return WhisperPipe(kit: try await WhisperKit(config))
    }

    func transcribe(path: String, vocabulary: [String]) async throws -> [TranscribedLine] {
        try await transcribe(samples: AudioProcessor.loadAudioAsFloatArray(fromPath: path), vocabulary: vocabulary)
    }

    /// Cuts the audio at pauses into pieces of up to 30 s, as WhisperKit does when given it whole.
    /// Done here because WhisperKit then drops a piece that fails, with no error
    /// (`AudioChunking.updateSeekOffsetsForResults`), and its talk was lost.
    func transcribe(samples: [Float], vocabulary: [String]) async throws -> [TranscribedLine] {
        let options = options(vocabulary)
        let chunker = VADAudioChunker(vad: kit.voiceActivityDetector)   // nil = its loudness check
        let pieces = try await chunker.chunkAll(audioArray: samples,
                                                maxChunkLength: kit.featureExtractor.windowSamples ?? Constants.defaultWindowSamples,
                                                decodeOptions: options)
        // WhisperKit does this too when it cuts the audio. Without it, WhisperKit sees each piece as the
        // whole job and swaps its shared, unlocked progress object while other pieces still use it.
        kit.progress.totalUnitCount = max(kit.progress.totalUnitCount, Int64(pieces.count))
        let results = try await EveryPiece.run(pieces) { pieces in
            await self.kit.transcribeWithResults(audioArrays: pieces.map(\.audioSamples), decodeOptions: options)
        }
        return lines(from: chunker.updateSeekOffsetsForResults(chunkedResults: results.map { .success($0) }, audioChunks: pieces))
    }

    func unload() async { await kit.unloadModels() }

    /// Transcribe in the iPhone's language (never guessed, see `WhisperText.language`),
    /// skip silence with VAD chunks, and keep segment timestamps so lines line up with
    /// the audio for tap-to-play. The prefill prompt must be on: it is what sends the
    /// language token and the name hints to the decoder (with it off, both were ignored
    /// and Whisper picked a language on its own).
    private func options(_ vocabulary: [String]) -> DecodingOptions {
        var prompt: [Int]?
        if let text = WhisperText.prompt(from: vocabulary), let tokenizer = kit.tokenizer {
            let limit = tokenizer.specialTokens.specialTokenBegin
            prompt = tokenizer.encode(text: " " + text).filter { $0 < limit }
        }
        return DecodingOptions(task: .transcribe,
                               language: WhisperText.language(preferred: Locale.preferredLanguages),
                               temperature: 0,
                               usePrefillPrompt: true,
                               detectLanguage: false,
                               skipSpecialTokens: true,
                               withoutTimestamps: false,
                               wordTimestamps: true,     // to cut lines where the voice changes
                               promptTokens: prompt,
                               chunkingStrategy: .vad)
    }

    private func lines(from results: [TranscriptionResult]) -> [TranscribedLine] {
        results.flatMap(\.segments).compactMap { segment in
            guard let text = WhisperText.clean(segment.text),
                  !WhisperText.isLikelyNoise(noSpeechProb: segment.noSpeechProb, avgLogprob: segment.avgLogprob)
            else { return nil }
            let start = TimeInterval(segment.start)
            let words = (segment.words ?? []).map {
                WordTime(text: $0.word, start: max(0, TimeInterval($0.start) - start), end: max(0, TimeInterval($0.end) - start))
            }
            return TranscribedLine(start: start, end: TimeInterval(segment.end),
                                   text: text, engine: .whisper, words: words)
        }
    }
}
