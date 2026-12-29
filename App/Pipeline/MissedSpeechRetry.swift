import Foundation
import os
import OpenMicCore

extension TranscriptionProviding {
    /// Listens again, without the name hints, to stretches where the sound classifier heard
    /// talking but Whisper wrote nothing (see `MissedSpeech`). In noise Whisper can also stop early
    /// in the second listen, so what is still missing is heard again, starting after the last words
    /// it did write. A stretch that gave nothing isn't tried twice: it is probably noise.
    /// - Parameters:
    ///   - heard: what the pass with `hints` returned.
    ///   - presence: when speech was heard, on the clock of `heard`. Nil = unknown, so nothing is retried.
    ///   - samples: the same audio. Only loaded when there is something to listen to again.
    /// - Returns: `heard` plus the recovered lines, in order of time.
    func recoveringMissedSpeech(_ heard: [TranscribedLine], hints: [String], presence: SpeechPresence?, duration: TimeInterval,
                                samples: @Sendable () async throws -> [Float]) async throws -> [TranscribedLine] {
        // Apple's engine isn't silenced by hints. With no lines at all the engine is unknown: retry.
        guard !hints.isEmpty, let presence, !heard.contains(where: { $0.engine == .apple }) else { return heard }
        var tried: [ClosedRange<TimeInterval>] = []
        func untriedGaps(_ lines: [TranscribedLine]) -> [ClosedRange<TimeInterval>] {
            MissedSpeech.gaps(written: lines.flatMap(\.writtenTimes), speech: presence, duration: duration)
                .filter { !tried.contains($0) }
        }
        var gaps = untriedGaps(heard)
        guard !gaps.isEmpty else { return heard }

        let log = Logger(subsystem: "app.openmic", category: "transcription")
        var recovered: [TranscribedLine] = []
        do {
            let audio = try await samples()
            for _ in 0..<MissedSpeech.maximumListens where !gaps.isEmpty {
                for gap in gaps {
                    try Task.checkCancellation()
                    tried.append(gap)
                    let from = min(audio.count, Int(gap.lowerBound * AudioFormat.sampleRate))
                    let to = min(audio.count, Int(gap.upperBound * AudioFormat.sampleRate))
                    guard to > from else { continue }
                    let offset = Double(from) / AudioFormat.sampleRate
                    let length = Double(to - from) / AudioFormat.sampleRate
                    let lines = try await transcribe(samples: Array(audio[from..<to]), vocabulary: [])
                    // Whisper pads short audio with silence and can make up a line in the padding.
                    recovered += lines.filter { $0.start < length }.map {
                        TranscribedLine(start: $0.start + offset, end: $0.end + offset, text: $0.text, engine: $0.engine, words: $0.words)
                    }
                }
                gaps = untriedGaps(heard + recovered)
            }
        } catch {
            // Neither engine could listen again: what was written so far is still good.
            try Task.checkCancellation()
            log.error("Listening again failed: \(error.localizedDescription)")
        }
        try Task.checkCancellation()
        log.info("Listened again to \(tried.count) stretch(es) with no text; recovered \(recovered.count) line(s)")
        return (heard + recovered).sorted { $0.start < $1.start }
    }
}

private extension TranscribedLine {
    /// When its words were said, in seconds into the audio. The whole line without word times.
    var writtenTimes: [ClosedRange<TimeInterval>] {
        guard !words.isEmpty else { return [start...max(start, end)] }
        return words.map { (start + $0.start)...(start + max($0.start, $0.end)) }
    }
}

extension [TranscribedLine] {
    /// The engine shown on the conversation: Whisper if it wrote any line (Apple may have filled a gap).
    var mainEngine: TranscriptionEngine? { contains { $0.engine == .whisper } ? .whisper : first?.engine }
}
