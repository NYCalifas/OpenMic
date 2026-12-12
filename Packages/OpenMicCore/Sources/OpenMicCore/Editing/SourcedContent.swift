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
    /// Summary topic this sentence belongs to. Neighbors with the same group read as one
    /// block; a new group starts after a blank line (see `SummaryLayout`).
    public var group: Int
    /// Short bold label for the group ("Decisions"); its points then show as bullets.
    public var label: String?
    /// Meeting minutes / Gist section this note belongs to (nil for summary sentences).
    public var section: SummarySection?
    /// "Worth remembering" kind (person, place, date…), for its symbol.
    public var category: NoteCategory?
    /// A date the note is about ("follow up around Dec 15", "next meeting Thu").
    public var date: Date?

    public init(id: UUID = UUID(), text: String, sourceIDs: [UUID] = [],
                isPinned: Bool = false, isUserEdited: Bool = false,
                group: Int = 0, label: String? = nil,
                section: SummarySection? = nil, category: NoteCategory? = nil, date: Date? = nil) {
        self.id = id
        self.text = text
        self.sourceIDs = sourceIDs
        self.isPinned = isPinned
        self.isUserEdited = isUserEdited
        self.group = group
        self.label = label
        self.section = section
        self.category = category
        self.date = date
    }

    /// Tolerates items stored before groups existed.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        text = try c.decode(String.self, forKey: .text)
        sourceIDs = try c.decodeIfPresent([UUID].self, forKey: .sourceIDs) ?? []
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        isUserEdited = try c.decodeIfPresent(Bool.self, forKey: .isUserEdited) ?? false
        group = try c.decodeIfPresent(Int.self, forKey: .group) ?? 0
        label = try c.decodeIfPresent(String.self, forKey: .label)
        section = try? c.decodeIfPresent(SummarySection.self, forKey: .section)
        category = try? c.decodeIfPresent(NoteCategory.self, forKey: .category)
        date = try c.decodeIfPresent(Date.self, forKey: .date)
    }

    /// Kept as-is when the summary is regenerated.
    public var isLocked: Bool { isPinned || isUserEdited }
}

/// One block of a summary: a short paragraph (one idea per line) or a labeled bullet list.
public struct SummaryBlock: Hashable, Sendable, Identifiable {
    public var label: String?
    public var items: [SourcedText]
    public var id: UUID { items[0].id }
    /// Bullets only when a label introduces 2+ related points.
    public var isList: Bool { label != nil && items.count >= 2 }
}

/// Summary format A: one idea per line, a blank line between topics,
/// and a bold label with bullets when 2+ points belong together.
public enum SummaryLayout {
    public static func blocks(_ items: [SourcedText]) -> [SummaryBlock] {
        var blocks: [SummaryBlock] = []
        for item in items {
            if let last = blocks.last, last.items.last?.group == item.group {
                blocks[blocks.count - 1].items.append(item)
            } else {
                blocks.append(SummaryBlock(label: nil, items: [item]))
            }
        }
        return blocks.map { block in
            var block = block
            let label = block.items.compactMap(\.label).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            block.label = label?.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            return block
        }
    }

    /// Plain-text version for Share and copy.
    public static func plainText(_ items: [SourcedText]) -> String {
        blocks(items).map { block in
            if block.isList, let label = block.label {
                return ([label + ":"] + block.items.map { "• " + $0.text }).joined(separator: "\n")
            }
            return block.items.map(\.text).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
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
    /// OpenMic isn't sure it's a real to-do: it waits in Review To-dos (TaskConfidence).
    public var needsReview: Bool

    public init(id: UUID = UUID(), task: String, owner: String, sourceIDs: [UUID] = [],
                isDone: Bool = false, dueDate: Date? = nil, isUserEdited: Bool = false, isDeleted: Bool = false,
                tags: [TaskTag] = [], snoozedUntil: Date? = nil, reminderID: String? = nil, completedAt: Date? = nil,
                needsReview: Bool = false) {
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
        self.needsReview = needsReview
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
        needsReview = try c.decodeIfPresent(Bool.self, forKey: .needsReview) ?? false
    }

    /// Anything the user did that regeneration must preserve.
    /// A due date alone doesn't count: the model sets those too. Due dates the user picks mark the to-do edited.
    public var hasUserState: Bool { isDone || isUserEdited || isDeleted || snoozedUntil != nil }

    /// "Me", or a raw "You" from the model.
    public var isMine: Bool { TaskOwner.isMe(owner) }
    /// No real owner yet ("Speaker 2", "Unknown"…).
    public var isUnassigned: Bool { TaskOwner.isUnassigned(owner) }

    public mutating func setDone(_ done: Bool, at date: Date = Date()) {
        isDone = done
        completedAt = done ? date : nil
    }
}
