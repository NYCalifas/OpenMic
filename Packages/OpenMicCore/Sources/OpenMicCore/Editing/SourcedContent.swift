import Foundation

/// A summary sentence or key point, linked to the transcript lines it came from.
/// Stored on the conversation; the transcript is the single source of truth.
public struct SourcedText: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var text: String
    /// Transcript segment ids this item was derived from (tap → scroll there).
    public var sourceIDs: [UUID]
    /// Pinned or hand-edited items survive "Update summary".
    public var isPinned: Bool
    public var isUserEdited: Bool

    public init(id: UUID = UUID(), text: String, sourceIDs: [UUID] = [],
                isPinned: Bool = false, isUserEdited: Bool = false) {
        self.id = id
        self.text = text
        self.sourceIDs = sourceIDs
        self.isPinned = isPinned
        self.isUserEdited = isUserEdited
    }

    /// Kept as-is when the summary is regenerated.
    public var isLocked: Bool { isPinned || isUserEdited }
}

/// Suggested categories for to-dos. The model picks one; the user can change it.
public enum TaskTag: String, CaseIterable, Codable, Sendable, Identifiable {
    case work = "Work"
    case personal = "Personal"
    case followUp = "Follow-up"
    case errand = "Errand"

    public var id: String { rawValue }

    /// Accepts the model's spelling variants ("follow up", "WORK").
    public init?(loose value: String) {
        let key = value.lowercased().filter(\.isLetter)
        guard let match = Self.allCases.first(where: { $0.rawValue.lowercased().filter(\.isLetter) == key }) else { return nil }
        self = match
    }
}

/// A to-do attributed to whoever committed to it, with the user's own state.
public struct TaskItem: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var task: String
    public var owner: String
    public var sourceIDs: [UUID]
    public var isDone: Bool
    public var dueDate: Date?
    /// Text, owner or tags changed by the user: regeneration must not overwrite them.
    public var isUserEdited: Bool
    /// Deleted by the user. Kept as a tombstone so regeneration doesn't bring it back.
    public var isDeleted: Bool
    public var tags: [TaskTag]
    /// Hidden from Mine / Waiting until this date.
    public var snoozedUntil: Date?
    /// EKReminder calendarItemIdentifier when synced to Apple Reminders.
    public var reminderID: String?
    /// When it was checked off (sorts the Done list).
    public var completedAt: Date?

    public init(id: UUID = UUID(), task: String, owner: String, sourceIDs: [UUID] = [],
                isDone: Bool = false, dueDate: Date? = nil, isUserEdited: Bool = false, isDeleted: Bool = false,
                tags: [TaskTag] = [], snoozedUntil: Date? = nil, reminderID: String? = nil, completedAt: Date? = nil) {
        self.id = id
        self.task = task
        self.owner = owner
        self.sourceIDs = sourceIDs
        self.isDone = isDone
        self.dueDate = dueDate
        self.isUserEdited = isUserEdited
        self.isDeleted = isDeleted
        self.tags = tags
        self.snoozedUntil = snoozedUntil
        self.reminderID = reminderID
        self.completedAt = completedAt
    }

    /// Tolerates fields added in later versions (stored data stays readable).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        task = try c.decode(String.self, forKey: .task)
        owner = try c.decode(String.self, forKey: .owner)
        sourceIDs = try c.decodeIfPresent([UUID].self, forKey: .sourceIDs) ?? []
        isDone = try c.decodeIfPresent(Bool.self, forKey: .isDone) ?? false
        dueDate = try c.decodeIfPresent(Date.self, forKey: .dueDate)
        isUserEdited = try c.decodeIfPresent(Bool.self, forKey: .isUserEdited) ?? false
        isDeleted = try c.decodeIfPresent(Bool.self, forKey: .isDeleted) ?? false
        tags = try c.decodeIfPresent([TaskTag].self, forKey: .tags) ?? []
        snoozedUntil = try c.decodeIfPresent(Date.self, forKey: .snoozedUntil)
        reminderID = try c.decodeIfPresent(String.self, forKey: .reminderID)
        completedAt = try c.decodeIfPresent(Date.self, forKey: .completedAt)
    }

    /// Anything the user did that regeneration must preserve.
    public var hasUserState: Bool { isDone || dueDate != nil || isUserEdited || isDeleted || snoozedUntil != nil }

    public var isMine: Bool { owner.caseInsensitiveCompare("Me") == .orderedSame }

    public mutating func setDone(_ done: Bool, at date: Date = Date()) {
        isDone = done
        completedAt = done ? date : nil
    }
}
