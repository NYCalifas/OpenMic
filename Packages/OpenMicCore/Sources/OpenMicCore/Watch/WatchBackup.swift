import Foundation

// Option B: the Watch as a backup mic. When the iPhone stops listening (a call,
// out of range, iOS closed the app) the user taps "Record on Watch". The Watch
// records 60 s AAC clips, sends them with `transferFile`, and the iPhone
// transcribes them into the same timeline. One source per moment: a Watch clip
// is used only for time the iPhone wasn't listening, so nothing is said twice.

/// One clip recorded on the Watch. Travels as `transferFile` metadata.
public struct WatchClip: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var startedAt: Date
    public var endedAt: Date
    /// Loudest moment in the clip, dBFS (-160…0). Silent clips are never sent.
    public var peakPower: Float

    public init(id: UUID = UUID(), startedAt: Date, endedAt: Date, peakPower: Float) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.peakPower = peakPower
    }

    public var duration: TimeInterval { max(0, endedAt.timeIntervalSince(startedAt)) }

    /// File name on both devices. The "watch-" prefix marks the source on iPhone.
    public var fileName: String { Self.fileName(for: id) }

    public static func fileName(for id: UUID) -> String { "\(filePrefix)\(id.uuidString).m4a" }

    public static let filePrefix = "watch-"

    /// True for audio recorded on the Watch (by file name).
    public static func isWatchFile(_ fileName: String) -> Bool { fileName.hasPrefix(filePrefix) }

    /// `transferFile` metadata (property-list safe).
    public func metadata() throws -> [String: Any] { try WatchWire.pack(self) }

    public static func from(metadata: [String: Any]?) throws -> WatchClip {
        try WatchWire.unpack(WatchClip.self, from: metadata ?? [:])
    }
}

/// Recording rules on the Watch.
public enum WatchRecording {
    /// Same rhythm as iPhone clips: a crash or a dead battery loses at most a minute.
    public static let clipLength: TimeInterval = 60
    /// Below this peak (dBFS) a clip is treated as silence and dropped on the Watch.
    public static let silenceThreshold: Float = -45
    /// Unsent audio cap on the Watch (≈ 22 MB). Recording stops at the cap.
    public static let storageLimit: TimeInterval = 2 * 3600
    /// Warn when unsent audio passes this share of the cap.
    public static let storageWarning: Double = 0.8
    /// The iPhone counts as "out of range" after it's been unreachable this long.
    public static let outOfRangeDelay: TimeInterval = 60

    public static func isWorthSending(_ clip: WatchClip) -> Bool {
        clip.duration >= 1 && clip.peakPower >= silenceThreshold
    }

    public enum Storage: Equatable, Sendable { case ok, nearlyFull, full }

    public static func storage(unsent: TimeInterval) -> Storage {
        if unsent >= storageLimit { return .full }
        if unsent >= storageLimit * storageWarning { return .nearlyFull }
        return .ok
    }
}

/// When the iPhone was listening, so Watch clips only fill time the iPhone missed.
/// Kept for a week in settings; spans are closed at the last heartbeat if iOS
/// closed the app mid-listening.
public struct ListeningLog: Codable, Equatable, Sendable {
    public struct Span: Codable, Equatable, Sendable {
        public var start: Date
        public var end: Date?
    }

    public private(set) var spans: [Span] = []
    /// How long spans are kept.
    public static let keep: TimeInterval = 7 * 24 * 3600
    /// A Watch clip is dropped when the iPhone was listening for at least this share of it.
    public static let overlapLimit = 0.5

    public init() {}

    public var isOpen: Bool { spans.last.map { $0.end == nil } ?? false }

    public mutating func started(at date: Date) {
        guard !isOpen else { return }
        spans.append(Span(start: date, end: nil))
    }

    public mutating func stopped(at date: Date) {
        guard isOpen else { return }
        spans[spans.count - 1].end = max(date, spans[spans.count - 1].start)
    }

    /// iOS closed the app while listening: the span ends at the last sign of life.
    public mutating func closeOpenSpan(at date: Date) { stopped(at: date) }

    public mutating func prune(now: Date) {
        spans.removeAll { ($0.end ?? now) < now.addingTimeInterval(-Self.keep) }
    }

    /// Seconds of [from, to] during which the iPhone was listening.
    public func listeningSeconds(from: Date, to: Date, now: Date) -> TimeInterval {
        spans.reduce(0) { total, span in
            let start = max(span.start, from)
            let end = min(span.end ?? now, to)
            return total + max(0, end.timeIntervalSince(start))
        }
    }

    /// True when the clip covers time the iPhone missed: it wasn't listening, or it was
    /// listening but heard no speech then (left in another room, out of earshot).
    /// - Parameter iPhoneSpeech: when the iPhone captured speech near the clip.
    public func shouldKeep(_ clip: WatchClip, now: Date, iPhoneSpeech: [DateInterval] = []) -> Bool {
        guard clip.duration > 0 else { return false }
        let wasListening = listeningSeconds(from: clip.startedAt, to: clip.endedAt, now: now) / clip.duration >= Self.overlapLimit
        guard wasListening else { return true }
        let window = DateInterval(start: clip.startedAt, end: clip.endedAt)
        return !iPhoneSpeech.contains { $0.intersects(window) }
    }
}

/// Where a Watch clip goes when it reaches the iPhone, which can be minutes or
/// hours after it was recorded.
public enum LateClipPlacement {
    public struct Candidate: Equatable, Sendable {
        public var id: UUID
        public var start: Date
        public var end: Date
        /// Still taking audio (not yet summarized). Finished conversations aren't reopened.
        public var isOpen: Bool

        public init(id: UUID, start: Date, end: Date, isOpen: Bool) {
            self.id = id
            self.start = start
            self.end = end
            self.isOpen = isOpen
        }
    }

    /// The open conversation within `gap` of the clip (closest first), or nil for a new one.
    public static func pick(start: Date, end: Date, candidates: [Candidate], gap: TimeInterval) -> UUID? {
        func distance(_ candidate: Candidate) -> TimeInterval {
            if end < candidate.start { return candidate.start.timeIntervalSince(end) }
            if start > candidate.end { return start.timeIntervalSince(candidate.end) }
            return 0
        }
        return candidates
            .filter { $0.isOpen && distance($0) <= gap }
            .min { distance($0) < distance($1) }?
            .id
    }
}

/// When the Watch should offer "Record on Watch" (mockup W8).
public enum BackupPrompt: Equatable, Sendable {
    /// The iPhone said it stopped listening without being asked (call, mic taken, closed).
    case iPhoneStopped(since: Date?, detail: String?)
    /// The iPhone was listening, then went out of reach.
    case outOfRange(since: Date)

    public var title: String { "iPhone stopped listening" }

    public var detail: String {
        switch self {
        case .iPhoneStopped(let since, let detail):
            let reason = detail ?? "Paused"
            guard let since else { return reason }
            return "\(reason) since \(since.formatted(date: .omitted, time: .shortened))"
        case .outOfRange(let since):
            return "Out of range since \(since.formatted(date: .omitted, time: .shortened))"
        }
    }

    /// - Parameters:
    ///   - unreachableSince: when the iPhone stopped answering, nil while it's in reach.
    public static func evaluate(snapshot: WatchSnapshot, hasHeardFromPhone: Bool,
                                unreachableSince: Date?, now: Date) -> BackupPrompt? {
        guard hasHeardFromPhone else { return nil }
        if let unreachableSince, snapshot.wantsListening,
           now.timeIntervalSince(unreachableSince) >= WatchRecording.outOfRangeDelay {
            return .outOfRange(since: unreachableSince)
        }
        // Paused (not idle) means a failure: the user's own Pause shows as idle.
        if snapshot.status == .interrupted || snapshot.status == .recovering || snapshot.status == .paused {
            return .iPhoneStopped(since: snapshot.since, detail: snapshot.detail)
        }
        return nil
    }
}
