import Foundation

/// Settings › Meeting Minutes › Send. Phase 1 is on device: "Ask" shows a notification when
/// minutes are ready (Send / Review First / Not Now); iOS never lets an app send mail silently,
/// so Send opens a prefilled email. "Always" (auto-send) is phase 2 and needs a sender.
public enum MinutesSendMode: String, CaseIterable, Identifiable, Sendable {
    case ask, never
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .ask: "Ask"
        case .never: "Never"
        }
    }
}

/// What goes into the email (Settings › Meeting Minutes › Include).
public struct MinutesOptions: Equatable, Sendable {
    public var includeActionsAndDecisions = true
    public var includeDiscussion = true
    /// Write the owner's first name instead of "you" (minutes are read by others).
    public var useOwnerName = true
    public var ownerName: String?
    public var includeTranscript = false

    public init(includeActionsAndDecisions: Bool = true, includeDiscussion: Bool = true, useOwnerName: Bool = true,
                ownerName: String? = nil, includeTranscript: Bool = false) {
        self.includeActionsAndDecisions = includeActionsAndDecisions
        self.includeDiscussion = includeDiscussion
        self.useOwnerName = useOwnerName
        self.ownerName = ownerName
        self.includeTranscript = includeTranscript
    }
}

/// Meeting minutes as plain values, ready to render as an email.
public struct MinutesDocument: Equatable, Sendable {
    public struct ActionItem: Equatable, Sendable {
        public var owner: String
        public var task: String
        public var due: Date?
        public init(owner: String, task: String, due: Date? = nil) {
            self.owner = owner
            self.task = task
            self.due = due
        }
    }

    public var title: String
    public var start: Date
    public var end: Date?
    public var place: String?
    public var attendees: [String]
    public var purpose: String?
    public var discussion: [String]
    public var decisions: [String]
    public var actionItems: [ActionItem]
    public var openQuestions: [String]
    public var nextMeeting: String?
    /// "Speaker: text" lines, only used when the transcript is included.
    public var transcript: [String]

    public init(title: String, start: Date, end: Date? = nil, place: String? = nil, attendees: [String] = [],
                purpose: String? = nil, discussion: [String] = [], decisions: [String] = [],
                actionItems: [ActionItem] = [], openQuestions: [String] = [], nextMeeting: String? = nil,
                transcript: [String] = []) {
        self.title = title
        self.start = start
        self.end = end
        self.place = place
        self.attendees = attendees
        self.purpose = purpose
        self.discussion = discussion
        self.decisions = decisions
        self.actionItems = actionItems
        self.openQuestions = openQuestions
        self.nextMeeting = nextMeeting
        self.transcript = transcript
    }
}

public enum MinutesEmail {
    public struct Section: Equatable, Sendable {
        public var title: String
        public var lines: [String]
        public var bulleted: Bool
    }

    public static func subject(_ doc: MinutesDocument, calendar: Calendar = .current) -> String {
        "Minutes: \(doc.title) · \(doc.start.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, calendar: calendar)))"
    }

    /// The sections in standard minutes order, after the include options and "you" → name.
    public static func sections(_ doc: MinutesDocument, options: MinutesOptions, calendar: Calendar = .current) -> [Section] {
        let name = options.useOwnerName ? options.ownerName?.trimmingCharacters(in: .whitespaces) : nil
        func fix(_ text: String) -> String { name.map { replaceYou(in: text, with: $0) } ?? text }
        func owner(_ raw: String) -> String {
            let normalized = TaskOwner.normalize(raw)
            if normalized == TaskOwner.me, let name, !name.isEmpty { return name }
            return normalized == TaskOwner.me ? "You" : normalized
        }
        var result: [Section] = []
        var when = doc.start.formatted(Date.FormatStyle(date: .complete, time: .shortened, calendar: calendar))
        if let end = doc.end { when += " – " + end.formatted(Date.FormatStyle(date: .omitted, time: .shortened, calendar: calendar)) }
        var header = ["When: " + when]
        if let place = doc.place, !place.isEmpty { header.append("Where: " + place) }
        if !doc.attendees.isEmpty { header.append("Attendees: " + doc.attendees.joined(separator: ", ")) }
        result.append(Section(title: doc.title, lines: header, bulleted: false))
        if let purpose = doc.purpose, !purpose.isEmpty { result.append(Section(title: "Purpose", lines: [fix(purpose)], bulleted: false)) }
        if options.includeDiscussion, !doc.discussion.isEmpty {
            result.append(Section(title: "Discussion", lines: doc.discussion.map(fix), bulleted: true))
        }
        if options.includeActionsAndDecisions {
            if !doc.decisions.isEmpty { result.append(Section(title: "Decisions", lines: doc.decisions.map(fix), bulleted: true)) }
            if !doc.actionItems.isEmpty {
                result.append(Section(title: "Action items", lines: doc.actionItems.map { item in
                    var line = "\(owner(item.owner)): \(fix(item.task))"
                    if let due = item.due { line += " (due \(due.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, calendar: calendar))))" }
                    return line
                }, bulleted: true))
            }
        }
        if !doc.openQuestions.isEmpty { result.append(Section(title: "Open questions", lines: doc.openQuestions.map(fix), bulleted: true)) }
        if let next = doc.nextMeeting, !next.isEmpty { result.append(Section(title: "Next meeting", lines: [fix(next)], bulleted: false)) }
        if options.includeTranscript, !doc.transcript.isEmpty {
            result.append(Section(title: "Transcript", lines: doc.transcript, bulleted: false))
        }
        return result
    }

    public static func plainText(_ doc: MinutesDocument, options: MinutesOptions, calendar: Calendar = .current) -> String {
        sections(doc, options: options, calendar: calendar).map { section in
            ([section.title] + section.lines.map { section.bulleted ? "• " + $0 : $0 }).joined(separator: "\n")
        }.joined(separator: "\n\n") + "\n\n" + footer
    }

    public static func html(_ doc: MinutesDocument, options: MinutesOptions, calendar: Calendar = .current) -> String {
        let parts = sections(doc, options: options, calendar: calendar).enumerated().map { index, section in
            let heading = index == 0 ? "<h2>\(escape(section.title))</h2>" : "<h3>\(escape(section.title))</h3>"
            let body = section.bulleted
                ? "<ul>" + section.lines.map { "<li>\(escape($0))</li>" }.joined() + "</ul>"
                : section.lines.map { "<p>\(escape($0))</p>" }.joined()
            return heading + body
        }
        return "<html><body style=\"font-family:-apple-system,Helvetica,Arial,sans-serif\">" + parts.joined()
            + "<p style=\"color:#888;font-size:12px\">\(escape(footer))</p></body></html>"
    }

    public static let footer = "Written on iPhone by OpenMic from the meeting's transcript. Please check before relying on it."

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// "You'll send the deck" → "Harvey will send the deck"; "your notes" → "Harvey's notes".
    public static func replaceYou(in text: String, with name: String) -> String {
        guard !name.isEmpty else { return text }
        let rules: [(String, String)] = [
            ("you're", "\(name) is"), ("you'll", "\(name) will"), ("you've", "\(name) has"), ("you'd", "\(name) would"),
            ("yourself", name), ("yours", "\(name)'s"), ("your", "\(name)'s"), ("you", name),
        ]
        var result = text
        for (word, replacement) in rules {
            let pattern = "\\b" + NSRegularExpression.escapedPattern(for: word).replacingOccurrences(of: "'", with: "['’]") + "\\b"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: NSRegularExpression.escapedTemplate(for: replacement))
        }
        return result
    }

    /// Ask mode: notify when a meeting's minutes are ready.
    public static func shouldPrompt(mode: MinutesSendMode, isMeeting: Bool, hasCalendarEvent: Bool,
                                    onlyCalendarMeetings: Bool, alreadyPrompted: Bool) -> Bool {
        mode == .ask && isMeeting && !alreadyPrompted && (!onlyCalendarMeetings || hasCalendarEvent)
    }
}
