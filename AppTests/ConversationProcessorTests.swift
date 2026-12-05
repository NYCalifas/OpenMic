import Foundation
import OpenMicCore
import SwiftData
import Testing
@testable import OpenMic

@MainActor
@Suite("ConversationProcessor")
struct ConversationProcessorTests {
    let container = Persistence.inMemory()
    let transcriber = FakeTranscriber()
    let diarizer = FakeDiarizer()
    let summarizer = FakeSummarizer()
    let store = FakeAudioStore()
    let background = FakeBackground()
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func makeProcessor(settings: SettingsStore = isolatedSettings(),
                       conditions: FakeConditions = FakeConditions(),
                       now: Date? = nil) -> ConversationProcessor {
        let clock = now ?? t0.addingTimeInterval(3_600)
        return ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: transcriber, diarizer: diarizer, embedder: FakeEmbedder(), summarizer: summarizer,
            audioStore: store, location: nil, conditions: conditions, background: background,
            settings: settings, now: { clock }))
    }

    func segment(_ name: String, at offset: TimeInterval, length: TimeInterval = 20) -> CapturedSegment {
        CapturedSegment(fileName: name, startedAt: t0.addingTimeInterval(offset),
                        endedAt: t0.addingTimeInterval(offset + length))
    }

    func conversations() throws -> [Conversation] {
        try container.mainContext.fetch(FetchDescriptor<Conversation>(sortBy: [SortDescriptor(\.startedAt)]))
    }

    @Test func clipsWithinGapShareAConversation() throws {
        let processor = makeProcessor()
        processor.enqueue(segment("a.m4a", at: 0))
        processor.enqueue(segment("b.m4a", at: 60))        // 40 s after a ends
        processor.enqueue(segment("c.m4a", at: 600))       // long gap → new conversation
        let all = try conversations()
        #expect(all.count == 2)
        #expect(all[0].audioClips.map(\.fileName) == ["a.m4a", "b.m4a"])
        #expect(processor.pendingCount == 3)
    }

    @Test func fullPipelineLabelsSpeakersSummarizesAndIndexes() async throws {
        transcriber.linesByFile["a.m4a"] = [
            TranscribedLine(start: 0, end: 4, text: "We moved the launch to Friday."),
            TranscribedLine(start: 5, end: 9, text: "Okay, I will tell design about the new launch date today."),
        ]
        diarizer.turns = [SpeakerTurn(speakerKey: "1", start: 0, end: 4.5), SpeakerTurn(speakerKey: "2", start: 4.5, end: 10)]
        let processor = makeProcessor()
        processor.enqueue(segment("a.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()

        let conversation = try #require(try conversations().first)
        #expect(conversation.status == .summarized)
        #expect(conversation.title == "Launch sync")
        #expect(conversation.actionItems == [ActionItem(owner: "Me", task: "Tell design")])
        #expect(conversation.orderedSegments.map(\.speakerKey) == ["1", "2"])
        #expect(summarizer.receivedTranscripts.first?.hasPrefix("Speaker 1: We moved") == true)
        #expect(!conversation.chunks.isEmpty)
        #expect(store.deleted == ["a.m4a"])                  // audio deleted by default
        #expect(processor.pendingCount == 0)
        #expect(processor.lastError == nil)
    }

    @Test func keepAudioSetting() async throws {
        transcriber.linesByFile["a.m4a"] = [TranscribedLine(start: 0, end: 5, text: "one two three four five six seven eight nine")]
        let processor = makeProcessor(settings: isolatedSettings([SettingsKey.keepAudio: true]))
        processor.enqueue(segment("a.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        #expect(store.deleted.isEmpty)
    }

    @Test func shortConversationsAreDropped() async throws {
        transcriber.linesByFile["a.m4a"] = [TranscribedLine(start: 0, end: 1, text: "ok thanks")]
        let processor = makeProcessor()
        processor.enqueue(segment("a.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        #expect(try conversations().isEmpty)
    }

    @Test func transcriptionFailureRetriesThenMarksFailed() async throws {
        transcriber.failingFiles = ["a.m4a"]
        let processor = makeProcessor()
        processor.enqueue(segment("a.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        #expect(processor.pendingCount == 1)                 // kept for retry
        #expect(processor.lastError == nil)
        await processor.processAll()
        await processor.processAll()
        #expect(processor.pendingCount == 0)
        #expect(try conversations().first?.status == .failed)
        #expect(processor.lastError == .transcriptionFailed("fake"))
    }

    @Test func summaryFailureStillIndexesTranscript() async throws {
        transcriber.linesByFile["a.m4a"] = [TranscribedLine(start: 0, end: 5, text: "the budget contract is due on Friday for Maya")]
        summarizer.shouldFail = true
        let processor = makeProcessor()
        processor.enqueue(segment("a.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        let conversation = try #require(try conversations().first)
        #expect(conversation.status == .summarized)
        #expect(conversation.title.hasPrefix("the budget contract"))
        #expect(!conversation.chunks.isEmpty)
        #expect(processor.lastError == .intelligenceUnavailable("fake"))
    }

    @Test func batterySaverDefersUntilCharging() async throws {
        let saver = isolatedSettings([SettingsKey.processingMode: ProcessingMode.batterySaver.rawValue])
        let processor = makeProcessor(settings: saver, conditions: FakeConditions(isCharging: false))
        processor.enqueue(segment("a.m4a", at: 0))
        await processor.processIfAllowed()
        #expect(background.scheduled == 1)
        #expect(processor.pendingCount == 1)
    }

    @Test func hotDeviceDefers() async {
        let processor = makeProcessor(conditions: FakeConditions(isCharging: true, thermalIsSerious: true))
        await processor.processIfAllowed()
        #expect(background.scheduled == 1)
    }

    @Test func idleConversationClosesAfterGap() {
        let processor = makeProcessor(now: t0.addingTimeInterval(60))
        processor.enqueue(segment("a.m4a", at: 0))          // ends at 20 s; now = 60 s
        #expect(!processor.closeConversationIfIdle())
        let later = makeProcessor(now: t0.addingTimeInterval(500))
        later.enqueue(segment("b.m4a", at: 0))
        #expect(later.closeConversationIfIdle())
    }

    @Test func retentionAndDeleteEverything() throws {
        let processor = makeProcessor(now: t0.addingTimeInterval(40 * 86_400))
        processor.enqueue(segment("old.m4a", at: 0))
        processor.purge(olderThanDays: 30)
        #expect(try conversations().isEmpty)
        #expect(store.deleted.contains("old.m4a"))

        processor.enqueue(segment("new.m4a", at: 39 * 86_400))
        processor.deleteEverything()
        #expect(try conversations().isEmpty)
        #expect(store.deletedAll)
        #expect(processor.pendingCount == 0)
    }
}
