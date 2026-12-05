import AVFoundation
import CoreMedia
import Speech

import OpenMicCore

/// On-device speech-to-text using Apple's SpeechAnalyzer + SpeechTranscriber.
///
/// - Runs fully on device; the model lives in system storage (no app-size cost).
/// - Designed for long-form, distant audio (meetings, conversations).
/// - Behind `TranscriptionProviding`, so an opt-in provider for languages Apple
///   doesn't support can be added without touching callers.
actor AppleSpeechTranscriptionService: TranscriptionProviding {
    private var locale: Locale?

    /// Resolve the locale and make sure the speech model is installed.
    func prepare() async throws {
        guard SpeechTranscriber.isAvailable else { throw OpenMicError.speechModelUnavailable(locale: Locale.current.identifier) }
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) else {
            throw OpenMicError.speechModelUnavailable(locale: Locale.current.identifier)
        }
        locale = supported

        let probe = makeTranscriber(locale: supported)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [probe]) {
            do {
                try await request.downloadAndInstall()   // one-time download, managed by the OS
            } catch {
                throw OpenMicError.speechModelUnavailable(locale: supported.identifier)
            }
        }
    }

    func transcribe(fileURL: URL, vocabulary: [String]) async throws -> [TranscribedLine] {
        if locale == nil { try await prepare() }
        guard let locale else { throw OpenMicError.speechModelUnavailable(locale: Locale.current.identifier) }

        let transcriber = makeTranscriber(locale: locale)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        if !vocabulary.isEmpty {
            // Names and words the user corrected before (see PersonalVocabulary).
            let context = AnalysisContext()
            context.contextualStrings = [.general: vocabulary]
            try await analyzer.setContext(context)
        }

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
