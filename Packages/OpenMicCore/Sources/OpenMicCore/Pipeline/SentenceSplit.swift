import Foundation

/// Cuts a long recognized line at its sentence ends, using word times.
///
/// With name hints in its prompt, Whisper returns a whole half minute as one line. A tap then
/// plays all of it, and one speaker gets all of it. Each sentence becomes its own line instead.
public enum SentenceSplit {
    public struct Piece: Equatable, Sendable {
        public var text: String
        /// Seconds from the start of the original line.
        public var start: Double
        public var end: Double
        /// Word times, relative to this piece's own start.
        public var words: [WordTime]
    }

    /// A shorter sentence said without a pause ("Right.") stays with the one before it.
    public static let minimumDuration: Double = 0.8
    public static let minimumWords = 2
    /// After this much quiet even a short sentence is its own line.
    public static let pause: Double = 0.5

    /// - Parameters:
    ///   - duration: the line's own length, which the last piece keeps.
    ///   - words: word times relative to the line's start.
    /// - Returns: two or more pieces, or nil when the line should stay whole (one sentence, or
    ///   the words don't add up to the text).
    public static func split(text: String, duration: Double, words: [WordTime]) -> [Piece]? {
        guard words.count > 1, normalized(words.map(\.text).joined()) == normalized(text) else { return nil }
        var runs: [Range<Int>] = []
        var first = 0
        for index in words.indices where index == words.count - 1 || endsSentence(words[index].text, next: words[index + 1].text) {
            runs.append(first..<(index + 1))
            first = index + 1
        }

        func isShort(_ run: Range<Int>) -> Bool {
            run.count < minimumWords || words[run.upperBound - 1].end - words[run.lowerBound].start < minimumDuration
        }
        var merged: [Range<Int>] = []
        for run in runs {
            if let last = merged.last, isShort(last) || isShort(run),
               words[run.lowerBound].start - words[last.upperBound - 1].end < pause {
                merged[merged.count - 1] = last.lowerBound..<run.upperBound
            } else {
                merged.append(run)
            }
        }
        guard merged.count > 1 else { return nil }

        return merged.enumerated().map { index, run in
            let slice = words[run]
            // The first piece keeps the line's start and the last one its end.
            let start = index == 0 ? 0 : slice.first!.start
            let heard = slice.map(\.end).max() ?? start
            return Piece(text: slice.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines),
                         start: start,
                         end: max(start, index == merged.count - 1 ? max(heard, duration) : heard),
                         words: slice.map { WordTime(text: $0.text, start: max(0, $0.start - start), end: max(0, $0.end - start)) })
        }
    }

    /// Titles and shortenings whose period doesn't end a sentence.
    private static let abbreviations: Set<String> = [
        "dr", "mr", "mrs", "ms", "prof", "st", "sr", "jr", "vs", "gen", "rep", "sen", "gov",
        "capt", "lt", "sgt", "rev", "ave", "approx", "dept", "e.g", "i.e",
    ]

    static func endsSentence(_ word: String, next: String) -> Bool {
        let closing = CharacterSet(charactersIn: "\"'”’)]»").union(.whitespacesAndNewlines)
        let bare = word.trimmingCharacters(in: closing)
        guard let mark = bare.last, ".?!…。？！".contains(mark) else { return false }
        let opening = CharacterSet(charactersIn: "\"'“‘([«¿¡-–—").union(.whitespacesAndNewlines)
        // "Wait... what" and "at 5 p.m. on Monday" carry on.
        if let letter = next.trimmingCharacters(in: opening).first, letter.isLowercase { return false }
        guard mark == "." else { return true }
        let stem = bare.trimmingCharacters(in: opening.union(CharacterSet(charactersIn: "."))).lowercased()
        if stem == "a.m" || stem == "p.m" { return true }
        if abbreviations.contains(stem) || stem.contains(".") && stem.contains(where: \.isLetter) { return false }
        // An initial: "J. Smith". ("So do I." does end.)
        return !(stem.count == 1 && stem.first!.isLetter && stem != "i")
    }

    private static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
