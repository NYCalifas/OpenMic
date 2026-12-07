import Foundation

/// What OpenMic is working on: conversations are finished one at a time, oldest first
/// (transcribe all of its clips, then label speakers and summarize), so the banner can say
/// "Processing 2 of 4" and each row can say Now, Next or Waiting · 4th.
public struct ProcessingQueue: Equatable, Sendable {
    public enum Stage: String, Sendable {
        case transcribing, summarizing
        public var title: String { rawValue }
    }

    public enum Badge: Equatable, Sendable {
        case now(Stage)
        case next
        /// 1-based place in line ("Waiting · 4th").
        case waiting(Int)

        public var title: String {
            switch self {
            case .now: "Now"
            case .next: "Next"
            case .waiting(let place): "Waiting · \(ProcessingQueue.ordinal(place))"
            }
        }
    }

    public struct Item: Equatable, Sendable {
        public var id: UUID
        public var startedAt: Date
        public init(id: UUID, startedAt: Date) {
            self.id = id
            self.startedAt = startedAt
        }
    }

    /// Conversation ids, oldest first, for this run (finished ones stay so "2 of 4" holds).
    public private(set) var order: [UUID] = []
    public private(set) var finished: Set<UUID> = []
    public private(set) var current: UUID?
    public private(set) var stage: Stage = .transcribing

    public init() {}

    /// Oldest conversation first; ties keep their order.
    public init(items: [Item]) {
        order = items.enumerated()
            .sorted { ($0.element.startedAt, $0.offset) < ($1.element.startedAt, $1.offset) }
            .map(\.element.id)
    }

    public var isEmpty: Bool { order.isEmpty }
    public var total: Int { order.count }
    /// 1-based position of the conversation being worked on ("2" in "2 of 4").
    public var position: Int { min(total, finished.count + (current == nil ? 0 : 1)) }
    /// 0…1 for the progress bar (finished conversations only).
    public var fraction: Double { total == 0 ? 0 : Double(finished.count) / Double(total) }
    public var title: String { "Processing \(max(position, 1)) of \(total)" }

    /// Adds conversations that showed up during the run (keeps oldest-first among the waiting ones).
    public mutating func append(_ items: [Item]) {
        let known = Set(order)
        order += items.filter { !known.contains($0.id) }.sorted { $0.startedAt < $1.startedAt }.map(\.id)
    }

    public mutating func start(_ id: UUID, stage: Stage = .transcribing) {
        if !order.contains(id) { order.append(id) }
        current = id
        self.stage = stage
    }

    public mutating func setStage(_ stage: Stage) { self.stage = stage }

    public mutating func finish(_ id: UUID) {
        finished.insert(id)
        if current == id { current = nil }
    }

    /// The row label for a conversation, or nil when it isn't queued in this run (or is done).
    public func badge(for id: UUID) -> Badge? {
        if id == current { return .now(stage) }
        let waiting = order.filter { $0 != current && !finished.contains($0) }
        guard let index = waiting.firstIndex(of: id) else { return nil }
        if index == 0 { return .next }
        return .waiting(position + index + 1)
    }

    public static func ordinal(_ number: Int) -> String {
        let suffix: String
        switch (number % 10, number % 100) {
        case (_, 11...13): suffix = "th"
        case (1, _): suffix = "st"
        case (2, _): suffix = "nd"
        case (3, _): suffix = "rd"
        default: suffix = "th"
        }
        return "\(number)\(suffix)"
    }
}
