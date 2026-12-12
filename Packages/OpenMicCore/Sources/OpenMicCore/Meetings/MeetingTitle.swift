import Foundation

/// Sure meetings are named "Meeting: …" so they stand out in Today and the Library and are easy to search:
/// calendar meetings, meetings found with high confidence (clear start and end phrases), and ones you marked.
/// Everything else never carries the prefix, so switching a meeting to Everyday removes it.
public enum MeetingTitle {
    public static let prefix = "Meeting: "

    /// The title with "Meeting: " added for a sure meeting and removed for anything else. Never doubled.
    public static func titled(_ title: String, isSureMeeting: Bool) -> String {
        let bare = bare(title)
        guard isSureMeeting, !bare.isEmpty else { return bare }
        return prefix + bare
    }

    /// A meeting that gets the prefix: from the calendar, marked by you, or found with high confidence.
    /// "Probably a meeting" (unclear end) and length/speaker guesses don't, until you split or mark it.
    public static func isSureMeeting(kind: ConversationKind?, hasCalendarEvent: Bool, userSet: Bool,
                                     detected: MeetingConfidence?) -> Bool {
        guard kind == .meeting else { return false }
        return hasCalendarEvent || userSet || detected == .high
    }

    /// The title without a leading "Meeting:" (any case, any spacing), e.g. for an email subject.
    public static func bare(_ title: String) -> String {
        var text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        while let range = text.range(of: #"^meeting\s*[:\-–—]\s*"#, options: [.regularExpression, .caseInsensitive]) {
            text.removeSubrange(range)
        }
        return text
    }

    public static func hasPrefix(_ title: String) -> Bool { bare(title) != title.trimmingCharacters(in: .whitespacesAndNewlines) }
}
