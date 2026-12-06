import Foundation

/// How the transcript is shown: speaker paragraphs (default) or one row per segment.
public enum TranscriptStyle: String, CaseIterable, Identifiable, Sendable {
    case paragraphs, lines
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .paragraphs: "Paragraphs"
        case .lines: "Lines"
        }
    }
}

/// Joins back-to-back segments from the same speaker into paragraphs (speaker turns).
/// Segments stay the unit of editing, sourcing and highlighting; this only groups them for display.
public enum TranscriptParagraphs {
    public struct Segment: Equatable, Sendable {
        public var id: UUID
        public var speakerKey: String?
        public var startedAt: Date
        public var endedAt: Date

        public init(id: UUID, speakerKey: String?, startedAt: Date, endedAt: Date) {
            self.id = id
            self.speakerKey = speakerKey
            self.startedAt = startedAt
            self.endedAt = endedAt
        }
    }

    public struct Paragraph: Equatable, Identifiable, Sendable {
        /// The first segment's id (stable while the paragraph's start doesn't change; used to scroll).
        public var id: UUID { segmentIDs[0] }
        public var speakerKey: String?
        public var startedAt: Date
        public var segmentIDs: [UUID]
    }

    /// A new paragraph starts when the speaker changes, after a pause longer than `maxPause`,
    /// when the current one already spans `maxSpan` (so long turns get a fresh time),
    /// or right before a segment listed in `breakBefore` (e.g. after a listening gap).
    public static func group(_ segments: [Segment], maxPause: TimeInterval = 10, maxSpan: TimeInterval = 60,
                             breakBefore: Set<UUID> = []) -> [Paragraph] {
        var paragraphs: [Paragraph] = []
        var lastEnd: Date?
        for segment in segments.sorted(by: { $0.startedAt < $1.startedAt }) {
            if var current = paragraphs.last, let lastEnd,
               current.speakerKey == segment.speakerKey,
               segment.startedAt.timeIntervalSince(lastEnd) <= maxPause,
               segment.startedAt.timeIntervalSince(current.startedAt) < maxSpan,
               !breakBefore.contains(segment.id) {
                current.segmentIDs.append(segment.id)
                paragraphs[paragraphs.count - 1] = current
            } else {
                paragraphs.append(Paragraph(speakerKey: segment.speakerKey, startedAt: segment.startedAt, segmentIDs: [segment.id]))
            }
            lastEnd = max(lastEnd ?? segment.endedAt, segment.endedAt)
        }
        return paragraphs
    }

    /// The paragraph holding a segment (to scroll to it from a summary line).
    public static func paragraphID(containing segmentID: UUID, in paragraphs: [Paragraph]) -> UUID? {
        paragraphs.first { $0.segmentIDs.contains(segmentID) }?.id
    }
}
