import Foundation

/// Generated text addresses the phone's owner as "you", never by the speaker label
/// "Me" ("Me is reminded to do laundry" → "You are reminded to do laundry").
public enum OwnerVoice {
    static let irregular = ["is": "are", "was": "were", "has": "have", "does": "do", "isn't": "aren't",
                            "wasn't": "weren't", "hasn't": "haven't", "doesn't": "don't", "am": "are"]

    /// - Parameter ownerName: the user's first name (Settings), also rewritten to "you".
    /// Words after which "Me" is the subject of a clause ("check if Me needs" → "check if you need").
    static let subjectIntro: Set<String> = ["if", "whether", "that", "when", "because", "so", "and", "but", "while", "until",
                                            "before", "after", "once", "unless"]

    public static func rewrite(_ text: String, ownerName: String? = nil) -> String {
        var text = text
        if let name = ownerName?.trimmingCharacters(in: .whitespaces), name.count > 1 {
            text = text.replacingOccurrences(of: "\\b\(NSRegularExpression.escapedPattern(for: name))\\b",
                                             with: "Me", options: .regularExpression)
        }
        var words = text.components(separatedBy: " ")
        var atSentenceStart = true
        for i in words.indices {
            let word = words[i]
            let core = word.trimmingCharacters(in: .punctuationCharacters)
            defer { atSentenceStart = word.hasSuffix(".") || word.hasSuffix("!") || word.hasSuffix("?") || word.hasSuffix(":") }
            guard core == "Me" || core == "Me's" || core == "Me’s" else { continue }
            let possessive = core != "Me"
            let replacement = possessive ? (atSentenceStart ? "Your" : "your") : (atSentenceStart ? "You" : "you")
            words[i] = word.replacingOccurrences(of: core, with: replacement)
            // "Me needs" → "You need": only when "Me" is the subject opening a sentence.
            let afterClause = i > 0 && subjectIntro.contains(words[i - 1].lowercased())
            if !possessive, atSentenceStart || afterClause, word == core, i + 1 < words.count {
                words[i + 1] = conjugated(words[i + 1])
            }
        }
        return words.joined(separator: " ")
    }

    static func conjugated(_ word: String) -> String {
        let core = word.trimmingCharacters(in: .punctuationCharacters)
        let lower = core.lowercased()
        var plain = lower
        if let mapped = irregular[lower] {
            plain = mapped
        } else if lower.hasSuffix("ies"), lower.count > 4 {
            plain = String(lower.dropLast(3)) + "y"
        } else if ["sses", "shes", "ches", "xes", "zes", "oes"].contains(where: lower.hasSuffix) {
            plain = String(lower.dropLast(2))
        } else if lower.hasSuffix("s"), !lower.hasSuffix("ss"), !lower.hasSuffix("us"), lower.count > 2 {
            plain = String(lower.dropLast())
        }
        return plain == lower ? word : word.replacingOccurrences(of: core, with: plain)
    }
}
