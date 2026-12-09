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

    let voices = FakeVoiceStore()

    func makeProcessor(settings: SettingsStore = isolatedSettings()) -> ConversationProcessor {
        ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: transcriber, diarizer: diarizer, embedder: FakeEmbedder(), summarizer: FakeSummarizer(),
            audioStore: store, location: nil, conditions: FakeConditions(), background: FakeBackground(),
            settings: settings, reminders: nil, voiceProfiles: voices, now: { self.t0.addingTimeInterval(3_600) }))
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

    // MARK: Unknown lines decided by voice (Harvey 2026-12-08)

    @Test func unknownLineMatchingAVoiceGetsThatSpeaker() async throws {
        diarizer.turns = [SpeakerTurn(speakerKey: "1", start: 0, end: 4.5)]     // second line (5–9 s) uncovered
        diarizer.voices = ["1": [1, 0, 0]]
        diarizer.shortAudioVoices = ["1": [0.97, 0.1, 0]]                         // the line sounds like speaker 1
        let conversation = try await record(makeProcessor())
        #expect(conversation.orderedSegments.map(\.speakerKey) == ["1", "1"])
    }

    @Test func unknownLineWithADifferentVoiceStaysUnknown() async throws {
        diarizer.turns = [SpeakerTurn(speakerKey: "1", start: 0, end: 4.5)]
        diarizer.voices = ["1": [1, 0, 0]]
        diarizer.shortAudioVoices = ["1": [0, 1, 0]]                              // someone else: no guessing
        let conversation = try await record(makeProcessor())
        #expect(conversation.orderedSegments.map(\.speakerKey) == ["1", nil])
    }

    // MARK: Tagging teaches the voice

    @Test func taggingYourselfTeachesYourVoice() async throws {
        diarizer.turns = [SpeakerTurn(speakerKey: "1", start: 0, end: 10)]
        diarizer.voices = ["1": [1, 0, 0]]
        let processor = makeProcessor(settings: isolatedSettings([SettingsKey.voiceLearning: true]))
        let conversation = try await record(processor)
        let key = processor.assignSpeaker(conversation.orderedSegments, toName: TaskOwner.me, in: conversation)
        #expect(await processor.teachVoice(of: key, in: conversation) == .learned)
        #expect(voices.profile?.isUsable == true)
    }

    @Test func taggingSomeoneAsksConsentOnceThenLearns() async throws {
        diarizer.turns = [SpeakerTurn(speakerKey: "1", start: 0, end: 10)]
        diarizer.voices = ["1": [1, 0, 0]]
        let processor = makeProcessor(settings: isolatedSettings([SettingsKey.voiceLearning: true,
                                                                  SettingsKey.recognizeOthers: true]))
        let conversation = try await record(processor)
        let key = processor.assignSpeaker(conversation.orderedSegments, toName: "Peter", in: conversation)
        #expect(await processor.teachVoice(of: key, in: conversation) == .needsConsent)
        #expect(voices.people.isEmpty)                                            // nothing stored without consent

        voices.people = [KnownVoice(name: "Peter", profile: VoiceProfile(voice: [0.9, 0.1, 0]), consentedAt: t0)]
        #expect(await processor.teachVoice(of: key, in: conversation) == .learned)
        #expect(voices.people.first?.profile.samples == 2)
    }

    @Test func taggingWithoutRecognitionOrAudioSaysWhy() async throws {
        let processor = makeProcessor()                                           // voice learning off: audio deleted
        let conversation = try await record(processor)
        let key = processor.assignSpeaker(conversation.orderedSegments, toName: "Peter", in: conversation)
        #expect(await processor.teachVoice(of: key, in: conversation) == .noAudio)
    }

    // MARK: Naming relabels the rest by voice (Harvey 2026-12-09)

    /// Line 1 (0–6 s) is speaker 1; line 2 (7–9 s) is a second, unnamed speaker.
    func recordTwoVoices(_ processor: ConversationProcessor) async throws -> Conversation {
        transcriber.linesByFile["a.m4a"] = [
            TranscribedLine(start: 0, end: 6, text: "So for the survey we need the forms out by Friday."),
            TranscribedLine(start: 7, end: 9, text: "And the numbers too.")
        ]
        diarizer.turns = [SpeakerTurn(speakerKey: "1", start: 0, end: 6.5), SpeakerTurn(speakerKey: "2", start: 6.5, end: 10)]
        diarizer.voices = ["1": [1, 0, 0], "2": [0, 1, 0]]
        processor.enqueue(CapturedSegment(fileName: "a.m4a", startedAt: t0, endedAt: t0.addingTimeInterval(10)))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        return try #require(try container.mainContext.fetch(FetchDescriptor<Conversation>()).first)
    }

    @Test func namingRelabelsTheSameVoiceAndUndoRestores() async throws {
        let processor = makeProcessor(settings: isolatedSettings([SettingsKey.voiceLearning: true]))
        let conversation = try await recordTwoVoices(processor)
        #expect(conversation.orderedSegments.map(\.speakerKey) == ["1", "2"])
        conversation.speakerNames["1"] = "Maya"
        diarizer.voicesBySeconds = [6: ["1": [1, 0, 0]], 2: ["2": [0.95, 0.1, 0]]]   // speaker 2 sounds like Maya
        diarizer.turns = [SpeakerTurn(speakerKey: "1", start: 0, end: 10), SpeakerTurn(speakerKey: "2", start: 0, end: 10)]
        let changes = await processor.relabelByVoice(toward: "1", in: conversation)
        #expect(changes.count == 1)
        #expect(conversation.orderedSegments.map(\.speakerKey) == ["1", "1"])
        processor.undoRelabel(changes, in: conversation)
        #expect(conversation.orderedSegments.map(\.speakerKey) == ["1", "2"])
    }

    @Test func namingLeavesADifferentVoiceAlone() async throws {
        let processor = makeProcessor(settings: isolatedSettings([SettingsKey.voiceLearning: true]))
        let conversation = try await recordTwoVoices(processor)
        conversation.speakerNames["1"] = "Maya"
        diarizer.voicesBySeconds = [6: ["1": [1, 0, 0]], 2: ["2": [0.6, 0.8, 0]]]    // 0.6: not a strong match
        diarizer.turns = [SpeakerTurn(speakerKey: "1", start: 0, end: 10), SpeakerTurn(speakerKey: "2", start: 0, end: 10)]
        #expect(await processor.relabelByVoice(toward: "1", in: conversation).isEmpty)
        #expect(conversation.orderedSegments.map(\.speakerKey) == ["1", "2"])
        // A looser setting accepts it.
        #expect(await processor.relabelByVoice(toward: "1", in: conversation, threshold: 0.55).count == 1)
    }

    @Test func voiceMatchSettingSetsTheBar() async throws {
        let strict = makeProcessor(settings: isolatedSettings([SettingsKey.voiceLearning: true,
                                                               SettingsKey.voiceMatch: VoiceMatchLevel.stricter.rawValue]))
        let conversation = try await recordTwoVoices(strict)
        conversation.speakerNames["1"] = "Maya"
        diarizer.voicesBySeconds = [6: ["1": [1, 0, 0]], 2: ["2": [0.75, 0.66, 0]]]  // about 0.75
        diarizer.turns = [SpeakerTurn(speakerKey: "1", start: 0, end: 10), SpeakerTurn(speakerKey: "2", start: 0, end: 10)]
        #expect(await strict.relabelByVoice(toward: "1", in: conversation).isEmpty)       // Stricter needs 0.80
        let balanced = makeProcessor(settings: isolatedSettings([SettingsKey.voiceLearning: true]))
        #expect(await balanced.relabelByVoice(toward: "1", in: conversation).count == 1)  // Balanced: 0.72
    }

    @Test func namingNeedsAudio() async throws {
        let processor = makeProcessor()                                           // audio deleted after processing
        let conversation = try await recordTwoVoices(processor)
        conversation.speakerNames["1"] = "Maya"
        #expect(await processor.relabelByVoice(toward: "1", in: conversation).isEmpty)
    }
}
