import Foundation

/// Settings › Privacy › "Delete audio after" (Harvey 2026-12-08): the same choices as
/// transcripts, plus "Right away". Audio lets you tap a line to hear it and helps
/// OpenMic learn voices. It never leaves the iPhone and is never kept longer than
/// its transcript.
public enum AudioRetention: String, CaseIterable, Identifiable, Sendable {
    case rightAway, week, month, year, never

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .rightAway: "Right away"
        case .week: "7 days"
        case .month: "30 days"
        case .year: "1 year"
        case .never: "Never"
        }
    }

    /// Days to keep audio after a conversation ends; 0 = right after processing, nil = forever.
    public var days: Int? {
        switch self {
        case .rightAway: 0
        case .week: 7
        case .month: 30
        case .year: 365
        case .never: nil
        }
    }

    /// About 33 MB of audio a day at 3 hours of talk (≈ 12 GB a year).
    static let megabytesPerDay = 33.0

    /// Storage at 3 hours a day for how long audio is really kept (capped by the transcript
    /// setting). Nil for Right away, when no audio is stored.
    public func storageEstimate(transcriptDays: Int) -> String? {
        guard self != .rightAway else { return nil }
        let kept = isCapped(byTranscriptDays: transcriptDays) ? transcriptDays : days
        guard let kept else { return "About 12 GB a year" }
        let megabytes = Double(kept) * Self.megabytesPerDay
        if megabytes < 950 { return "About \(max(50, Int((megabytes / 50).rounded()) * 50)) MB" }
        return "About \(Int((megabytes / 1_000).rounded())) GB"
    }

    /// The saved choice, or the old "Keep audio recordings" switch for people upgrading.
    public static func stored(_ raw: String?, legacyKeepAudio: Bool) -> AudioRetention {
        raw.flatMap(AudioRetention.init(rawValue:)) ?? (legacyKeepAudio ? .never : .rightAway)
    }

    /// How long audio is actually kept after a conversation ends (nil = forever).
    /// - transcriptDays: "Delete transcripts after" (0 = never). Audio never outlives the transcript.
    /// - minimumHold: voice learning / "Find Speakers Again" keep audio at least this long.
    public func hold(transcriptDays: Int, minimumHold: TimeInterval = 0) -> TimeInterval? {
        var seconds: TimeInterval? = days.map { TimeInterval($0) * 86_400 }
        if transcriptDays > 0 {
            let cap = TimeInterval(transcriptDays) * 86_400
            seconds = min(seconds ?? cap, cap)
        }
        guard let value = seconds else { return nil }
        return max(value, minimumHold)
    }

    /// True when the transcript setting shortens this choice (shown in Settings).
    public func isCapped(byTranscriptDays transcriptDays: Int) -> Bool {
        guard transcriptDays > 0 else { return false }
        return (days ?? .max) > transcriptDays
    }
}

/// Which stretch of audio to play for transcript lines: clip files and offsets, with a
/// short lead-in so the first word isn't clipped.
public enum PlaybackPlan {
    public struct Clip: Equatable, Sendable {
        public let fileName: String
        public let startedAt: Date
        public let endedAt: Date
        public init(fileName: String, startedAt: Date, endedAt: Date) {
            self.fileName = fileName; self.startedAt = startedAt; self.endedAt = endedAt
        }
    }

    /// One file to play from `from` to `to` seconds.
    public struct Piece: Equatable, Sendable {
        public let fileName: String
        public let from: TimeInterval
        public let to: TimeInterval
        /// Wall-clock time at `from`, to follow along in the transcript.
        public let startsAt: Date
    }

    public static let leadIn: TimeInterval = 0.3

    /// How far outside a clip's saved times a line may fall and still play from that clip.
    /// A clip's file starts with up to 0.5 s of audio from before its saved start (pre-roll),
    /// so older lines at the end of a clip can land just past it (Javier 2026-12-15: a tap
    /// opened the menu instead of playing).
    public static let slack: TimeInterval = 2

    public static func pieces(from start: Date, to end: Date, clips: [Clip]) -> [Piece] {
        let begin = start.addingTimeInterval(-leadIn)
        let sorted = clips.sorted { $0.startedAt < $1.startedAt }
        let exact: [Piece] = sorted.compactMap { clip in
            let lower = max(begin, clip.startedAt), upper = min(end, clip.endedAt)
            guard upper > lower else { return nil }
            return Piece(fileName: clip.fileName,
                         from: lower.timeIntervalSince(clip.startedAt),
                         to: upper.timeIntervalSince(clip.startedAt),
                         startsAt: lower)
        }
        if !exact.isEmpty { return exact }
        // Just outside every clip: play the nearest one at the line's own offset. The file
        // runs a little past its saved end, and the player stops at the end of the file.
        func distance(_ clip: Clip) -> TimeInterval {
            if start > clip.endedAt { return start.timeIntervalSince(clip.endedAt) }
            if end < clip.startedAt { return clip.startedAt.timeIntervalSince(end) }
            return 0
        }
        guard let near = sorted.filter({ distance($0) <= slack }).min(by: { distance($0) < distance($1) }) else { return [] }
        let from = max(0, begin.timeIntervalSince(near.startedAt))
        let to = max(from + 0.5, end.timeIntervalSince(near.startedAt))
        return [Piece(fileName: near.fileName, from: from, to: to, startsAt: near.startedAt.addingTimeInterval(from))]
    }
}
