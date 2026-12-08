import Foundation

/// Code-side cleanup of generated summaries, so the layout doesn't depend on the
/// model following instructions: inline lists become bullets, and notes that only
/// repeat the summary are dropped.
public enum SummaryCleanup {
    /// A sentence holding a list of 3+ short items ("get strawberries, blueberries, bananas and limes")
    /// split into a lead ("You agreed to get") and its items.
    public struct InlineList: Equatable, Sendable {
        public var lead: String
        public var items: [String]
    }

    static let maxItemWords = 5

    public static func inlineList(in sentence: String) -> InlineList? {
        var text = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = text.last, ".!;".contains(last) { text.removeLast() }
        var parts = text.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2 else { return nil }
        // "a, b and c" / "a, b, and c": split the last part on its conjunction.
        if let last = parts.last {
            for joiner in [" and ", " or ", "and ", "or "] {
                if let range = last.range(of: joiner, options: last.hasPrefix(joiner) ? .anchored : .backwards) {
                    let before = last[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                    let after = last[range.upperBound...].trimmingCharacters(in: .whitespaces)
                    parts.removeLast()
                    if !before.isEmpty { parts.append(before) }
                    parts.append(after)
                    break
                }
            }
        }
        guard parts.count >= 3, !parts.contains(where: \.isEmpty) else { return nil }
        let rest = Array(parts.dropFirst())
        guard rest.allSatisfy({ words($0).count <= maxItemWords }) else { return nil }
        // The first item is the end of the first part; its length is like the others'.
        let typical = rest.map { words($0).count }.sorted()[rest.count / 2]
        let firstWords = words(parts[0])
        guard firstWords.count > typical else { return nil }      // no lead: not a sentence with a list
        let lead = firstWords.dropLast(typical).joined(separator: " ")
        let first = firstWords.suffix(typical).joined(separator: " ")
        let items = ([first] + rest).map(capitalizedFirst)
        return InlineList(lead: lead, items: items)
    }

    /// Splits unlabeled summary sentences that carry a 3+ item list into a labeled bullet group.
    /// Pinned or edited sentences are left alone. Groups are renumbered in order.
    public static func expandLists(_ items: [SourcedText]) -> [SourcedText] {
        var result: [SourcedText] = []
        var group = -1
        var previousGroup: Int?
        for item in items {
            if let list = item.label == nil && !item.isLocked ? inlineList(in: item.text) : nil {
                group += 1
                let label = capitalizedFirst(list.lead)
                for text in list.items {
                    result.append(SourcedText(text: text, sourceIDs: item.sourceIDs, group: group, label: label,
                                              section: item.section, category: item.category, date: item.date))
                }
                previousGroup = nil                                   // what follows starts a new block
                continue
            }
            if item.group != previousGroup { group += 1 }
            previousGroup = item.group
            var copy = item
            copy.group = group
            result.append(copy)
        }
        return result
    }

    /// Drops notes whose words all already appear in the summary ("Acme grocery store").
    public static func removeRepeats(_ notes: [SourcedText], of summary: [SourcedText]) -> [SourcedText] {
        let said = Set(summary.flatMap { contentWords($0.text) })
        return notes.filter { note in
            let mine = contentWords(note.text)
            return note.isLocked || mine.isEmpty || !mine.allSatisfy(said.contains)
        }
    }

    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    static func contentWords(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.letters.union(.decimalDigits).inverted)
            .filter { $0.count > 2 }
            .map { $0.hasSuffix("s") && $0.count > 3 ? String($0.dropLast()) : $0 }
    }

    static func capitalizedFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }
}
