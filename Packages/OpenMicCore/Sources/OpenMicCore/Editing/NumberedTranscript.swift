import Foundation

/// The transcript as the language model sees it: one numbered line per segment,
/// so the model can cite where each sentence, key point and to-do came from.
///
///     [1] Me: We moved the launch to Friday.
///     [2] Maya: I'll tell design.
public struct NumberedTranscript: Sendable, Equatable {
    public let text: String
    /// Line number (1-based) → segment id.
    public let ids: [Int: UUID]

    public init(lines: [TranscriptLine], speakerName: (String) -> String) {
        var out: [String] = []
        var ids: [Int: UUID] = [:]
        for line in lines {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let number = out.count + 1
            out.append("[\(number)] \(line.speakerKey.map(speakerName) ?? "Unknown"): \(text)")
            if let id = line.id { ids[number] = id }
        }
        self.text = out.joined(separator: "\n")
        self.ids = ids
    }

    /// Maps cited line numbers to segment ids, dropping invalid numbers and duplicates.
    public func sourceIDs(for lineNumbers: [Int]) -> [UUID] {
        var seen = Set<UUID>()
        return lineNumbers.sorted().compactMap { ids[$0] }.filter { seen.insert($0).inserted }
    }
}

/// Finds likely source lines for text that has no recorded sources (sample data,
/// conversations summarized before source links existed) by keyword overlap.
public enum SourceMatcher {
    public static func match(_ text: String, in lines: [(id: UUID, text: String)], limit: Int = 2) -> [UUID] {
        let terms = HybridRanker.terms(text)
        guard !terms.isEmpty else { return [] }
        let scored = lines.map { line -> (UUID, Int) in
            (line.id, terms.intersection(HybridRanker.terms(line.text)).count)
        }
        return scored.filter { $0.1 > 0 }
            .sorted { $0.1 > $1.1 }
            .prefix(limit)
            .map(\.0)
    }
}
