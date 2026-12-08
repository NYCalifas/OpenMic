import Foundation

/// Why listening stopped while the user wanted it on.
public enum GapCause: String, Codable, Sendable, CaseIterable {
    case call, otherApp, headphones, airPodsDisconnected, micMuted, audioReset, appClosed, other

    /// Shown in brackets: "Paused 2:14–2:31 PM (Phone call)".
    public var label: String {
        switch self {
        case .call: "Phone call"                       // Phone, FaceTime and VoIP (CallKit)
        case .otherApp: "Another app"
        case .headphones: "Audio device changed"
        case .airPodsDisconnected: "AirPods disconnected"
        case .micMuted: "Mic muted"
        case .audioReset: "Audio reset"
        case .appClosed: "App closed"
        case .other: "Paused"
        }
    }
}

/// A stretch of time when listening was paused against the user's wishes.
public struct ListeningGapRecord: Sendable, Equatable {
    public let start: Date
    public let end: Date
    public let cause: GapCause
    public init(start: Date, end: Date, cause: GapCause) {
        self.start = start; self.end = end; self.cause = cause
    }
    public var duration: TimeInterval { end.timeIntervalSince(start) }

    /// "Paused 2:14–2:31 PM (call)"
    public func label(calendar: Calendar = .current, locale: Locale = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return "Paused \(formatter.string(from: start))–\(formatter.string(from: end)) (\(cause.label))"
    }
}

/// Turns listening on/off transitions into gap records. Pure, so it is unit tested.
public struct GapTracker: Sendable {
    /// Shorter gaps (a quick headphone switch) aren't worth a marker.
    public var minimumDuration: TimeInterval
    private var openStart: Date?
    private var openCause: GapCause = .other

    public init(minimumDuration: TimeInterval = 5) { self.minimumDuration = minimumDuration }

    public var isOpen: Bool { openStart != nil }

    /// Listening stopped without the user asking. Keeps the first cause of a gap.
    public mutating func stopped(at date: Date, cause: GapCause) {
        guard openStart == nil else { return }
        openStart = date
        openCause = cause
    }

    /// Listening is back. Returns the gap to record, if long enough.
    public mutating func resumed(at date: Date) -> ListeningGapRecord? {
        guard let start = openStart else { return nil }
        openStart = nil
        let gap = ListeningGapRecord(start: start, end: date, cause: openCause)
        return gap.duration >= minimumDuration ? gap : nil
    }

    /// The user turned listening off: an open gap is no longer "unwanted".
    public mutating func cancel() { openStart = nil }
}
