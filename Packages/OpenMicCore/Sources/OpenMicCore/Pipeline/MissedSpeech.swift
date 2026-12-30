import Foundation

/// Finds stretches where someone was heard talking but the recognizer wrote nothing.
///
/// Whisper gets names to spell (People, attendees, corrections) as a prompt. In a noisy stretch
/// that prompt can make it end its text early or write nothing, with no error, so the words were
/// lost without a trace. These stretches are listened to again without the names.
public enum MissedSpeech {
    /// Rounds of listening again. Each round only gets what the one before left without text.
    public static let maximumListens = 3
    /// The sound classifier scores 1 s windows, so speech in a written line also shows up to
    /// about 1 s past it. That part of a gap next to a written line proves nothing.
    static let edge: TimeInterval = 1
    /// Speech needed in the rest of the gap to listen again.
    static let minimumSpeech: TimeInterval = 1

    /// - Parameters:
    ///   - written: when words were written, in seconds into the audio (any order, may overlap).
    ///   - speech: when the classifier heard speech, on the same clock.
    ///   - duration: length of the audio.
    /// - Returns: the stretches to listen to again, in order. They never overlap `written`.
    public static func gaps(written: [ClosedRange<TimeInterval>], speech: SpeechPresence,
                            duration: TimeInterval) -> [ClosedRange<TimeInterval>] {
        let talking = joined(speech.windows.filter { $0.speech >= SpeechPresence.speechThreshold && $0.end > $0.start }
            .map { $0.start...$0.end })
        var result: [ClosedRange<TimeInterval>] = []
        var from: TimeInterval = 0
        func close(at until: TimeInterval, afterLine: Bool, beforeLine: Bool) {
            guard until > from else { return }
            let lower = from + (afterLine ? edge : 0), upper = until - (beforeLine ? edge : 0)
            let inside = talking.compactMap { range -> ClosedRange<TimeInterval>? in
                let start = max(range.lowerBound, lower), end = min(range.upperBound, upper)
                return end > start ? start...end : nil
            }
            guard let first = inside.first, let last = inside.last,
                  inside.reduce(0, { $0 + $1.upperBound - $1.lowerBound }) >= minimumSpeech else { return }
            result.append(max(from, first.lowerBound - edge)...min(until, last.upperBound + edge))
        }
        var afterLine = false
        for line in joined(written) where line.lowerBound < duration {
            close(at: line.lowerBound, afterLine: afterLine, beforeLine: true)
            from = max(from, line.upperBound)
            afterLine = true
        }
        close(at: duration, afterLine: afterLine, beforeLine: false)
        return result
    }

    /// Sorted, with overlapping ranges merged.
    private static func joined(_ ranges: [ClosedRange<TimeInterval>]) -> [ClosedRange<TimeInterval>] {
        var result: [ClosedRange<TimeInterval>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, range.lowerBound <= last.upperBound {
                result[result.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }
}

/// Runs a recording's pieces so that a failed piece is never skipped silently.
///
/// WhisperKit cuts long audio into pieces of up to 30 s. When one failed it only wrote a debug
/// log and returned the others, so up to 30 s of talk vanished as if nobody had spoken.
public enum EveryPiece {
    /// Runs all pieces, then the failed ones once more, one at a time (a failure is often memory
    /// pressure). Throws if a piece still fails, so the caller can use another engine or retry later.
    /// - Parameter run: gives one result per piece, in order.
    public static func run<Piece, Output>(
        _ pieces: [Piece], with run: ([Piece]) async -> [Result<Output, any Error>]
    ) async throws -> [Output] {
        let results = await run(pieces)
        try Task.checkCancellation()
        guard results.count == pieces.count else {
            throw OpenMicError.transcriptionFailed("\(results.count) of \(pieces.count) parts came back")
        }
        var outputs: [Output] = []
        for (piece, result) in zip(pieces, results) {
            if case .success(let output) = result {
                outputs.append(output)
                continue
            }
            let again = await run([piece])
            try Task.checkCancellation()
            guard let second = again.first else { throw OpenMicError.transcriptionFailed("A part came back empty") }
            outputs.append(try second.get())
        }
        return outputs
    }
}
