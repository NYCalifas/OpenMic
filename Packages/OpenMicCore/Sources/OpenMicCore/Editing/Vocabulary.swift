import Foundation

/// Word-level differences between a transcript line and the user's correction.
public enum TextDiff {
    /// Replaced word runs, e.g. "Jon said" → "John said" gives [("Jon", "John")].
    /// Only short runs (≤ 3 words each side) count; rewrites aren't vocabulary.
    public static func substitutions(from old: String, to new: String) -> [(from: String, to: String)] {
        let a = old.split(whereSeparator: \.isWhitespace).map(String.init)
        let b = new.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !a.isEmpty, !b.isEmpty, a.count * b.count <= 250_000 else { return [] }

        // Longest common subsequence table on normalized words.
        let na = a.map(normalize), nb = b.map(normalize)
        var table = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = na[i] == nb[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }

        var result: [(String, String)] = []
        var i = 0, j = 0
        var removed: [String] = [], added: [String] = []
        func flush() {
            if !removed.isEmpty, !added.isEmpty, removed.count <= 3, added.count <= 3 {
                result.append((removed.joined(separator: " "), added.joined(separator: " ")))
            }
            removed.removeAll()
            added.removeAll()
        }
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, na[i] == nb[j] {
                flush()
                i += 1
                j += 1
            } else if j < b.count, i == a.count || table[i][j + 1] >= table[i + 1][j] {
                added.append(strip(b[j]))
                j += 1
            } else {
                removed.append(strip(a[i]))
                i += 1
            }
        }
        flush()
        return result
    }

    static func normalize(_ word: String) -> String { strip(word).lowercased() }

    static func strip(_ word: String) -> String {
        word.trimmingCharacters(in: .punctuationCharacters.union(.symbols))
    }
}

/// Words and names the user keeps correcting. After `threshold` corrections to the
/// same word, it becomes a contextual hint for future transcription
/// (SpeechAnalyzer `AnalysisContext.contextualStrings`).
public struct PersonalVocabulary: Codable, Equatable, Sendable {
    public static let threshold = 2
    public static let maxTerms = 100

    /// Corrected word → number of times the user typed it as a fix.
    public private(set) var corrections: [String: Int] = [:]
    /// Last-used order, so the list stays within `maxTerms`.
    public private(set) var recent: [String] = []

    public init() {}

    /// Records the substitutions in one transcript edit.
    public mutating func learn(from old: String, to new: String) {
        for (from, to) in TextDiff.substitutions(from: old, to: new) {
            let term = to.trimmingCharacters(in: .whitespacesAndNewlines)
            // Case-only or punctuation-only edits and tiny words aren't vocabulary.
            guard term.count >= 2, from.lowercased() != term.lowercased(),
                  !HybridRanker.stopWords.contains(term.lowercased()) else { continue }
            corrections[term, default: 0] += 1
            recent.removeAll { $0 == term }
            recent.append(term)
        }
        while recent.count > Self.maxTerms * 2 {
            let dropped = recent.removeFirst()
            corrections[dropped] = nil
        }
    }

    /// Terms to bias transcription toward, most recently corrected first.
    public var terms: [String] {
        Array(recent.reversed().filter { (corrections[$0] ?? 0) >= Self.threshold }.prefix(Self.maxTerms))
    }

    public mutating func remove(_ term: String) {
        corrections[term] = nil
        recent.removeAll { $0 == term }
    }
}
