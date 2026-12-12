import Foundation

/// Meetings are named "Meeting: …" so they stand out in Today and the Library and are easy to search.
/// Everyday chats never carry the prefix, so switching a meeting to Everyday removes it.
public enum MeetingTitle {
    public static let prefix = "Meeting: "

    /// The title with "Meeting: " added for meetings and removed for anything else. Never doubled.
    public static func titled(_ title: String, kind: ConversationKind?) -> String {
        let bare = bare(title)
        guard kind == .meeting, !bare.isEmpty else { return bare }
        return prefix + bare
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
