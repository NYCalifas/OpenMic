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
    /// The style to show on a Watch. Watches without Double Tap get the
    /// top-right button instead of "Double Tap only" (nil = not known yet).
    public func effective(supportsDoubleTap: Bool?) -> WatchFlagStyle {
        self == .doubleTapOnly && supportsDoubleTap == false ? .topButton : self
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

/// One transcript line, as flag digests need it.
public struct FlagLine<ID: Hashable & Sendable>: Sendable {
    public var id: ID
    public var start: Date
    public var end: Date
    public var text: String
    public var speaker: String

    public init(id: ID, start: Date, end: Date, text: String, speaker: String) {
        self.id = id
        self.start = start
        self.end = end
        self.text = text
        self.speaker = speaker
    }
}

/// What a flag looks like inside one conversation: its lines, a short quote
/// for Key points, and a suggested to-do.
public struct FlagDigest<ID: Hashable & Sendable>: Sendable, Identifiable {
    public var moment: FlaggedMoment
    public var lineIDs: [ID]
    /// e.g. "Maya: One change: the review moves to Thursday. …"
    public var excerpt: String
    /// e.g. "Follow up: the review moves to Thursday"
    public var suggestedTask: String

    public var id: UUID { moment.id }

    public static var excerptLimit: Int { 160 }
    public static var taskLimit: Int { 80 }

    /// One digest per flag that covers at least one line, oldest first.
    public static func make(moments: [FlaggedMoment], lines: [FlagLine<ID>]) -> [FlagDigest] {
        let ordered = lines.sorted { $0.start < $1.start }
        return moments.sorted { $0.at < $1.at }.compactMap { moment in
            let covered = ordered.filter { moment.covers(start: $0.start, end: $0.end) }
            guard let first = covered.first else { return nil }
            let quote = covered.map { "\($0.speaker): \($0.text)" }.joined(separator: " ")
            return FlagDigest(moment: moment, lineIDs: covered.map(\.id),
                              excerpt: clip(quote, to: excerptLimit),
                              suggestedTask: suggestedTask(covered, tappedAt: moment.at))
        }
    }

    /// A to-do worded as a task: the line that asks for something (a request,
    /// promise or deadline), closest before the tap; otherwise a plain
    /// "Follow up with Maya on this moment" rather than repeating small talk.
    static func suggestedTask(_ lines: [FlagLine<ID>], tappedAt: Date) -> String {
        let actionable = lines.filter { isActionable($0.text) }
        let pick = actionable.last { $0.start <= tappedAt } ?? actionable.first
        let others = lines.filter { !isOwner($0.speaker) }
        if let pick {
            let text = clip(pick.text, to: taskLimit)
            return isOwner(pick.speaker) ? "Follow up: \(text)" : "Follow up with \(pick.speaker): \(text)"
        }
        let person = (others.last { $0.start <= tappedAt } ?? others.first)?.speaker
        return person.map { "Follow up with \($0) on this moment" } ?? "Follow up on this moment"
    }

    static func isOwner(_ speaker: String) -> Bool {
        ["me", "you", "someone"].contains(speaker.lowercased())
    }

    /// Requests, promises and deadlines: "can you…", "I'll send…", "by Friday".
    static func isActionable(_ text: String) -> Bool {
        let lower = " " + text.lowercased().replacingOccurrences(of: "’", with: "'") + " "
        let cues = [" need ", " needs ", " send ", " call ", " email ", " text ", " book ", " buy ", " pay ", " remind ",
                    " remember ", " don't forget", " can you ", " could you ", " will you ", " please ",
                    " i'll send", " i'll call", " i'll email", " i'll get", " i'll share", " i'll check", " we'll send",
                    " let's ", " have to ", " has to ", " must ", " should ", " due ", " deadline", " by tomorrow",
                    " by tonight", " by today", " by end of", " by eod", " by monday", " by tuesday", " by wednesday",
                    " by thursday", " by friday", " by saturday", " by sunday", " by next "]
        return cues.contains { lower.contains($0) }
    }

    /// Shortens at a word boundary and adds "…".
    static func clip(_ text: String, to limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        let cut = trimmed.prefix(limit)
        let base = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return base.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) + "…"
    }
}

/// Ask: "what did I flag today?" limits the search to flagged moments.
public enum FlagHint {
    public static func matches(_ query: String) -> Bool {
        query.lowercased()
            .components(separatedBy: CharacterSet.letters.inverted)
            .contains { ["flag", "flags", "flagged", "flagging"].contains($0) }
    }

    /// Whether a passage starting at `start` belongs to a flag. Passages start
    /// before the lines they contain, so this looks back further than a flag does.
    public static func passage(startingAt start: Date, isNear moments: [FlaggedMoment]) -> Bool {
        moments.contains { start >= $0.at.addingTimeInterval(-120) && start <= $0.at.addingTimeInterval(FlaggedMoment.secondsAfter) }
    }
}

/// Which Watches have the Double Tap gesture: Series 9, Ultra 2, SE 3 and
/// later, which all report a hardware model of "Watch7,x" or higher.
public enum DoubleTapSupport {
    /// `machine` is the hardware model, e.g. "Watch7,1" (from `uname`).
    /// Unknown strings (like the simulator's "arm64") count as supported.
    public static func isSupported(machine: String) -> Bool {
        guard machine.hasPrefix("Watch"),
              let major = Int(machine.dropFirst("Watch".count).prefix { $0.isNumber }) else { return true }
        return major >= 7
    }
}
