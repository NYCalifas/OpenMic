import Foundation

/// Structured facts the answering model can look up with tools (counts, to-dos,
/// people, time), so "how many" and "all my" questions use complete data instead
/// of six excerpts.
public struct ConversationFact: Sendable, Equatable {
    public struct Todo: Sendable, Equatable {
        public var task: String
        public var owner: String
        public var isDone: Bool
        public var dueDate: Date?
        public init(task: String, owner: String, isDone: Bool, dueDate: Date? = nil) {
            self.task = task; self.owner = owner; self.isDone = isDone; self.dueDate = dueDate
        }
    }

    public var title: String
    public var start: Date
    public var duration: TimeInterval
    public var place: String?
    public var people: [String]
    public var todos: [Todo]

    public init(title: String, start: Date, duration: TimeInterval, place: String? = nil, people: [String] = [], todos: [Todo] = []) {
        self.title = title; self.start = start; self.duration = duration
        self.place = place; self.people = people; self.todos = todos
    }
}

public enum RecallFacts {
    public enum TodoStatus: String, Sendable, CaseIterable { case open, done, all }

    static func matches(_ value: String?, _ filter: String?) -> Bool {
        guard let filter = filter?.trimmingCharacters(in: .whitespacesAndNewlines), !filter.isEmpty,
              filter.lowercased() != "anyone", filter.lowercased() != "any" else { return true }
        return value?.localizedCaseInsensitiveContains(filter) ?? false
    }

    static func inRange(_ date: Date, _ range: Range<Date>?) -> Bool { range?.contains(date) ?? true }

    /// To-dos as readable lines, e.g. "- [open] Me: Send the deck (due Dec 15) — Coffee with Maya, Dec 5".
    public static func todos(_ facts: [ConversationFact], owner: String?, status: TodoStatus,
                             range: Range<Date>?, limit: Int = 40) -> String {
        var lines: [String] = []
        for fact in facts.sorted(by: { $0.start > $1.start }) where inRange(fact.start, range) {
            for todo in fact.todos where matches(todo.owner, owner) {
                if status == .open && todo.isDone { continue }
                if status == .done && !todo.isDone { continue }
                let due = todo.dueDate.map { " (due \($0.formatted(.dateTime.month(.abbreviated).day())))" } ?? ""
                lines.append("- [\(todo.isDone ? "done" : "open")] \(todo.owner): \(todo.task)\(due) — \(fact.title), "
                             + fact.start.formatted(.dateTime.month(.abbreviated).day()))
            }
        }
        guard !lines.isEmpty else { return "No matching to-dos." }
        let shown = lines.prefix(limit).joined(separator: "\n")
        return lines.count > limit ? shown + "\n…and \(lines.count - limit) more (\(lines.count) total)." : "\(lines.count) to-dos:\n" + shown
    }

    /// Count, total time and the most recent titles of matching conversations.
    public static func conversations(_ facts: [ConversationFact], person: String?, place: String?,
                                     range: Range<Date>?, limit: Int = 15) -> String {
        let hits = facts.filter { fact in
            inRange(fact.start, range) && matches(fact.place, place)
                && (person.map { p in matches(nil, p) || fact.people.contains { matches($0, p) } } ?? true)
        }.sorted { $0.start > $1.start }
        guard !hits.isEmpty else { return "No matching conversations." }
        let minutes = Int(hits.reduce(0) { $0 + $1.duration } / 60)
        let list = hits.prefix(limit).map { fact in
            "- \(fact.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())): \(fact.title)"
                + (fact.place.map { " at \($0)" } ?? "") + (fact.people.isEmpty ? "" : " with \(fact.people.joined(separator: ", "))")
        }.joined(separator: "\n")
        return "\(hits.count) conversation\(hits.count == 1 ? "" : "s"), \(minutes) min in total. Most recent:\n\(list)"
    }

    /// Who the user talks with most (named speakers), with conversation counts.
    public static func people(_ facts: [ConversationFact], range: Range<Date>?) -> String {
        var counts: [String: Int] = [:]
        for fact in facts where inRange(fact.start, range) {
            for person in Set(fact.people) { counts[person, default: 0] += 1 }
        }
        guard !counts.isEmpty else { return "No named people yet." }
        return counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
            .prefix(20)
            .map { "- \($0.key): \($0.value) conversation\($0.value == 1 ? "" : "s")" }
            .joined(separator: "\n")
    }
}

/// Recognizes questions that need complete data ("how many…", "my to-dos", "who do I
/// talk to most") and answers the lookup directly, so the model can't skip the tool.
public enum StructuredLookup {
    public static func run(for question: String, facts: [ConversationFact],
                           calendar: Calendar = .current, now: Date = Date()) -> String? {
        let q = question.lowercased()
        let range = DateHint.range(in: question, calendar: calendar, now: now)
        let names = Set(facts.flatMap(\.people))
        let person = PersonHint.match(in: question, names: names)

        if q.contains("to-do") || q.contains("todo") || q.contains("to do") || q.contains("tasks") || q.contains("action item") {
            let status: RecallFacts.TodoStatus = q.contains("done") || q.contains("completed") || q.contains("finished")
                ? .done : (q.contains("all ") ? .all : .open)
            let owner = person ?? ((q.contains(" my ") || q.hasPrefix("my ") || q.contains(" i ")) ? "Me" : nil)
            return RecallFacts.todos(facts, owner: owner, status: status, range: range)
        }
        let counting = q.contains("how many") || q.contains("how often") || q.contains("how much time")
            || q.contains("how long did i") || q.contains("list my conversations") || q.contains("all my conversations")
        if counting && (q.contains("conversation") || q.contains("talk") || q.contains("time") || q.contains("meet") || person != nil) {
            return RecallFacts.conversations(facts, person: person, place: nil, range: range)
        }
        if q.contains("who do i talk") || q.contains("who did i talk") || q.contains("who have i talked") || q.contains("who did i meet") {
            return RecallFacts.people(facts, range: range)
        }
        return nil
    }
}
