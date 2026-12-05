import Foundation

/// A to-do plus where it came from, for the To-dos tab.
public struct TaskEntry: Sendable, Identifiable, Equatable {
    public var item: TaskItem
    public var conversationID: UUID
    public var conversationTitle: String
    public var conversationDate: Date
    public var placeName: String?

    public var id: UUID { item.id }

    public init(item: TaskItem, conversationID: UUID, conversationTitle: String, conversationDate: Date, placeName: String? = nil) {
        self.item = item
        self.conversationID = conversationID
        self.conversationTitle = conversationTitle
        self.conversationDate = conversationDate
        self.placeName = placeName
    }
}

/// Smart lists and grouping for all to-dos across conversations.
public enum TaskBoard {
    public enum List: String, CaseIterable, Identifiable, Sendable {
        case mine, waiting, upcoming, done
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .mine: "Mine"
            case .waiting: "Waiting on Others"
            case .upcoming: "Upcoming"
            case .done: "Done"
            }
        }
        public var symbol: String {
            switch self {
            case .mine: "person.fill"
            case .waiting: "person.2.fill"
            case .upcoming: "calendar"
            case .done: "checkmark.circle.fill"
            }
        }
    }

    public enum Grouping: String, CaseIterable, Identifiable, Sendable {
        case date, person, conversation, place
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .date: "Date"
            case .person: "Person"
            case .conversation: "Conversation"
            case .place: "Place"
            }
        }
    }

    public struct Group: Identifiable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var entries: [TaskEntry]
    }

    /// Entries in a smart list, optionally limited to one tag.
    public static func filter(_ entries: [TaskEntry], list: List, tag: TaskTag? = nil, now: Date = Date()) -> [TaskEntry] {
        entries.filter { entry in
            let item = entry.item
            guard !item.isDeleted else { return false }
            if let tag, !item.tags.contains(tag) { return false }
            let snoozed = (item.snoozedUntil ?? .distantPast) > now
            switch list {
            case .mine: return item.isMine && !item.isDone && !snoozed
            case .waiting: return !item.isMine && !item.isDone && !snoozed
            case .upcoming: return !item.isDone && (item.dueDate != nil || snoozed)
            case .done: return item.isDone
            }
        }
    }

    /// The date a to-do is "on" for Upcoming: due date, else the snooze end.
    public static func scheduledDate(_ item: TaskItem) -> Date? { item.dueDate ?? item.snoozedUntil }

    public static func count(_ entries: [TaskEntry], list: List, now: Date = Date()) -> Int {
        filter(entries, list: list, now: now).count
    }

    /// Groups (in display order) for a list.
    public static func groups(_ entries: [TaskEntry], by grouping: Grouping, list: List,
                              now: Date = Date(), calendar: Calendar = .current) -> [Group] {
        let sorted = sort(entries, list: list)
        switch grouping {
        case .person:
            return bucket(sorted) { ($0.item.owner, $0.item.owner) }
                .sorted { lhs, rhs in
                    if lhs.id.caseInsensitiveCompare("Me") == .orderedSame { return true }
                    if rhs.id.caseInsensitiveCompare("Me") == .orderedSame { return false }
                    return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
                }
        case .conversation:
            return bucket(sorted.sorted { $0.conversationDate > $1.conversationDate }) {
                ($0.conversationID.uuidString, $0.conversationTitle)
            }
        case .place:
            return bucket(sorted) { ($0.placeName ?? "", $0.placeName ?? "No place") }
                .sorted { ($0.id.isEmpty ? 1 : 0, $0.title) < ($1.id.isEmpty ? 1 : 0, $1.title) }
        case .date:
            return bucket(sorted) { entry in
                let bucket = DateBucket(for: list == .done ? entry.item.completedAt : scheduledDate(entry.item),
                                        fallback: entry.conversationDate, list: list, now: now, calendar: calendar)
                return (bucket.rawValue, bucket.title)
            }
        }
    }

    static func sort(_ entries: [TaskEntry], list: List) -> [TaskEntry] {
        switch list {
        case .done:
            return entries.sorted { ($0.item.completedAt ?? .distantPast) > ($1.item.completedAt ?? .distantPast) }
        case .upcoming:
            return entries.sorted { (scheduledDate($0.item) ?? .distantFuture) < (scheduledDate($1.item) ?? .distantFuture) }
        case .mine, .waiting:
            // Due soonest first, then newest conversation first.
            return entries.sorted { lhs, rhs in
                switch (lhs.item.dueDate, rhs.item.dueDate) {
                case let (left?, right?): return left < right
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return lhs.conversationDate > rhs.conversationDate
                }
            }
        }
    }

    /// Keeps first-seen order of keys.
    static func bucket(_ entries: [TaskEntry], key: (TaskEntry) -> (id: String, title: String)) -> [Group] {
        var groups: [Group] = []
        var index: [String: Int] = [:]
        for entry in entries {
            let (id, title) = key(entry)
            if let position = index[id] {
                groups[position].entries.append(entry)
            } else {
                index[id] = groups.count
                groups.append(Group(id: id, title: title, entries: [entry]))
            }
        }
        return groups
    }

    enum DateBucket: String {
        case overdue, today, tomorrow, thisWeek, later, earlier, noDate
        var title: String {
            switch self {
            case .overdue: "Overdue"
            case .today: "Today"
            case .tomorrow: "Tomorrow"
            case .thisWeek: "Next 7 Days"
            case .later: "Later"
            case .earlier: "Earlier"
            case .noDate: "No Date"
            }
        }

        init(for date: Date?, fallback: Date, list: List, now: Date, calendar: Calendar) {
            guard let date = date ?? (list == .done ? fallback : nil) else { self = .noDate; return }
            let today = calendar.startOfDay(for: now)
            let day = calendar.startOfDay(for: date)
            let days = calendar.dateComponents([.day], from: today, to: day).day ?? 0
            switch days {
            case ..<0: self = list == .done ? .earlier : .overdue
            case 0: self = .today
            case 1: self = list == .done ? .today : .tomorrow
            case 2...7: self = .thisWeek
            default: self = .later
            }
        }
    }
}

/// Parses the model's due date ("2026-12-15", "" or "none").
public enum DueDateParser {
    public static func parse(_ text: String, calendar: Calendar = .current) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (2000...2100).contains(parts[0]), (1...12).contains(parts[1]), (1...31).contains(parts[2]) else {
            return nil
        }
        // 5 PM local: a sensible "due" time for Reminders.
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 17))
    }
}
