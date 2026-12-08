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
}
