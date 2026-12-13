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
                                             text: text,
                                             words: Self.words(in: result.text, lineStart: result.range.start.seconds)))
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

    /// Writes the joined clips to a temporary 16 kHz file and transcribes it in one pass.
    func transcribe(samples: [Float], vocabulary: [String]) async throws -> [TranscribedLine] {
        guard !samples.isEmpty else { return [] }
        let url = FileManager.default.temporaryDirectory.appending(path: "stream-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else {
            throw OpenMicError.transcriptionFailed("Couldn't prepare audio")
        }
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings,
                                       commonFormat: .pcmFormatFloat32, interleaved: false)
            try file.write(from: buffer)
        }   // closes the file before reading it back
        return try await transcribe(fileURL: url, vocabulary: vocabulary)
    }

    /// Word times from the `.audioTimeRange` runs, relative to the line's start. Text with no
    /// time (spaces, punctuation) joins the next word, so the words still add up to the line.
    static func words(in text: AttributedString, lineStart: Double) -> [WordTime] {
        var words: [WordTime] = []
        var carry = ""
        for run in text.runs {
            let piece = String(text[run.range].characters)
            guard let range = run.audioTimeRange, range.duration.seconds.isFinite else {
                if words.isEmpty { carry += piece } else { words[words.count - 1].text += piece }
                continue
            }
            let start = max(0, range.start.seconds - lineStart)
            words.append(WordTime(text: carry + piece, start: start, end: max(start, range.end.seconds - lineStart)))
            carry = ""
        }
        return words
    }

    private func makeTranscriber(locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale,
                          transcriptionOptions: [],
                          reportingOptions: [],
                          attributeOptions: [.audioTimeRange])
    }
}
