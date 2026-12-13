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

    /// Taps and highlights re-render the conversation screen; the snapshot must not be
    /// rebuilt for them, only when the lines it was built from change.
    @Test func cacheRebuildsOnlyWhenLinesChange() async throws {
        let container = Persistence.inMemory()
        let context = container.mainContext
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let conversation = Conversation(startedAt: t0)
        conversation.endedAt = t0.addingTimeInterval(60)
        context.insert(conversation)
        let first = TranscriptSegment(startedAt: t0, endedAt: t0.addingTimeInterval(4), text: "Hi.", speakerKey: "1")
        first.conversation = conversation
        context.insert(first)
        try context.save()

        let cache = TranscriptCache()
        for _ in 0..<10 { cache.refresh(conversation: conversation, gaps: []) }
        #expect(cache.builds == 1)

        first.text = "Hello."                     // rows read their own text: no rebuild
        await Task.yield()
        cache.refresh(conversation: conversation, gaps: [])
        #expect(cache.builds == 1)

        first.speakerKey = "2"                    // speaker changed: rebuild
        try await Task.sleep(for: .milliseconds(20))
        cache.refresh(conversation: conversation, gaps: [])
        #expect(cache.builds == 2)
        #expect(cache.transcript.speakerKeys == ["2"])

        let second = TranscriptSegment(startedAt: t0.addingTimeInterval(5), endedAt: t0.addingTimeInterval(9),
                                       text: "Hey.", speakerKey: "1")
        second.conversation = conversation        // line added: rebuild
        context.insert(second)
        try await Task.sleep(for: .milliseconds(20))
        cache.refresh(conversation: conversation, gaps: [])
        #expect(cache.builds == 3)
        #expect(cache.transcript.segments.count == 2)
    }

    /// To-dos tab: the cached list is rebuilt when a to-do changes, not on every redraw.
    @Test func taskCacheRebuildsWhenATodoChanges() async throws {
        let container = Persistence.inMemory()
        let context = container.mainContext
        let conversation = Conversation(startedAt: Date(timeIntervalSince1970: 1_800_000_000))
        conversation.taskItems = [TaskItem(task: "Send the deck", owner: "Me")]
        context.insert(conversation)
        try context.save()
        let conversations = [conversation]

        let cache = DerivedCache<[PersistentIdentifier], [TaskEntry]>()
        for _ in 0..<5 { _ = cache.value(for: conversations.modelIDs) { TaskEntry.all(in: conversations) } }
        #expect(cache.builds == 1)

        conversation.taskItems[0].isDone = true
        try await Task.sleep(for: .milliseconds(20))
        let entries = cache.value(for: conversations.modelIDs) { TaskEntry.all(in: conversations) }
        #expect(cache.builds == 2)
        #expect(entries.first?.item.isDone == true)
    }
}
