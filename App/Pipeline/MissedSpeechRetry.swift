import Foundation
import os
import OpenMicCore

extension TranscriptionProviding {
    /// Listens once more, without the name hints, to stretches where the sound classifier heard
    /// talking but Whisper wrote nothing (see `MissedSpeech`).
    /// - Parameters:
    ///   - heard: what the pass with `hints` returned.
    ///   - presence: when speech was heard, on the clock of `heard`. Nil = unknown, so nothing is retried.
    ///   - samples: the same audio. Only loaded when there is something to listen to again.
    /// - Returns: `heard` plus the recovered lines, in order of time.
    func recoveringMissedSpeech(_ heard: [TranscribedLine], hints: [String], presence: SpeechPresence?, duration: TimeInterval,
                                samples: @Sendable () async throws -> [Float]) async throws -> [TranscribedLine] {
        // Apple's engine isn't silenced by hints. With no lines at all the engine is unknown: retry.
        guard !hints.isEmpty, let presence, !heard.contains(where: { $0.engine == .apple }) else { return heard }
        let written = heard.flatMap { line -> [ClosedRange<TimeInterval>] in
            guard !line.words.isEmpty else { return [line.start...max(line.start, line.end)] }
            return line.words.map { (line.start + $0.start)...(line.start + max($0.start, $0.end)) }
        }
        let gaps = MissedSpeech.gaps(written: written, speech: presence, duration: duration)
        guard !gaps.isEmpty else { return heard }

        let log = Logger(subsystem: "app.openmic", category: "transcription")
        var recovered: [TranscribedLine] = []
        do {
            let audio = try await samples()
            for gap in gaps {
                try Task.checkCancellation()
                let from = min(audio.count, Int(gap.lowerBound * AudioFormat.sampleRate))
                let to = min(audio.count, Int(gap.upperBound * AudioFormat.sampleRate))
                guard to > from else { continue }
                let offset = Double(from) / AudioFormat.sampleRate
                recovered += try await transcribe(samples: Array(audio[from..<to]), vocabulary: []).map {
                    TranscribedLine(start: $0.start + offset, end: $0.end + offset, text: $0.text, engine: $0.engine, words: $0.words)
                }
            }
        } catch {
            // Neither engine could do the second listen: the first pass is still good.
            try Task.checkCancellation()
            log.error("Second listen failed: \(error.localizedDescription)")
        }
        try Task.checkCancellation()
        log.info("Listened again to \(gaps.count) stretch(es) with no text; recovered \(recovered.count) line(s)")
        return (heard + recovered).sorted { $0.start < $1.start }
    }
}

extension [TranscribedLine] {
    /// The engine shown on the conversation: Whisper if it wrote any line (Apple may have filled a gap).
    var mainEngine: TranscriptionEngine? { contains { $0.engine == .whisper } ? .whisper : first?.engine }
}
