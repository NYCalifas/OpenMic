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

    /// How far past a clip's saved end its file can run: up to ~0.6 s of pre-roll and first
    /// buffer, for clips saved before 2026-12-15 with a late start. A line starting in that
    /// stretch plays from that clip (Javier 2026-12-15: a tap opened the menu instead).
    public static let slack: TimeInterval = 0.6

    /// How much of a line its clips must hold for it to play: a quarter of it, and at least
    /// 0.3 s (half of a line shorter than 0.6 s).
    public static func minimumCovered(of duration: TimeInterval) -> TimeInterval {
        max(min(0.3, duration * 0.5), duration * 0.25)
    }

    public static func pieces(from start: Date, to end: Date, clips: [Clip]) -> [Piece] {
        let begin = start.addingTimeInterval(-leadIn)
        let sorted = clips.sorted { $0.startedAt < $1.startedAt }
        // Clips that hold the line itself. The lead-in is added only after: matching with it
        // took a line that starts just after a clip ends as that clip's last 0.25 s, and played
        // only that sliver of the wrong sound (Javier 2026-12-16).
        let lineEnd = max(end, start.addingTimeInterval(0.01))
        let holding = sorted.filter { $0.startedAt < lineEnd && $0.endedAt > start }
        let exact: [Piece] = holding.enumerated().compactMap { index, clip in
            let lower = max(index == 0 ? begin : start, clip.startedAt), upper = min(max(end, start), clip.endedAt)
            guard upper > lower else { return nil }
            return Piece(fileName: clip.fileName,
                         from: lower.timeIntervalSince(clip.startedAt),
                         to: upper.timeIntervalSince(clip.startedAt),
                         startsAt: lower)
        }
        if !exact.isEmpty {
            // Too little of the line itself is in the clips (it barely touches one): playing
            // that fragment is the wrong sound, so the line counts as having no audio.
            let duration = max(end, start).timeIntervalSince(start)
            let covered = holding.reduce(0.0) { sum, clip in
                sum + max(0, min(max(end, start), clip.endedAt).timeIntervalSince(max(start, clip.startedAt)))
            }
            return covered >= minimumCovered(of: duration) ? exact : []
        }
        // Starts just past a clip's saved end, where an older clip's file still has audio.
        // Never further: past the file's real end there is only the wrong sound or none.
        guard let near = sorted.last(where: { start >= $0.endedAt && start.timeIntervalSince($0.endedAt) <= slack })
        else { return [] }
        let from = max(0, begin.timeIntervalSince(near.startedAt))
        let to = max(from + 0.5, end.timeIntervalSince(near.startedAt))
        return [Piece(fileName: near.fileName, from: from, to: to, startsAt: near.startedAt.addingTimeInterval(from))]
    }
}
