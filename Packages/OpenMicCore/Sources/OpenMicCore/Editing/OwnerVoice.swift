import Foundation

/// Generated text addresses the phone's owner as "you", never by the speaker label
/// "Me" ("Me is reminded to do laundry" → "You are reminded to do laundry").
public enum OwnerVoice {
    static let irregular = ["is": "are", "was": "were", "has": "have", "does": "do", "isn't": "aren't",
                            "wasn't": "weren't", "hasn't": "haven't", "doesn't": "don't", "am": "are"]

    public static func rewrite(_ text: String) -> String {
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
            if !possessive, atSentenceStart, word == core, i + 1 < words.count {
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
