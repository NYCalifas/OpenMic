import Foundation

/// One recognized word and when it was said, in seconds from the start of its line.
public struct WordTime: Codable, Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double

    public init(text: String, start: Double, end: Double) {
        self.text = text; self.start = start; self.end = end
    }

    /// Stored on a transcript line as compact JSON.
    public static func encode(_ words: [WordTime]) -> Data? {
        words.isEmpty ? nil : try? JSONEncoder().encode(words)
    }

    public static func decode(_ data: Data?) -> [WordTime] {
        guard let data else { return [] }
        return (try? JSONDecoder().decode([WordTime].self, from: data)) ?? []
    }
}

/// Speech recognizers return long lines that can hold two voices ("Is it eight? Milford has eight.").
/// Each line used to get one speaker by majority, so the shorter voice was swallowed.
/// This cuts a line where the diarizer hears the voice change, using word timings.
/// A cut needs real speech on both sides; anything shorter stays with its neighbour.
public enum LineSplit {
    public struct Piece: Equatable, Sendable {
        public var text: String
        /// Seconds from the start of the original line.
        public var start: Double
        public var end: Double
        public var speakerKey: String?
        /// Word times, relative to this piece's own start.
        public var words: [WordTime]
    }

    /// Shortest piece that becomes its own line.
    public static let minimumDuration: Double = 0.8
    public static let minimumWords = 2

    /// - Parameters:
    ///   - text: the line as heard. If the words don't add up to it, the line isn't split.
    ///   - words: word times relative to the line's start.
    ///   - lineStart: where the line starts on the diarizer's clock (seconds).
    ///   - turns: the diarizer's turns on that same clock.
    /// - Returns: two or more pieces, or nil when the line should stay whole.
    public static func split(text: String, words: [WordTime], lineStart: Double, turns: [SpeakerTurn]) -> [Piece]? {
        guard words.count >= minimumWords * 2, normalized(words.map(\.text).joined()) == normalized(text) else { return nil }

        // Who says each word (nil when no turn covers it).
        let keys = words.map { SpeakerTurns.speaker(from: lineStart + $0.start, to: lineStart + max($0.end, $0.start + 0.01), in: turns) }

        // Runs of words by the same speaker; words nobody covers stay with the run before them.
        var runs: [(key: String?, words: Range<Int>)] = []
        for index in words.indices {
            let key = keys[index] ?? runs.last?.key
            if let last = runs.last, last.key == key || keys[index] == nil {
                runs[runs.count - 1].words = last.words.lowerBound..<(index + 1)
            } else {
                runs.append((key, index..<(index + 1)))
            }
        }
        // A leading run nobody covered goes to whoever speaks next.
        if runs.count > 1, runs[0].key == nil {
            runs[1].words = 0..<runs[1].words.upperBound
            runs.removeFirst()
        }

        // Too-short runs (a cough, a clipped word) join their neighbour.
        func isShort(_ run: (key: String?, words: Range<Int>)) -> Bool {
            run.words.count < minimumWords
                || words[run.words.upperBound - 1].end - words[run.words.lowerBound].start < minimumDuration
        }
        var changed = true
        while changed, runs.count > 1 {
            changed = false
            guard let index = runs.indices.first(where: { isShort(runs[$0]) }) else { break }
            let into = index == 0 ? 1 : index - 1
            let lower = min(runs[index].words.lowerBound, runs[into].words.lowerBound)
            let upper = max(runs[index].words.upperBound, runs[into].words.upperBound)
            runs[into].words = lower..<upper
            runs.remove(at: index)
            // Neighbours that now share a speaker become one run.
            var merged: [(key: String?, words: Range<Int>)] = []
            for run in runs {
                if let last = merged.last, last.key == run.key {
                    merged[merged.count - 1].words = last.words.lowerBound..<run.words.upperBound
                } else {
                    merged.append(run)
                }
            }
            runs = merged
            changed = true
        }
        guard runs.count > 1 else { return nil }

        return runs.map { run in
            let slice = Array(words[run.words])
            let start = slice[0].start
            return Piece(text: slice.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines),
                         start: start,
                         end: max(start, slice.map(\.end).max() ?? start),
                         speakerKey: run.key,
                         words: slice.map { WordTime(text: $0.text, start: $0.start - start, end: $0.end - start) })
        }
    }

    private static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
