import Foundation

/// How much OpenMic tidies transcripts after speech recognition (Settings › Transcripts).
/// What was heard is always kept, so a cleaned line can be restored.
public enum TranscriptCleanupMode: String, CaseIterable, Identifiable, Sendable {
    /// Exactly what the recognizer heard.
    case asHeard
    /// Punctuation, capitals, fillers and repeated words only.
    case light
    /// Also fixes clearly misheard words using the surrounding lines (default).
    case smart

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .asHeard: "As heard"
        case .light: "Light"
        case .smart: "Smart"
        }
    }
    public var detail: String {
        switch self {
        case .asHeard: "Exactly what the recognizer heard"
        case .light: "Punctuation, fillers and repeats only"
        case .smart: "Also fixes misheard words from context"
        }
    }
    public static let `default`: TranscriptCleanupMode = .smart
}

/// Guardrails for model cleanup: a cleaned line is only accepted when it stays close to
/// what was heard, so the cleanup can't change who said what or invent facts.
public enum TranscriptCleanup {
    public struct Line: Sendable, Equatable {
        public let number: Int
        public let speaker: String
        public let text: String
        public init(number: Int, speaker: String, text: String) {
            self.number = number
            self.speaker = speaker
            self.text = text
        }
    }

    /// A batch for one model request: lines to clean, plus earlier lines shown only for context.
    public struct Window: Sendable, Equatable {
        public let context: [Line]
        public let lines: [Line]
    }

    /// Splits a transcript into batches of about `maxWords` words, each with up to
    /// `contextLines` preceding lines for context.
    public static func windows(_ lines: [Line], maxWords: Int = 250, contextLines: Int = 3) -> [Window] {
        var result: [Window] = []
        var start = 0
        while start < lines.count {
            var end = start
            var words = 0
            while end < lines.count, words == 0 || words + Chunker.wordCount(lines[end].text) <= maxWords {
                words += Chunker.wordCount(lines[end].text)
                end += 1
            }
            result.append(Window(context: Array(lines[max(0, start - contextLines)..<start]), lines: Array(lines[start..<end])))
            start = end
        }
        return result
    }

    /// The prompt text for a window: context lines marked, lines to clean numbered.
    public static func prompt(for window: Window) -> String {
        var out: [String] = []
        if !window.context.isEmpty {
            out.append("Earlier lines (context only, don't return these):")
            out += window.context.map { "\($0.speaker): \($0.text)" }
            out.append("")
        }
        out.append("Lines to clean:")
        out += window.lines.map { "[\($0.number)] \($0.speaker): \($0.text)" }
        return out.joined(separator: "\n")
    }

    static let numberWords: Set<String> = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                                           "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen",
                                           "nineteen", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety",
                                           "hundred", "thousand", "million", "first", "second", "third", "half", "quarter"]

    /// Lowercased words without punctuation ("Q3," → "q3").
    public static func words(_ text: String) -> [String] {
        text.lowercased()
            .split { !($0.isLetter || $0.isNumber || $0 == "'") }
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    /// Returns the cleaned text if it passes the guardrails for `mode`, else nil (keep as heard).
    public static func accept(original: String, cleaned: String, mode: TranscriptCleanupMode) -> String? {
        let cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard mode != .asHeard, !cleaned.isEmpty, cleaned != original else { return nil }
        let before = words(original), after = words(cleaned)
        guard !after.isEmpty else { return nil }
        switch mode {
        case .asHeard:
            return nil
        case .light:
            // Only removals (fillers, repeats) and punctuation/capitals: every kept word, in order.
            return isSubsequence(after, of: before) && after.count * 2 >= before.count ? cleaned : nil
        case .smart:
            // A few substitutions are fine ("service" → "survey"); rewriting the line is not.
            let distance = editDistance(before, after)
            let allowed = max(2, Int((Double(before.count) * 0.35).rounded(.up)))
            guard distance <= allowed,
                  after.count * 2 >= before.count,
                  after.count <= before.count + 3 else { return nil }
            // No new numbers unless the line already had numbers or number words ("cue three" → "Q3").
            let hadNumbers = before.contains { $0.contains(where: \.isNumber) || numberWords.contains($0) }
            let addsNumbers = after.contains { word in word.contains(where: \.isNumber) && !before.contains(word) }
            if addsNumbers && !hadNumbers { return nil }
            return cleaned
        }
    }

    static func isSubsequence(_ small: [String], of big: [String]) -> Bool {
        var index = big.startIndex
        for word in small {
            guard let found = big[index...].firstIndex(of: word) else { return false }
            index = big.index(after: found)
        }
        return true
    }

    /// Word-level Levenshtein distance.
    static func editDistance(_ a: [String], _ b: [String]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = a[i - 1] == b[j - 1]
                    ? previous[j - 1]
                    : 1 + min(previous[j - 1], previous[j], current[j - 1])
            }
            previous = current
        }
        return previous[b.count]
    }
}
