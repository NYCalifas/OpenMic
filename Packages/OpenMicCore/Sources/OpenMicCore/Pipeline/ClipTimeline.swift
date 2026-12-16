import Foundation

/// Maps times in one continuous recognition pass back to the wall clock.
///
/// Several speech clips (silence between them isn't saved) are joined end to end and
/// transcribed as one stream, so sentences that cross a clip edge stay whole and the
/// recognizer keeps the context of what was said before. Each recognized line starts
/// in one clip; its wall-clock time is that clip's start plus the time into the clip.
public struct ClipTimeline: Sendable, Equatable {
    public struct Clip: Sendable, Equatable {
        public let id: String
        /// Seconds from the start of the joined audio.
        public let offset: TimeInterval
        public let startedAt: Date
        public init(id: String, offset: TimeInterval, startedAt: Date) {
            self.id = id
            self.offset = offset
            self.startedAt = startedAt
        }
    }

    public let clips: [Clip]

    public init(_ clips: [Clip]) { self.clips = clips.sorted { $0.offset < $1.offset } }

    /// The clip a time in the joined audio falls in (the last one starting at or before it).
    public func clip(at time: TimeInterval) -> Clip? {
        guard !clips.isEmpty else { return nil }
        return clips.last { $0.offset <= time + 0.001 } ?? clips.first
    }

    /// Wall-clock time for a time in the joined audio.
    public func date(at time: TimeInterval) -> Date? {
        guard let clip = clip(at: time) else { return nil }
        return clip.startedAt.addingTimeInterval(max(0, time - clip.offset))
    }

    /// A recognized line placed on the wall clock.
    public struct Placement: Sendable, Equatable {
        public let clipID: String
        public let start: Date
        public let end: Date
        /// Word times, measured from the placed start.
        public let words: [WordTime]
    }

    /// A word that reaches this far into a clip is said in that clip.
    static let edgeTolerance: TimeInterval = 0.1
    /// More missing time than this between two clips is a silence that wasn't saved. Clips cut
    /// by the 60 s rollover follow each other directly, and a word can really cross that edge.
    static let silentGap: TimeInterval = 0.25
    /// Without word times, a line starting this close to a clip's end may belong to the next one.
    static let lastMoments: TimeInterval = 1

    /// Places a line of the joined audio on the wall clock. Recognizers often start a line's
    /// first word early, in the quiet end of the clip before. Joined, that is a fraction of a
    /// second; on the wall clock it is the whole silence between the clips, so the line's start
    /// used to jump back by seconds (2026-12-16: 8.3 s). Such a line now starts where its own
    /// clip starts. An end that barely touches the next clip stays in its own clip the same way.
    /// - Parameters:
    ///   - start: seconds into the joined audio. `end` too.
    ///   - words: word times relative to `start`; may be empty.
    public func place(start: TimeInterval, end: TimeInterval, words: [WordTime] = []) -> Placement? {
        guard !clips.isEmpty else { return nil }
        var from = start
        let early = index(at: start)
        let home: Int
        if let first = words.first {
            home = index(at: start + max(first.start, first.end - Self.edgeTolerance))
        } else if early + 1 < clips.count, case let edge = clips[early + 1].offset,
                  edge - start <= Self.lastMoments, end - edge > edge - start {
            home = early + 1
        } else {
            home = early
        }
        if home > early, (early..<home).contains(where: { silence(after: $0) > Self.silentGap }) {
            from = max(start, clips[home].offset)
        }
        let until = max(from, end), clip = clips[index(at: from)]
        let last = clips[index(at: max(from, until - Self.edgeTolerance))]
        let startDate = clip.startedAt.addingTimeInterval(max(0, from - clip.offset))
        let endDate = last.startedAt.addingTimeInterval(max(0, until - last.offset))
        let moved = from - start
        return Placement(clipID: clip.id, start: startDate, end: max(startDate, endDate), words: moved == 0 ? words : words.map {
            WordTime(text: $0.text, start: max(0, $0.start - moved), end: max(0, $0.end - moved))
        })
    }

    private func index(at time: TimeInterval) -> Int { clips.lastIndex { $0.offset <= time + 0.001 } ?? 0 }

    /// Wall-clock time between a clip's audio and the next clip that isn't in either.
    private func silence(after index: Int) -> TimeInterval {
        let clip = clips[index], next = clips[index + 1]
        return next.startedAt.timeIntervalSince(clip.startedAt) - (next.offset - clip.offset)
    }
}
