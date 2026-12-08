import Foundation
import OpenMicCore
import SwiftData
import Testing
@testable import OpenMic

/// Harvey 2026-12-08: speaker labels vanished when voices weren't separated, so there
/// was nothing to tap to name anyone. Now the reason is kept, the audio is held for a
/// retry, and any paragraph can be given to You, a person or someone new.
@MainActor
@Suite("Speaker issues")
struct SpeakerIssuePipelineTests {
    let container = Persistence.inMemory()
    let transcriber = FakeTranscriber()
    let diarizer = FakeDiarizer()
    let store = FakeAudioStore()
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func makeProcessor() -> ConversationProcessor {
        ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: transcriber, diarizer: diarizer, embedder: FakeEmbedder(), summarizer: FakeSummarizer(),
            audioStore: store, location: nil, conditions: FakeConditions(), background: FakeBackground(),
            settings: isolatedSettings(), reminders: nil, now: { self.t0.addingTimeInterval(3_600) }))
    }

    func record(_ processor: ConversationProcessor) async throws -> Conversation {
        transcriber.linesByFile["a.m4a"] = [
            TranscribedLine(start: 0, end: 4, text: "So for the survey we need the forms out by Friday."),
            TranscribedLine(start: 5, end: 9, text: "Okay and the numbers, do we put those in?")
        ]
        processor.enqueue(CapturedSegment(fileName: "a.m4a", startedAt: t0, endedAt: t0.addingTimeInterval(10)))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        return try #require(try container.mainContext.fetch(FetchDescriptor<Conversation>()).first)
    }

    @Test func failedSplitIsExplainedAndRetried() async throws {
        diarizer.error = OpenMicError.diarizationUnavailable
        let processor = makeProcessor()
        let conversation = try await record(processor)
        #expect(conversation.speakerIssue == .modelsUnavailable)
        #expect(conversation.segments.allSatisfy { $0.speakerKey == nil })
        #expect(!conversation.audioClips.isEmpty)          // held so "Find Speakers Again" can work
        #expect(store.deleted.isEmpty)

        diarizer.error = nil
        diarizer.turns = [SpeakerTurn(speakerKey: "1", start: 0, end: 4.5), SpeakerTurn(speakerKey: "2", start: 4.5, end: 10)]
        let left = await processor.findSpeakersAgain(in: conversation)
        #expect(left == nil)
        #expect(conversation.speakerIssue == nil)
        #expect(Set(conversation.segments.compactMap(\.speakerKey)) == ["1", "2"])
        #expect(conversation.audioClips.isEmpty)           // no longer needed
        #expect(store.deleted == ["a.m4a"])
    }

    @Test func noTurnsMeansNoVoicesAndAudioIsNotHeld() async throws {
        let processor = makeProcessor()
        let conversation = try await record(processor)
        #expect(conversation.speakerIssue == .noVoices)
        #expect(conversation.audioClips.isEmpty)
    }

    @Test func unknownParagraphsCanBeGivenToAName() async throws {
        let processor = makeProcessor()
        let conversation = try await record(processor)
        let segments = conversation.orderedSegments
        let me = processor.assignSpeaker([segments[0]], toName: TaskOwner.me, in: conversation)
        let maria = processor.assignSpeaker([segments[1]], toName: "Maria", in: conversation)
        #expect(me != maria)
        #expect(conversation.speakerNames[me] == "Me")
        #expect(conversation.speakerNames[maria] == "Maria")
        #expect(conversation.speakerIssue == nil)
        // The same name reuses its key; "Someone New…" makes an unnamed one.
        #expect(processor.assignSpeaker([segments[1]], toName: "maria", in: conversation) == maria)
        let new = processor.assignSpeaker([segments[1]], toName: nil, in: conversation)
        #expect(![me, maria].contains(new))
        #expect(conversation.speakerNames[new] == nil)
    }
}
