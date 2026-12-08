import Foundation
import OpenMicCore
import SwiftData
import Testing
@testable import OpenMic

/// Harvey 2026-12-08: a 1 h meeting and several short conversations stayed "Waiting"
/// overnight. Their audio was all transcribed while each was still the open conversation,
/// then the app closed before it was closed in memory, so nothing ever picked them up.
@MainActor
@Suite("Stuck Waiting conversations")
struct StuckWaitingTests {
    let container = Persistence.inMemory()
    let transcriber = FakeTranscriber()
    let store = FakeAudioStore()
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func makeProcessor() -> ConversationProcessor {
        ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: transcriber, diarizer: FakeDiarizer(), embedder: FakeEmbedder(), summarizer: FakeSummarizer(),
            audioStore: store, location: nil, conditions: FakeConditions(), background: FakeBackground(),
            settings: isolatedSettings(), reminders: nil, now: { self.t0.addingTimeInterval(86_400) }))
    }

    func conversations() throws -> [Conversation] {
        try container.mainContext.fetch(FetchDescriptor<Conversation>())
    }

    @Test func transcribedButNeverClosedIsSummarizedAfterRelaunch() async throws {
        transcriber.linesByFile["a.m4a"] = [TranscribedLine(start: 0, end: 4, text: "So for the survey we need the forms out by Friday.")]
        let first = makeProcessor()
        first.enqueue(CapturedSegment(fileName: "a.m4a", startedAt: t0, endedAt: t0.addingTimeInterval(10)))
        await first.processAll()                                   // transcribed while still the open conversation
        let conversation = try #require(try conversations().first)
        #expect(conversation.status == .pending)                   // app quits here

        await makeProcessor().processAll()                         // next launch
        #expect(conversation.status == .summarized)
    }

    @Test func tooShortStuckConversationIsRemoved() async throws {
        transcriber.linesByFile["b.m4a"] = [TranscribedLine(start: 0, end: 1, text: "Okay.")]
        let first = makeProcessor()
        first.enqueue(CapturedSegment(fileName: "b.m4a", startedAt: t0, endedAt: t0.addingTimeInterval(2)))
        await first.processAll()
        await makeProcessor().processAll()
        #expect(try conversations().isEmpty)
    }

    @Test func theOpenConversationIsLeftAlone() async throws {
        transcriber.linesByFile["c.m4a"] = [TranscribedLine(start: 0, end: 4, text: "Still talking about the survey forms for Friday.")]
        let processor = makeProcessor()
        processor.enqueue(CapturedSegment(fileName: "c.m4a", startedAt: t0, endedAt: t0.addingTimeInterval(10)))
        await processor.processAll()
        await processor.processAll()
        #expect(try conversations().first?.status == .pending)     // still open: not summarized in pieces
    }
}
