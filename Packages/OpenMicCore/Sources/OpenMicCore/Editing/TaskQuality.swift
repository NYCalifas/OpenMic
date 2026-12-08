import Foundation

/// Is a to-do a real commitment? Flags vague ideas and remembers items the user said are
/// "Not a to-do", so similar ones are skipped the next time a summary is written.
public enum TaskQuality {
    /// Wishes, ideas and "maybe someday" phrasing: shown with "Sounds like an idea, not a task".
    private static let vaguePhrases = [
        "maybe", "someday", "some day", "sometime", "at some point", "one day", "would like to", "would be nice",
        "wish", "try out", "explore", "experiment with", "think about", "consider", "play around", "look into the idea",
        "via this channel", "in general", "keep in mind",
    ]

    public static func isVague(_ task: String) -> Bool {
        let text = " " + task.lowercased() + " "
        return vaguePhrases.contains { text.contains(" \($0) ") || text.contains(" \($0),") || text.contains(" \($0).") }
    }

    private static let stopWords: Set<String> = [
        "a", "an", "the", "to", "and", "or", "of", "for", "in", "on", "at", "by", "with", "via", "this", "that",
        "you", "your", "my", "me", "i", "we", "it", "is", "are", "be", "get", "some", "other", "up", "out", "new",
    ]

    /// Content words, lowercased, without punctuation or stop words ("Try out new tech" → ["try", "tech"]).
    public static func keywords(_ text: String) -> Set<String> {
        let words = text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
        return Set(words.filter { $0.count > 1 && !stopWords.contains($0) })
    }

    /// Word overlap (Jaccard) between two to-dos, 0…1.
    public static func similarity(_ lhs: String, _ rhs: String) -> Double {
        let a = keywords(lhs), b = keywords(rhs)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        return Double(a.intersection(b).count) / Double(a.union(b).count)
    }
}

/// To-dos the user marked "Not a to-do". Similar new ones (≥ 60% word overlap) are skipped.
public struct DismissedTasks: Codable, Equatable, Sendable {
    public static let matchThreshold = 0.6
    public static let limit = 200
    public private(set) var texts: [String]

    public init(texts: [String] = []) { self.texts = texts }

    public mutating func add(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !TaskQuality.keywords(trimmed).isEmpty else { return }
        texts.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        texts.append(trimmed)
        if texts.count > Self.limit { texts.removeFirst(texts.count - Self.limit) }
    }

    /// Undo of "Not a to-do".
    public mutating func remove(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        texts.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    public func matches(_ task: String) -> Bool {
        texts.contains { TaskQuality.similarity($0, task) >= Self.matchThreshold }
    }
}
