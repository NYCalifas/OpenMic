import Foundation

// The iPhone ↔ Apple Watch protocol. Both apps share these types; they travel
// over WatchConnectivity as JSON `Data` under one key, because WCSession only
// accepts property-list values.

/// What the Watch shows. The iPhone sends the latest one as application context
/// (newest wins, delivered in the background) and in replies to commands.
public struct WatchSnapshot: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case listening, paused, idle, recovering, interrupted
    }

    public var status: Status
    /// Start of the current listening stretch (drives the timer).
    public var since: Date?
    /// The mic in use right now: "iPhone" or "AirPods".
    public var mic: String
    /// The mic the user picked (can differ from `mic` when AirPods disconnect).
    public var micChoice: String
    public var airPodsAvailable: Bool
    /// Short reason when paused, e.g. "On a call".
    public var detail: String?
    /// Open "Mine" to-dos, newest first, capped (`WatchSnapshot.todoLimit`).
    public var todos: [WatchTodo]
    public var openTodoCount: Int
    public var conversationsToday: Int
    public var talkSecondsToday: TimeInterval
    /// Where the flag lives on the Watch (Settings › Apple Watch on iPhone).
    /// Optional so snapshots saved by an older build still decode.
    public var flagStyleRaw: String?
    public var updatedAt: Date

    public static let todoLimit = 20

    public init(status: Status, since: Date? = nil, mic: String = "iPhone", micChoice: String = "iPhone",
                airPodsAvailable: Bool = false, detail: String? = nil, todos: [WatchTodo] = [],
                openTodoCount: Int? = nil, conversationsToday: Int = 0, talkSecondsToday: TimeInterval = 0,
                flagStyle: WatchFlagStyle = .default, updatedAt: Date = Date()) {
        self.status = status
        self.since = since
        self.mic = mic
        self.micChoice = micChoice
        self.airPodsAvailable = airPodsAvailable
        self.detail = detail
        self.todos = Array(todos.prefix(Self.todoLimit))
        self.openTodoCount = openTodoCount ?? todos.count
        self.conversationsToday = conversationsToday
        self.talkSecondsToday = talkSecondsToday
        self.flagStyleRaw = flagStyle.rawValue
        self.updatedAt = updatedAt
    }

    public var flagStyle: WatchFlagStyle { flagStyleRaw.flatMap(WatchFlagStyle.init(rawValue:)) ?? .default }

    public var isListening: Bool { status == .listening }
    /// Listening was wanted (listening, recovering or interrupted), so Pause is the action.
    public var wantsListening: Bool { status == .listening || status == .recovering || status == .interrupted }

    /// Shown before the iPhone has ever answered.
    public static let placeholder = WatchSnapshot(status: .idle, updatedAt: .distantPast)

    public var statusTitle: String {
        switch status {
        case .listening: "Listening"
        case .paused: "Paused"
        case .idle: "Not listening"
        case .recovering: "Starting…"
        case .interrupted: "Interrupted"
        }
    }
}

/// One to-do as the Watch shows it.
public struct WatchTodo: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var task: String
    /// e.g. "Due Wed · Budget review"
    public var detail: String

    public init(id: UUID, task: String, detail: String) {
        self.id = id
        self.task = task
        self.detail = detail
    }

    /// Builds the Watch list from the same rules as To-dos › Mine on iPhone.
    public static func mine(from entries: [TaskEntry], now: Date = Date(), calendar: Calendar = .current) -> [WatchTodo] {
        TaskBoard.filter(entries, list: .mine, now: now)
            .sorted { lhs, rhs in
                // Due soonest first, then newest conversation.
                switch (lhs.item.dueDate, rhs.item.dueDate) {
                case let (left?, right?): left < right
                case (.some, nil): true
                case (nil, .some): false
                case (nil, nil): lhs.conversationDate > rhs.conversationDate
                }
            }
            .map { entry in
                var parts: [String] = []
                if let due = entry.item.dueDate { parts.append("Due " + dueText(due, now: now, calendar: calendar)) }
                parts.append(entry.conversationTitle)
                return WatchTodo(id: entry.id, task: entry.item.task, detail: parts.joined(separator: " · "))
            }
    }

    static func dueText(_ date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "today" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "tomorrow"
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        formatter.dateFormat = (0..<7).contains(days) ? "EEE" : "MMM d"
        return formatter.string(from: date)
    }
}

/// Something the Watch asks the iPhone to do.
public enum WatchCommand: Codable, Equatable, Sendable {
    /// Send the latest snapshot (the Watch app just opened).
    case refresh
    case setListening(Bool)
    case setMic(String)
    case completeTodo(id: UUID, done: Bool)
    /// A spoken question, already turned into text on the Watch.
    case ask(String)
    /// "Flag this moment": something important was said around `at`.
    case flag(at: Date)
    /// The Watch says what it can do (sent when the app starts).
    case hello(supportsDoubleTap: Bool)

    /// Commands that still make sense later, so they can wait in the
    /// WatchConnectivity queue when the iPhone is out of reach.
    public var canQueue: Bool {
        switch self {
        case .completeTodo, .flag, .hello: true
        case .refresh, .setListening, .setMic, .ask: false
        }
    }
}

/// The iPhone's answer to a command.
public struct WatchReply: Codable, Equatable, Sendable {
    public var snapshot: WatchSnapshot?
    public var answer: WatchAnswer?
    public var error: String?

    public init(snapshot: WatchSnapshot? = nil, answer: WatchAnswer? = nil, error: String? = nil) {
        self.snapshot = snapshot
        self.answer = answer
        self.error = error
    }
}

/// A short Ask answer for the wrist, with where it came from.
public struct WatchAnswer: Codable, Equatable, Sendable {
    public var question: String
    public var text: String
    public var sourceTitle: String?
    /// e.g. "11:30 AM · Office"
    public var sourceDetail: String?

    public init(question: String, text: String, sourceTitle: String? = nil, sourceDetail: String? = nil) {
        self.question = question
        self.text = text
        self.sourceTitle = sourceTitle
        self.sourceDetail = sourceDetail
    }
}

/// Packs values into WatchConnectivity dictionaries and back.
public enum WatchWire {
    public static let key = "openmic.v1"

    public static func pack<T: Encodable>(_ value: T) throws -> [String: Any] {
        [key: try encoder.encode(value)]
    }

    public static func unpack<T: Decodable>(_ type: T.Type, from dictionary: [String: Any]) throws -> T {
        guard let data = dictionary[key] as? Data else { throw WireError.missingPayload }
        return try decoder.decode(type, from: data)
    }

    public enum WireError: Error, Equatable { case missingPayload }

    /// A clip's metadata as JSON (the iPhone keeps it beside the audio until imported).
    public static func encodeClip(_ clip: WatchClip) throws -> Data { try encoder.encode(clip) }
    public static func decodeClip(_ data: Data) throws -> WatchClip { try decoder.decode(WatchClip.self, from: data) }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()
}
