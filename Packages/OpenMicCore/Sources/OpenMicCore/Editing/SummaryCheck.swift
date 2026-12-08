import Foundation

/// Checks generated summary sentences against the transcript lines they cite.
/// The model gives a verdict per statement; these rules decide what to keep.
public enum SummaryCheck {
    public enum Verdict: String, CaseIterable, Sendable {
        case supported, corrected, unsupported
    }

    public struct Result: Sendable, Equatable {
        public let index: Int
        public let verdict: Verdict
        /// The fixed statement, for `.corrected`.
        public let corrected: String?
        public init(index: Int, verdict: Verdict, corrected: String? = nil) {
            self.index = index
            self.verdict = verdict
            self.corrected = corrected
        }
    }

    public struct Outcome: Sendable, Equatable {
        /// Per statement: the text to keep (original or corrected), or nil to drop it.
        public let texts: [String?]
        public let corrections: Int
        public let removed: Int
    }

    /// Applies verdicts to statements. Statements without a verdict are kept as they are.
    /// If the check would drop more than half of them, it's more likely the check failed
    /// than the summary, so nothing is dropped (corrections still apply).
    public static func apply(_ statements: [String], results: [Result]) -> Outcome {
        let byIndex = Dictionary(results.map { ($0.index, $0) }, uniquingKeysWith: { first, _ in first })
        let unsupported = statements.indices.filter { byIndex[$0]?.verdict == .unsupported }.count
        let allowDrops = unsupported * 2 <= statements.count
        var corrections = 0, removed = 0
        let texts: [String?] = statements.enumerated().map { index, original in
            guard let result = byIndex[index] else { return original }
            switch result.verdict {
            case .supported:
                return original
            case .unsupported:
                guard allowDrops else { return original }
                removed += 1
                return nil
            case .corrected:
                let fixed = result.corrected?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !fixed.isEmpty, fixed != original, fixed.count <= original.count * 2 + 20 else { return original }
                corrections += 1
                return fixed
            }
        }
        return Outcome(texts: texts, corrections: corrections, removed: removed)
    }

    /// "[12] Maya: text" lines → [12: "Maya: text"].
    public static func lineTexts(_ numberedTranscript: String) -> [Int: String] {
        var out: [Int: String] = [:]
        for line in numberedTranscript.split(separator: "\n") {
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]"),
                  let number = Int(line[line.index(after: line.startIndex)..<close]) else { continue }
            out[number] = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
        }
        return out
    }
}
