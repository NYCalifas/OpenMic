import Foundation

/// "Flag this moment": the user tapped the Watch because something important
/// was just said. A flag covers the speech shortly before the tap (people flag
/// after they hear it) and a little after it.
public struct FlaggedMoment: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    /// When the user tapped.
    public var at: Date
    public var source: String

    public static let secondsBefore: TimeInterval = 45
    public static let secondsAfter: TimeInterval = 15

    public init(id: UUID = UUID(), at: Date, source: String = "watch") {
        self.id = id
        self.at = at
        self.source = source
    }

    public var window: ClosedRange<Date> {
        at.addingTimeInterval(-Self.secondsBefore)...at.addingTimeInterval(Self.secondsAfter)
    }

    /// Whether a transcript line (start...end) overlaps this flag's window.
    public func covers(start: Date, end: Date) -> Bool {
        start <= window.upperBound && max(start, end) >= window.lowerBound
    }
}

/// All flags, kept on the iPhone (small: one date per tap).
public struct FlagLedger: Codable, Equatable, Sendable {
    public private(set) var moments: [FlaggedMoment] = []

    public init(moments: [FlaggedMoment] = []) { self.moments = moments.sorted { $0.at < $1.at } }

    /// Adds a flag. A second tap within 10 s of the last one is the same moment.
    @discardableResult
    public mutating func add(_ moment: FlaggedMoment) -> Bool {
        if moments.contains(where: { abs($0.at.timeIntervalSince(moment.at)) < 10 }) { return false }
        moments.append(moment)
        moments.sort { $0.at < $1.at }
        return true
    }

    public mutating func remove(_ id: UUID) { moments.removeAll { $0.id == id } }

    /// Flags that touch a conversation's time span.
    public func moments(from start: Date, to end: Date) -> [FlaggedMoment] {
        moments.filter { $0.covers(start: start, end: end) }
    }

    /// IDs of transcript lines inside any flag window.
    public func flaggedLineIDs<ID: Hashable>(_ lines: [(id: ID, start: Date, end: Date)]) -> Set<ID> {
        guard !moments.isEmpty else { return [] }
        var result = Set<ID>()
        for line in lines where moments.contains(where: { $0.covers(start: line.start, end: line.end) }) {
            result.insert(line.id)
        }
        return result
    }

    /// Drops flags older than the cutoff (same retention as transcripts).
    public mutating func purge(before cutoff: Date) { moments.removeAll { $0.at < cutoff } }
}

/// Settings › Apple Watch › Flag this moment: where the flag lives on the Watch.
/// Double Tap (pinch twice) flags in every style.
public enum WatchFlagStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case doubleTapOnly, topButton, bigButton

    public static let `default` = WatchFlagStyle.doubleTapOnly

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .doubleTapOnly: "Double Tap only"
        case .topButton: "Flag button, top right"
        case .bigButton: "Flag is the big button"
        }
    }
    public var detail: String {
        switch self {
        case .doubleTapOnly: "No extra button. Pinch twice to flag; the hint under the mic also flags when tapped."
        case .topButton: "A yellow button next to the clock. Pause stays the big button."
        case .bigButton: "Flag takes the center spot. Pause moves to the small top-right button."
        }
    }
    /// Preview image in the iPhone app's asset catalog.
    public var previewImage: String {
        switch self {
        case .doubleTapOnly: "WatchFlagC"
        case .topButton: "WatchFlagA"
        case .bigButton: "WatchFlagB"
        }
    }
}
