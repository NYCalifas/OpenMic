import Foundation

/// Suggested questions for the Ask screen, built on device from the user's own recent
/// conversations (people, open to-dos, places, topics). Falls back to generic examples.
public enum AskSuggestions {
    public enum Kind: String, Sendable, CaseIterable { case person, waiting, mine, place, topic }

    public struct Suggestion: Hashable, Sendable, Identifiable {
        public var question: String
        /// Small "why" line, e.g. "Q1 budget review · Today 11:30 AM".
        public var context: String
        public var kind: Kind
        public var conversationID: UUID?
        public var id: String { question }
    }

    /// What the generator needs from one conversation (kept free of SwiftData).
    public struct Source: Sendable {
        public var id: UUID
        public var title: String
        public var startedAt: Date
        public var place: String?
        /// Named people other than "Me" (not "Speaker 2").
        public var people: [String]
        public var topics: [String]
        public var tasks: [TaskItem]

        public init(id: UUID, title: String, startedAt: Date, place: String?, people: [String],
                    topics: [String], tasks: [TaskItem]) {
            self.id = id
            self.title = title
            self.startedAt = startedAt
            self.place = place
            self.people = people
            self.topics = topics
            self.tasks = tasks
        }
    }

    public static let generic = [
        Suggestion(question: "What were my to-dos from today?", context: "", kind: .mine),
        Suggestion(question: "What did I agree to do this week?", context: "", kind: .mine),
        Suggestion(question: "Who did I talk to yesterday?", context: "", kind: .person),
        Suggestion(question: "What did we decide in my last meeting?", context: "", kind: .topic),
    ]

    /// - Parameters:
    ///   - sources: recent conversations, any order (the last 7 days work well).
    ///   - shuffle: 0 for the best set; 1, 2, … rotate through other candidates.
    ///   - timeLabel: formats a conversation's time ("Today 11:30 AM", "Yesterday").
    public static func make(from sources: [Source], count: Int = 4, shuffle: Int = 0,
                            timeLabel: (Date) -> String) -> [Suggestion] {
        let byKind = candidates(from: sources, timeLabel: timeLabel)
        return pick(byKind, count: count, shuffle: shuffle)
    }

    /// Every candidate question, grouped by kind, most recent first.
    public static func candidates(from sources: [Source], timeLabel: (Date) -> String) -> [Kind: [Suggestion]] {
        let recent = sources.sorted { $0.startedAt > $1.startedAt }
        var byKind: [Kind: [Suggestion]] = [:]
        func add(_ s: Suggestion) {
            guard !(byKind[s.kind] ?? []).contains(where: { $0.question == s.question }) else { return }
            byKind[s.kind, default: []].append(s)
        }

        // Your open to-dos.
        let mine = recent.flatMap { $0.tasks.filter { $0.isMine && !$0.isDone && !$0.isDeleted } }
        if !mine.isEmpty {
            add(Suggestion(question: "What did I promise to do?",
                           context: mine.count == 1 ? "1 open to-do is yours" : "\(mine.count) open to-dos are yours",
                           kind: .mine))
        }
        for source in recent {
            let when = timeLabel(source.startedAt)
            // People + what the conversation was about.
            for person in source.people {
                if let topic = source.topics.first {
                    add(Suggestion(question: "What did \(person) say about \(topic)?",
                                   context: "\(source.title) · \(when)", kind: .person, conversationID: source.id))
                } else {
                    add(Suggestion(question: "What did \(person) say?",
                                   context: "\(source.title) · \(when)", kind: .person, conversationID: source.id))
                }
            }
            // Things other people said they'd do.
            for task in source.tasks where !task.isMine && !task.isDone && !task.isDeleted && !task.owner.isEmpty
                && !task.owner.hasPrefix("Speaker ") {
                add(Suggestion(question: "What did \(task.owner) agree to do?",
                               context: "Open to-do from \(task.owner) · \(source.title)", kind: .waiting,
                               conversationID: source.id))
            }
            if let place = source.place, !place.isEmpty {
                let visits = recent.filter { $0.place == place }.count
                add(Suggestion(question: "What did we talk about at \(place)?",
                               context: visits == 1 ? when : "\(visits) conversations", kind: .place,
                               conversationID: source.id))
            }
            for topic in source.topics.prefix(2) {
                add(Suggestion(question: "What was decided about \(topic)?",
                               context: "\(source.title) · \(when)", kind: .topic, conversationID: source.id))
            }
        }

        return byKind
    }

    static func pick(_ byKind: [Kind: [Suggestion]], count: Int, shuffle: Int) -> [Suggestion] {
        // Round-robin across kinds so the set is varied; `shuffle` rotates within each kind.
        let order: [Kind] = [.person, .waiting, .mine, .place, .topic]
        var picked: [Suggestion] = []
        var round = 0
        while picked.count < count {
            var addedThisRound = false
            for kind in order {
                guard picked.count < count, let list = byKind[kind], !list.isEmpty else { continue }
                let index = shuffle + round
                guard round < list.count else { continue }
                picked.append(list[index % list.count])
                addedThisRound = true
            }
            if !addedThisRound { break }
            round += 1
        }
        // De-duplicate (rotation can wrap onto the same item), then top up with generic ones.
        var seen = Set<String>()
        picked = picked.filter { seen.insert($0.question).inserted }
        for fallback in generic where picked.count < count && !seen.contains(fallback.question) {
            picked.append(fallback)
            seen.insert(fallback.question)
        }
        return picked
    }

    // MARK: Layout B · grouped rows

    public struct Group: Hashable, Sendable, Identifiable {
        public var title: String
        public var kind: Kind
        public var suggestions: [Suggestion]
        public var id: String { title }
    }

    /// Rows for People, To-dos, Places and Topics (up to `perRow` each, empty rows dropped).
    public static func grouped(from sources: [Source], perRow: Int = 4, timeLabel: (Date) -> String) -> [Group] {
        let byKind = candidates(from: sources, timeLabel: timeLabel)
        let rows: [(String, [Kind])] = [("People", [.person]), ("To-dos", [.mine, .waiting]), ("Places", [.place]), ("Topics", [.topic])]
        let groups = rows.compactMap { title, kinds -> Group? in
            let items = Array(kinds.flatMap { byKind[$0] ?? [] }.prefix(perRow))
            return items.isEmpty ? nil : Group(title: title, kind: kinds[0], suggestions: items)
        }
        return groups.isEmpty ? [Group(title: "Try", kind: .topic, suggestions: generic)] : groups
    }

    // MARK: Layout C · by recent conversation

    public struct Card: Hashable, Sendable, Identifiable {
        public var conversationID: UUID
        public var title: String
        /// "Today 11:30 AM · Office · Maya, Daniel"
        public var detail: String
        public var questions: [String]
        public var id: UUID { conversationID }
    }

    /// The latest conversations, each with up to two questions about it.
    public static func cards(from sources: [Source], limit: Int = 3, timeLabel: (Date) -> String) -> [Card] {
        sources.sorted { $0.startedAt > $1.startedAt }.prefix(limit).map { source in
            var questions: [String] = []
            if let person = source.people.first {
                questions.append(source.topics.first.map { "What did \(person) say about \($0)?" } ?? "What did \(person) say?")
            } else if let topic = source.topics.first {
                questions.append("What was decided about \(topic)?")
            }
            let open = source.tasks.filter { !$0.isDone && !$0.isDeleted }
            if let other = open.first(where: { !$0.isMine && !$0.owner.hasPrefix("Speaker ") && !$0.owner.isEmpty }) {
                questions.append("What did \(other.owner) agree to do?")
            } else if open.contains(where: \.isMine) {
                questions.append("What did I promise to do in \(source.title)?")
            }
            if questions.count < 2 { questions.append("What did we decide in \(source.title)?") }
            let detail = ([timeLabel(source.startedAt), source.place] + [source.people.isEmpty ? nil : source.people.joined(separator: ", ")])
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            return Card(conversationID: source.id, title: source.title, detail: detail, questions: Array(questions.prefix(2)))
        }
    }
}

/// Settings › Ask › Suggestions: how the Ask screen shows suggested questions.
public enum AskSuggestionStyle: String, CaseIterable, Identifiable, Sendable {
    case list, grouped, recent

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .list: "Smarter list"
        case .grouped: "Grouped rows"
        case .recent: "By recent conversation"
        }
    }
    public var detail: String {
        switch self {
        case .list: "Four questions from your people, to-dos, places and topics, with Shuffle."
        case .grouped: "Rows for People, To-dos, Places and Topics. Swipe a row for more."
        case .recent: "Your latest conversations, each with a question or two."
        }
    }
    /// Preview image in the app's asset catalog.
    public var previewImage: String {
        switch self {
        case .list: "AskStyleA"
        case .grouped: "AskStyleB"
        case .recent: "AskStyleC"
        }
    }
}
