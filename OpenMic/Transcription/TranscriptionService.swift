import AVFoundation
import CoreMedia
import Speech

/// On-device speech-to-text using Apple's SpeechAnalyzer + SpeechTranscriber (iOS 26+).
///
/// - Runs fully on device; the model lives in system storage (no app-size cost).
/// - Designed for long-form, distant audio (meetings, conversations).
/// - Abstracted behind `TranscriptionProviding` so an opt-in cloud provider
///   (e.g. for languages Apple doesn't support) can be added without touching callers.
protocol TranscriptionProviding: Sendable {
    func prepare() async throws
    func transcribe(fileURL: URL) async throws -> [TranscribedLine]
}

struct TranscribedLine: Sendable {
    /// Offsets in seconds from the start of the audio file.
    let start: TimeInterval
    let end: TimeInterval
    let text: String
}

enum TranscriptionError: LocalizedError {
    case unsupportedDevice, unsupportedLocale
    var errorDescription: String? {
        switch self {
        case .unsupportedDevice: "On-device transcription isn't available on this device."
        case .unsupportedLocale: "Your language isn't supported for on-device transcription yet."
        }
    }
}

actor AppleSpeechTranscriptionService: TranscriptionProviding {
    private var locale: Locale?

    /// Resolve the locale and make sure the speech model is installed.
    func prepare() async throws {
        guard SpeechTranscriber.isAvailable else { throw TranscriptionError.unsupportedDevice }
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) else {
            throw TranscriptionError.unsupportedLocale
        }
        locale = supported

        let probe = makeTranscriber(locale: supported)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [probe]) {
            try await request.downloadAndInstall()   // one-time download, managed by the OS
        }
    }

    func transcribe(fileURL: URL) async throws -> [TranscribedLine] {
        if locale == nil { try await prepare() }
        guard let locale else { throw TranscriptionError.unsupportedLocale }

        let transcriber = makeTranscriber(locale: locale)
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        // Collect results concurrently with feeding audio in.
        let collector = Task { () throws -> [TranscribedLine] in
            var lines: [TranscribedLine] = []
            for try await result in transcriber.results where result.isFinal {
                let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                lines.append(TranscribedLine(start: result.range.start.seconds,
                                             end: result.range.end.seconds,
                                             text: text))
            }
            return lines
        }

        let audioFile = try AVAudioFile(forReading: fileURL)
        if let lastSample = try await analyzer.analyzeSequence(from: audioFile) {
            try await analyzer.finalizeAndFinish(through: lastSample)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await collector.value
    }

    private func makeTranscriber(locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale,
                          transcriptionOptions: [],
                          reportingOptions: [],
                          attributeOptions: [.audioTimeRange])
    }
}
