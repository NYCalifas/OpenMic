import Foundation

/// Talk time per day plus an all-time total. Kept separately from conversations so
/// it survives retention cleanup (conversations are deleted after 30 days by default).
/// Each conversation is counted once, by id.
public struct TalkTimeLedger: Codable, Equatable, Sendable {
    /// "yyyy-MM-dd" (local day) → seconds.
    public private(set) var days: [String: TimeInterval] = [:]
    public private(set) var total: TimeInterval = 0
    /// Conversations already counted (recent ones only; older ids are pruned).
    private var counted: [UUID: String] = [:]
    public var isSeeded = false

    public init() {}

    /// Adds a finished conversation. Returns false if it was already counted.
    @discardableResult
    public mutating func record(_ conversationID: UUID, start: Date, duration: TimeInterval,
                                calendar: Calendar = .current) -> Bool {
        guard duration > 0, counted[conversationID] == nil else { return false }
        let key = Self.key(for: start, calendar: calendar)
        days[key, default: 0] += duration
        total += duration
        counted[conversationID] = key
        prune(before: calendar.date(byAdding: .day, value: -400, to: start) ?? start, calendar: calendar)
        return true
    }

    public func seconds(on date: Date, calendar: Calendar = .current) -> TimeInterval {
        days[Self.key(for: date, calendar: calendar)] ?? 0
    }

    /// The last `count` days ending today, oldest first (days without talk are 0).
    public func lastDays(_ count: Int, endingOn date: Date = Date(), calendar: Calendar = .current) -> [(day: Date, seconds: TimeInterval)] {
        let today = calendar.startOfDay(for: date)
        return (0..<max(0, count)).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return (day, days[Self.key(for: day, calendar: calendar)] ?? 0)
        }
    }

    static func key(for date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Keeps day totals (they're tiny) but forgets old conversation ids.
    private mutating func prune(before cutoff: Date, calendar: Calendar) {
        let cutoffKey = Self.key(for: cutoff, calendar: calendar)
        counted = counted.filter { $0.value >= cutoffKey }
    }
}
