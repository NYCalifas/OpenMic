import Foundation
import OpenMicCore
import SwiftData
import Testing
@testable import OpenMic

@MainActor
@Suite("Transcript snapshot")
struct TranscriptSnapshotTests {
    /// Harvey 2026-12-07: opening a 27-minute conversation took seconds. The snapshot
    /// computes order, speakers, pauses and paragraphs in one pass; results must match.
    @Test func ordersSpeakersPausesAndParagraphsInOnePass() throws {
        let container = Persistence.inMemory()      // keep the container alive: a context does not retain it
        let context = container.mainContext
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let conversation = Conversation(startedAt: t0)
        conversation.endedAt = t0.addingTimeInterval(600)
        context.insert(conversation)
        // Inserted out of order on purpose.
        let lines: [(Double, String, String)] = [(20, "2", "Sure."), (0, "1", "Hi."), (5, "1", "How are you?"), (300, "1", "Back again.")]
        for (offset, key, text) in lines {
            let segment = TranscriptSegment(startedAt: t0.addingTimeInterval(offset),
                                            endedAt: t0.addingTimeInterval(offset + 4), text: text, speakerKey: key)
            segment.conversation = conversation
            context.insert(segment)
        }
        let pause = ListeningGap(ListeningGapRecord(start: t0.addingTimeInterval(100), end: t0.addingTimeInterval(200), cause: .call))
        context.insert(pause)

        let snapshot = TranscriptSnapshot(conversation: conversation, gaps: [pause])
        #expect(snapshot.segments.map(\.text) == ["Hi.", "How are you?", "Sure.", "Back again."])
        #expect(snapshot.speakerKeys == ["1", "2"])
        #expect(conversation.speakerKeys == ["1", "2"])
        let back = try #require(snapshot.segments.last)
        #expect(snapshot.gapBefore[back.id] === pause)
        #expect(snapshot.gapBefore.count == 1)
        #expect(snapshot.paragraphs.count == 3)        // Hi + How are you · Sure · (pause) Back again
    }
}
