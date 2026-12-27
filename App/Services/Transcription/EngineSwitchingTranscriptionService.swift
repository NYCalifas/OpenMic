import Foundation
import os

import OpenMicCore

/// Sends each job to the engine chosen in Settings › Transcripts (Harvey 2026-12-09:
/// one choice for new conversations and Re-transcribe). Whisper runs only once its
/// model is downloaded; if it fails, Apple transcribes instead so nothing is lost.
struct EngineSwitchingTranscriptionService: TranscriptionProviding {
    let apple: TranscriptionProviding
    let whisper: TranscriptionProviding
    let settings: SettingsStore
    var whisperReady: @Sendable () -> Bool = { WhisperModelStore.modelFolder() != nil }
    private let log = Logger(subsystem: "app.openmic", category: "transcription")

    init(apple: TranscriptionProviding, whisper: TranscriptionProviding, settings: SettingsStore,
         whisperReady: (@Sendable () -> Bool)? = nil) {
        self.apple = apple
        self.whisper = whisper
        self.settings = settings
        if let whisperReady { self.whisperReady = whisperReady }
    }

    var engine: TranscriptionEngine {
        TranscriptionEngine.resolve(chosen: settings.transcriptionEngine, whisperReady: whisperReady())
    }

    func prepare() async throws {
        try await apple.prepare()      // Apple is always the fallback
    }

    /// Both, whatever is chosen now: Whisper can still be loaded after a switch to Apple.
    func releaseMemory() async {
        await whisper.releaseMemory()
        await apple.releaseMemory()
    }

    func transcribe(fileURL: URL, vocabulary: [String]) async throws -> [TranscribedLine] {
        if engine == .whisper {
            do {
                return try await whisper.transcribe(fileURL: fileURL, vocabulary: vocabulary)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                log.error("Whisper failed, using Apple: \(error.localizedDescription)")
            }
        }
        return try await apple.transcribe(fileURL: fileURL, vocabulary: vocabulary)
    }

    func transcribe(samples: [Float], vocabulary: [String]) async throws -> [TranscribedLine] {
        if engine == .whisper {
            do {
                return try await whisper.transcribe(samples: samples, vocabulary: vocabulary)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                log.error("Whisper failed, using Apple: \(error.localizedDescription)")
            }
        }
        return try await apple.transcribe(samples: samples, vocabulary: vocabulary)
    }
}
