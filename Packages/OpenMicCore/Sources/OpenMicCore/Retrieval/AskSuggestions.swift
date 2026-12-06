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
}
