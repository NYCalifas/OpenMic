import Foundation

/// What kind of conversation this was, which decides the summary format.
/// Meetings get standard minutes; everything else gets "the Gist".
public enum ConversationKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case meeting
    case everyday

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .meeting: "Meeting"
        case .everyday: "Everyday"
        }
    }

    /// Menu wording ("Summarize this conversation as…").
    public var formatName: String {
        switch self {
        case .meeting: "Meeting minutes"
        case .everyday: "Everyday"
        }
    }

    public var symbol: String {
        switch self {
        case .meeting: "calendar"
        case .everyday: "cup.and.saucer"
        }
    }
}

/// Extra sections of meeting minutes and the Gist. Summary sentences
/// ("Discussion" / "The gist") stay in `summaryItems`; to-dos stay in `taskItems`.
public enum SummarySection: String, Codable, CaseIterable, Sendable {
    // Meeting minutes
    case purpose, decision, openQuestion, nextMeeting
    // The Gist
    case remember, followUp

    public var title: String {
        switch self {
        case .purpose: "Purpose"
        case .decision: "Decisions"
        case .openQuestion: "Open questions"
        case .nextMeeting: "Next meeting"
        case .remember: "Worth remembering"
        case .followUp: "Follow-ups"
        }
    }

    public static func sections(for kind: ConversationKind) -> [SummarySection] {
        switch kind {
        case .meeting: [.purpose, .decision, .openQuestion, .nextMeeting, .followUp]
        case .everyday: [.remember, .followUp]
        }
    }
}

/// What a "Worth remembering" note is about (shown as an SF Symbol).
public enum NoteCategory: String, Codable, CaseIterable, Sendable {
    case person, place, date, recommendation, number, other

    public init(loose value: String) {
        let key = value.lowercased().filter(\.isLetter)
        self = Self.allCases.first { key.hasPrefix($0.rawValue) } ?? .other
    }

    public var symbol: String {
        switch self {
        case .person: "person.fill"
        case .place: "mappin.and.ellipse"
        case .date: "calendar"
        case .recommendation: "star.fill"
        case .number: "number"
        case .other: "lightbulb.fill"
        }
    }
}

/// A calendar event that overlaps a conversation (read on device, opt-in).
public struct CalendarMatch: Sendable, Equatable {
    public var title: String
    public var start: Date
    public var end: Date
    public var attendees: [String]
    public var location: String?
    /// Next occurrence of a repeating event, for "Next meeting".
    public var nextOccurrence: Date?

    public init(title: String, start: Date, end: Date, attendees: [String] = [],
                location: String? = nil, nextOccurrence: Date? = nil) {
        self.title = title
        self.start = start
        self.end = end
        self.attendees = attendees
        self.location = location
        self.nextOccurrence = nextOccurrence
    }
}

/// Decides meeting vs. everyday from signals available on device.
/// A calendar event is the strongest signal; without one, length near 15/30/60 min,
/// three or more speakers, meeting phrases, a Work place and business hours add up.
public enum ConversationKindDetector {
    public struct Result: Sendable, Equatable {
        public var kind: ConversationKind
        /// Shown next to the badge ("from your calendar").
        public var reason: String
    }

    static let meetingPhrases = [
        "agenda", "action item", "next steps", "let's get started", "get started", "meeting notes",
        "status update", "standup", "stand-up", "sync", "deadline", "quarter", "roadmap",
        "follow up", "follow-up", "deliverable", "stakeholder", "kick off", "kickoff",
        "let's wrap", "wrap up", "any questions", "circle back", "timeline", "q1", "q2", "q3", "q4",
    ]

    public static func detect(start: Date, end: Date, speakerCount: Int, transcript: String,
                              placeName: String?, event: CalendarMatch?,
                              calendar: Calendar = .current) -> Result {
        let duration = end.timeIntervalSince(start)
        if let event, overlaps(event, start: start, end: end) {
            return Result(kind: .meeting, reason: "from your calendar")
        }
        guard duration >= 5 * 60 else { return Result(kind: .everyday, reason: "short conversation") }

        var score = 0.0
        let minutes = duration / 60
        if [15.0, 30, 45, 60].contains(where: { abs(minutes - $0) <= 4 }) { score += 1 }
        if speakerCount >= 3 { score += 1 }
        let text = transcript.lowercased()
        let hits = meetingPhrases.filter { text.contains($0) }.count
        if hits >= 4 { score += 2 } else if hits >= 2 { score += 1 }
        if let placeName, placeName.localizedCaseInsensitiveContains("work") || placeName.localizedCaseInsensitiveContains("office") {
            score += 1
        }
        let hour = calendar.component(.hour, from: start)
        let weekday = calendar.component(.weekday, from: start)
        if (8..<18).contains(hour), (2...6).contains(weekday) { score += 0.5 }

        return score >= 2.5
            ? Result(kind: .meeting, reason: "sounds like a meeting")
            : Result(kind: .everyday, reason: "not a scheduled meeting")
    }

    /// At least half the conversation falls inside the event (or half the event is covered).
    static func overlaps(_ event: CalendarMatch, start: Date, end: Date) -> Bool {
        let shared = min(end, event.end).timeIntervalSince(max(start, event.start))
        guard shared > 0 else { return false }
        let conversation = max(end.timeIntervalSince(start), 1)
        let meeting = max(event.end.timeIntervalSince(event.start), 1)
        return shared / conversation >= 0.5 || shared / meeting >= 0.5
    }
}

/// Fixes the model's to-do tag with what OpenMic knows about the conversation:
/// "Work" only comes from a work context (a meeting, a Work place or a calendar event).
public enum TaskTagRules {
    public static func adjust(_ tags: [TaskTag], kind: ConversationKind?, isWorkContext: Bool) -> [TaskTag] {
        let workContext = isWorkContext || kind == .meeting
        var result = tags.map { tag -> TaskTag in
            tag == .work && !workContext ? .personal : tag
        }
        if result.isEmpty { result = [workContext ? .work : .personal] }
        var seen: Set<TaskTag> = []
        return result.filter { seen.insert($0).inserted }
    }

    /// A place OpenMic named Work (or an office), or a calendar event during the conversation.
    public static func isWorkContext(placeName: String?, hasCalendarEvent: Bool) -> Bool {
        if hasCalendarEvent { return true }
        guard let placeName else { return false }
        return ["work", "office"].contains { placeName.localizedCaseInsensitiveContains($0) }
    }
}
