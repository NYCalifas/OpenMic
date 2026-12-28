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
                       reminders: FakeReminders? = nil,
                       embedder: EmbeddingProviding = FakeEmbedder(),
                       voices: FakeVoiceStore? = nil,
                       calendar: FakeCalendar? = nil,
                       cleaner: TranscriptCleaning? = nil,
                       now: Date? = nil) -> ConversationProcessor {
        let clock = now ?? t0.addingTimeInterval(3_600)
        return ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: transcriber, diarizer: diarizer, embedder: embedder, summarizer: summarizer,
            audioStore: store, location: nil, conditions: conditions, background: background,
            settings: settings, reminders: reminders, calendar: calendar, voiceProfiles: voices,
            cleaner: cleaner, now: { clock }))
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

    /// Whisper and the speaker models loaded together were the biggest memory step measured.
    @Test func speechModelIsFreedBeforeEverySpeakerPass() async throws {
        transcriber.linesByFile["a.m4a"] = [
            TranscribedLine(start: 0, end: 9, text: "We moved the launch to Friday and design knows about it."),
        ]
        diarizer.turns = [SpeakerTurn(speakerKey: "1", start: 0, end: 10)]
        diarizer.watched = transcriber
        let processor = makeProcessor()
        processor.enqueue(segment("a.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()

        #expect(transcriber.transcribedFiles == ["a.m4a"])
        #expect(!diarizer.transcriberWasLoaded.isEmpty)
        #expect(!diarizer.transcriberWasLoaded.contains(true))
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
        #expect(summarizer.receivedTranscripts.first?.hasPrefix("[1] Speaker 1: We moved") == true)
        let segments = conversation.orderedSegments
        #expect(conversation.keyPointItems.first?.sourceIDs == [segments[0].id])
        #expect(conversation.taskItems.first?.sourceIDs == [segments[1].id])
        #expect(conversation.summary == "Discussed the launch.")
        #expect(!conversation.chunks.isEmpty)
        #expect(store.deleted == ["a.m4a"])                  // audio deleted by default
        #expect(processor.pendingCount == 0)
        #expect(processor.lastError == nil)
    }

    @Test func summaryKeepsTopicGroupsAndListLabels() async throws {
        summarizer.digest.summary = [
            SourcedLine(text: "Maya and you reviewed the launch.", lines: [1]),
            SourcedLine(text: "Launch moves to Friday.", lines: [1], group: 1, label: "Decisions"),
            SourcedLine(text: "You tell design today.", lines: [2], group: 1, label: "Decisions"),
        ]
        let conversation = try await twoSpeakerConversation(makeProcessor())
        let blocks = SummaryLayout.blocks(conversation.summaryItems)
        #expect(blocks.count == 2)
        #expect(blocks[1].isList && blocks[1].label == "Decisions")
        #expect(conversation.summaryItems[2].sourceIDs == [conversation.orderedSegments[1].id])
    }

    // MARK: Conversation types

    @Test func calendarEventMakesMeetingMinutes() async throws {
        let calendar = FakeCalendar()
        let next = t0.addingTimeInterval(7 * 86_400)
        calendar.events = [CalendarMatch(title: "Launch sync", start: t0.addingTimeInterval(-60), end: t0.addingTimeInterval(1_800),
                                         attendees: ["Maya"], location: "Room 4B", nextOccurrence: next)]
        summarizer.digest.notes = [
            SourcedLine(text: "Agree the launch date.", lines: [1], section: .purpose),
            SourcedLine(text: "Launch moves to Friday.", lines: [1], section: .decision),
        ]
        let conversation = try await twoSpeakerConversation(makeProcessor(calendar: calendar))
        #expect(conversation.kind == .meeting)
        #expect(conversation.kindReason == "from your calendar")
        #expect(conversation.calendarTitle == "Launch sync" && conversation.calendarAttendees == ["Maya"])
        #expect(summarizer.receivedContexts.last == SummaryContext(kind: .meeting, calendarTitle: "Launch sync",
                                                                   attendees: ["Maya"], nextMeeting: next,
                                                                   checkAgainstTranscript: true))   // on by default
        #expect(conversation.notes(.decision).first?.sourceIDs == [conversation.orderedSegments[0].id])
        #expect(conversation.notes(.nextMeeting).first?.date == next)     // from the repeating event
    }

    @Test func noCalendarShortChatIsEveryday() async throws {
        let conversation = try await twoSpeakerConversation(makeProcessor())
        #expect(conversation.kind == .everyday)
        #expect(summarizer.receivedContexts.last?.kind == .everyday)
    }

    @Test func choosingATypeRewritesAndSticks() async throws {
        let processor = makeProcessor()
        let conversation = try await twoSpeakerConversation(processor)
        summarizer.digest.notes = [SourcedLine(text: "Ship Friday.", lines: [1], section: .decision)]
        await processor.setKind(.meeting, for: conversation)
        #expect(conversation.kind == .meeting && conversation.kindIsUserSet)
        #expect(summarizer.receivedContexts.last?.kind == .meeting)
        await processor.resummarize(conversation)                  // detection doesn't undo the user's pick
        #expect(conversation.kind == .meeting)
        #expect(conversation.notes(.decision).map(\.text) == ["Ship Friday."])
    }

    @Test func olderSummariesCanBeRewrittenInTheNewFormat() async throws {
        let processor = makeProcessor()
        let conversation = try await twoSpeakerConversation(processor)
        conversation.kindRaw = nil                                  // summarized before types existed
        #expect(processor.olderSummaryCount() == 1)
        var progress: [Int] = []
        await processor.updateOlderSummaries { done, _ in progress.append(done) }
        #expect(progress == [1])
        #expect(conversation.kind == .everyday)
        #expect(processor.olderSummaryCount() == 0)
    }

    @Test func listsBecomeBulletsAndOwnerNameBecomesYou() async throws {
        let settings = isolatedSettings()
        settings.defaults.set("Harvey", forKey: SettingsKey.ownerName)
        summarizer.digest.summary = [SourcedLine(text: "You agreed to get strawberries, blueberries, bananas and limes.", lines: [1])]
        summarizer.digest.notes = [
            SourcedLine(text: "Strawberries, blueberries, bananas", lines: [1], section: .remember, category: .other),
            SourcedLine(text: "Check if Harvey needs to go to the store", lines: [2], section: .followUp),
        ]
        let conversation = try await twoSpeakerConversation(makeProcessor(settings: settings))
        let blocks = SummaryLayout.blocks(conversation.summaryItems)
        #expect(blocks.count == 1 && blocks[0].isList && blocks[0].label == "You agreed to get")
        #expect(blocks[0].items.map(\.text) == ["Strawberries", "Blueberries", "Bananas", "Limes"])
        #expect(conversation.notes(.remember).isEmpty)                          // repeated the gist
        #expect(conversation.notes(.followUp).first?.text == "Check if you need to go to the store")
        #expect(summarizer.receivedContexts.last?.ownerName == "Harvey")
    }

    // MARK: Your voice ("Me")

    func twoSpeakerConversation(_ processor: ConversationProcessor) async throws -> Conversation {
        transcriber.linesByFile["a.m4a"] = [
            TranscribedLine(start: 0, end: 4, text: "We moved the launch to Friday."),
            TranscribedLine(start: 5, end: 9, text: "Okay, I will tell design about the new launch date today."),
        ]
        diarizer.turns = [SpeakerTurn(speakerKey: "A", start: 0, end: 4.5), SpeakerTurn(speakerKey: "B", start: 4.5, end: 10)]
        processor.enqueue(segment("a.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        return try #require(try conversations().first)
    }

    @Test func recognizesOwnerVoiceAsMe() async throws {
        let voices = FakeVoiceStore(VoiceProfile(voice: [0, 1, 0.1]))
        diarizer.voices = ["A": [1, 0, 0], "B": [0, 0.95, 0.1]]
        let conversation = try await twoSpeakerConversation(makeProcessor(voices: voices))
        #expect(conversation.speakerName(for: "1") == "Speaker 1")
        #expect(conversation.speakerName(for: "2") == "Me")
        #expect(summarizer.receivedTranscripts.first?.contains("Me: Okay, I will") == true)
        #expect(voices.profile?.samples == 2)                    // a near-exact match refines the profile
    }

    @Test func noOwnerMatchLeavesSpeakersUnnamed() async throws {
        let voices = FakeVoiceStore(VoiceProfile(voice: [0, 0, 1]))
        diarizer.voices = ["A": [1, 0, 0], "B": [0, 1, 0]]
        let conversation = try await twoSpeakerConversation(makeProcessor(voices: voices))
        #expect(conversation.speakerNames.isEmpty)
        #expect(voices.profile?.samples == 1)
    }

    @Test func enrollmentUsesTheLongestTalker() async throws {
        let voices = FakeVoiceStore()
        diarizer.turns = [SpeakerTurn(speakerKey: "A", start: 0, end: 25), SpeakerTurn(speakerKey: "B", start: 25, end: 27)]
        diarizer.voices = ["A": [1, 0], "B": [0, 1]]
        let profile = try await makeProcessor(voices: voices).enrollOwnerVoice(samples: [Float](repeating: 0, count: 16_000 * 30))
        #expect(profile.similarity([1, 0]) > 0.99)
        #expect(voices.profile == profile)

        diarizer.voices = [:]                                     // nobody clearly heard
        var failure: OpenMicError?
        do { _ = try await makeProcessor(voices: voices).enrollOwnerVoice(samples: [0]) } catch { failure = error as? OpenMicError }
        #expect(failure == .voiceNotHeard)
    }

    @Test func markingMeLearnsWhileAudioExists() async throws {
        let voices = FakeVoiceStore()
        let processor = makeProcessor(settings: isolatedSettings([SettingsKey.keepAudio: true]), voices: voices)
        let conversation = try await twoSpeakerConversation(processor)
        diarizer.voices = ["A": [1, 0], "B": [0.2, 1]]
        #expect(await processor.learnOwnerVoice(from: conversation, speakerKey: "2"))
        #expect(voices.profile?.isUsable == true)

        conversation.audioClips = []                              // audio deleted after transcription
        #expect(await processor.learnOwnerVoice(from: conversation, speakerKey: "2") == false)
        #expect(voices.profile?.samples == 1)
    }

    @Test func recognizesRememberedPeopleOnlyWhenOn() async throws {
        let voices = FakeVoiceStore()
        voices.people = [KnownVoice(name: "Maya", profile: VoiceProfile(voice: [1, 0, 0]), consentedAt: t0)]
        diarizer.voices = ["A": [1, 0.05, 0], "B": [0, 1, 0]]
        let off = try await twoSpeakerConversation(makeProcessor(voices: voices))
        #expect(off.speakerNames.isEmpty)                         // "Recognize people I name" is off by default

        container.mainContext.delete(off)
        try container.mainContext.save()
        let on = try await twoSpeakerConversation(makeProcessor(settings: isolatedSettings([SettingsKey.recognizeOthers: true]),
                                                                voices: voices))
        #expect(on.speakerName(for: "1") == "Maya")
        #expect(on.speakerNames["2"] == nil)
    }

    @Test func unsureMatchIsOnlySuggested() async throws {
        let voices = FakeVoiceStore()
        voices.people = [KnownVoice(name: "Maya", profile: VoiceProfile(voice: [1, 0, 0]), consentedAt: t0)]
        diarizer.voices = ["A": [1, 1, 0], "B": [0, 0, 1]]           // cosine 0.71 with Maya
        let conversation = try await twoSpeakerConversation(
            makeProcessor(settings: isolatedSettings([SettingsKey.recognizeOthers: true]), voices: voices))
        #expect(conversation.speakerNames.isEmpty)
        #expect(conversation.speakerSuggestions["1"] == "Maya")
        #expect(conversation.displayName(for: "1") == "Maya?")
        #expect(summarizer.receivedTranscripts.first?.contains("Maya") == false)   // not used until confirmed
    }

    @Test func rememberingNeedsAudio() async throws {
        let voices = FakeVoiceStore()
        let processor = makeProcessor(settings: isolatedSettings([SettingsKey.keepAudio: true]), voices: voices)
        let conversation = try await twoSpeakerConversation(processor)
        diarizer.voices = ["A": [1, 0], "B": [0.2, 1]]
        #expect(await processor.rememberVoice(of: "Maya", from: conversation, speakerKey: "1") == .remembered)
        #expect(await processor.rememberVoice(of: "maya", from: conversation, speakerKey: "1") == .updated)
        #expect(voices.people.map(\.name) == ["Maya"])
        #expect(voices.people.first?.profile.samples == 2)
        conversation.audioClips = []
        #expect(await processor.rememberVoice(of: "Sam", from: conversation, speakerKey: "2") == .noAudio)
        #expect(voices.people.count == 1)
    }

    @Test func consentOnTheProfileIsAskedOnceAndLinksTheVoice() async throws {
        var book = PeopleBook()
        let recorded = book.recordVoiceConsent(name: "Ann Monks", at: t0)
        let ann = try #require(recorded)
        let voices = FakeVoiceStore()
        let processor = makeProcessor(settings: isolatedSettings([SettingsKey.keepAudio: true,
                                                                  SettingsKey.recognizeOthers: true,
                                                                  SettingsKey.peopleBook: try JSONEncoder().encode(book)]),
                                      voices: voices)
        let conversation = try await twoSpeakerConversation(processor)
        conversation.speakerNames["1"] = "Ann Monks"
        diarizer.voices = [:]                                                      // too little voice the first time
        #expect(await processor.teachVoice(of: "1", in: conversation) == .notEnoughVoice)   // not asked again
        #expect(voices.people.isEmpty)                                            // no voiceprint yet
        diarizer.voices = ["A": [1, 0], "B": [0.2, 1]]
        #expect(await processor.teachVoice(of: "1", in: conversation) == .learned)
        #expect(voices.people.first?.personID == ann.id)                          // linked by id, not name
        #expect(voices.people.first?.consentedAt == t0)                           // the date you agreed
    }

    @Test func keptAudioWithoutAClearVoiceIsNotCalledDeleted() async throws {
        let voices = FakeVoiceStore()
        let processor = makeProcessor(settings: isolatedSettings([SettingsKey.keepAudio: true]), voices: voices)
        let conversation = try await twoSpeakerConversation(processor)
        diarizer.voices = [:]                                                      // audio is there, no voice found
        #expect(!conversation.audioClips.isEmpty)
        #expect(await processor.rememberVoice(of: "Maya", from: conversation, speakerKey: "1") == .notEnoughVoice)
        #expect(voices.people.isEmpty)
    }

    @Test func voiceLearningHoldsAudioFor24Hours() async throws {
        let settings = isolatedSettings([SettingsKey.voiceLearning: true])
        let clock = Box(t0.addingTimeInterval(3_600))
        let processor = ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: transcriber, diarizer: diarizer, embedder: FakeEmbedder(), summarizer: summarizer,
            audioStore: store, location: nil, conditions: FakeConditions(), background: background,
            settings: settings, reminders: nil, now: { clock.value }))
        let conversation = try await twoSpeakerConversation(processor)
        #expect(store.deleted.isEmpty)                            // held for learning
        processor.expireLearningAudio()
        #expect(!conversation.audioClips.isEmpty)                 // still within 24 h
        clock.value = t0.addingTimeInterval(26 * 3_600)
        processor.expireLearningAudio()
        #expect(store.deleted == ["a.m4a"])
        #expect(conversation.audioClips.isEmpty)
    }

    @Test func turningVoiceLearningOffDeletesHeldAudio() async throws {
        let settings = isolatedSettings([SettingsKey.voiceLearning: true])
        let processor = makeProcessor(settings: settings)
        _ = try await twoSpeakerConversation(processor)
        #expect(store.deleted.isEmpty)
        settings.defaults.set(false, forKey: SettingsKey.voiceLearning)
        processor.expireLearningAudio()
        #expect(store.deleted == ["a.m4a"])
    }

    /// Builds 8–12 crashed when Today redrew a card for a conversation the processor had
    /// just deleted. Views now skip `isGone` conversations.
    @Test func deletedConversationIsSkippedByViews() async throws {
        transcriber.linesByFile["a.m4a"] = [TranscribedLine(start: 0, end: 2, text: "Okay thanks")]   // too short to keep
        let processor = makeProcessor()
        processor.enqueue(segment("a.m4a", at: 0))
        let shown = try #require(try conversations().first)          // on screen while it's processed
        #expect(!shown.isGone)
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        #expect(try conversations().isEmpty)
        #expect(shown.isGone)
        #expect([shown].live.isEmpty)
    }

    /// A second test iPhone showed "Summaries are unavailable right now" with no reason.
    @Test func appleIntelligenceOffSaysWhyAndSummarizesLater() async throws {
        summarizer.isAvailable = false
        summarizer.unavailableError = .appleIntelligenceOff
        transcriber.linesByFile["a.m4a"] = [TranscribedLine(start: 0, end: 5, text: "one two three four five six seven eight nine")]
        let processor = makeProcessor()
        processor.enqueue(segment("a.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        let conversation = try #require(try conversations().first)
        #expect(processor.lastError == .appleIntelligenceOff)
        #expect(processor.lastError?.recoverySuggestion?.contains("Apple Intelligence & Siri") == true)
        #expect(conversation.summary.isEmpty && conversation.needsSummaryUpdate)

        summarizer.isAvailable = true                                  // the user turned it on
        await processor.processAll()
        #expect(conversation.summary == "Discussed the launch.")
        #expect(!conversation.needsSummaryUpdate)
        #expect(processor.lastError == nil)
    }

    @Test func blockedContentIsNotRetried() async throws {
        summarizer.shouldFail = true
        summarizer.failure = .summaryBlocked
        transcriber.linesByFile["a.m4a"] = [TranscribedLine(start: 0, end: 5, text: "one two three four five six seven eight nine")]
        let processor = makeProcessor()
        processor.enqueue(segment("a.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        let conversation = try #require(try conversations().first)
        #expect(processor.lastError == .summaryBlocked)
        #expect(!conversation.needsSummaryUpdate)
        #expect(processor.lastError?.recovery == OpenMicError.Recovery.none)   // no misleading "will try again"
    }

    /// Javier 2026-12-13: a 1h 41m conversation never got a summary. After the fix, each
    /// conversation without one is tried once more, and only once.
    @Test func conversationsWithoutSummaryAreRetriedOnce() async throws {
        summarizer.shouldFail = true
        summarizer.failure = .summaryBlocked
        transcriber.linesByFile["a.m4a"] = [TranscribedLine(start: 0, end: 5, text: "one two three four five six seven eight nine")]
        let processor = makeProcessor()
        processor.enqueue(segment("a.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        let conversation = try #require(try conversations().first)
        #expect(conversation.summary.isEmpty && !conversation.needsSummaryUpdate)

        summarizer.shouldFail = false
        await processor.upgradeLegacySummaries()
        #expect(conversation.needsSummaryUpdate)
        await processor.catchUpOlderConversations()
        #expect(conversation.summary == "Discussed the launch.")
        #expect(!conversation.needsSummaryUpdate)
    }

    @Test func longNotesAreGroupedInOrder() {
        let notes = ["a b c", "d e f g", "h i", "j k l m n"]
        let groups = FoundationModelsSummarizer.groupNotes(notes, maxWords: 7)
        #expect(groups == [["a b c", "d e f g"], ["h i", "j k l m n"]])
        #expect(groups.flatMap { $0 } == notes)
        #expect(groups.allSatisfy { $0.count == 1 || Chunker.wordCount($0.joined(separator: "\n")) <= 7 })
        #expect(FoundationModelsSummarizer.trimmed("one two three four", toWords: 2) == "one two …")
        #expect(FoundationModelsSummarizer.trimmed("one two", toWords: 2) == "one two")
    }

    @Test func keepAudioSetting() async throws {
        transcriber.linesByFile["a.m4a"] = [TranscribedLine(start: 0, end: 5, text: "one two three four five six seven eight nine")]
        let processor = makeProcessor(settings: isolatedSettings([SettingsKey.keepAudio: true]))
        processor.enqueue(segment("a.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        #expect(store.deleted.isEmpty)
    }

    /// "Delete audio after" (2026-12-08): audio is kept for the chosen time, then deleted.
    @Test func audioIsDeletedAfterTheChosenTime() async throws {
        transcriber.linesByFile["a.m4a"] = [TranscribedLine(start: 0, end: 5, text: "one two three four five six seven eight nine")]
        let settings = isolatedSettings([SettingsKey.audioRetention: AudioRetention.week.rawValue])
        let clock = Box(t0.addingTimeInterval(3_600))
        let processor = ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: transcriber, diarizer: diarizer, embedder: FakeEmbedder(), summarizer: summarizer,
            audioStore: store, location: nil, conditions: FakeConditions(), background: background,
            settings: settings, reminders: nil, now: { clock.value }))
        processor.enqueue(segment("a.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        #expect(store.deleted.isEmpty)
        clock.value = t0.addingTimeInterval(6 * 86_400)
        processor.expireAudio()
        #expect(store.deleted.isEmpty)                            // inside 7 days
        clock.value = t0.addingTimeInterval(8 * 86_400)
        processor.expireAudio()
        #expect(store.deleted == ["a.m4a"])
    }

    /// Audio never outlives its transcript: 1 year of audio with 7-day transcripts keeps 7 days.
    @Test func audioNeverOutlivesTheTranscript() async throws {
        transcriber.linesByFile["a.m4a"] = [TranscribedLine(start: 0, end: 5, text: "one two three four five six seven eight nine")]
        let settings = isolatedSettings([SettingsKey.audioRetention: AudioRetention.year.rawValue,
                                         SettingsKey.retentionDays: 7])
        let clock = Box(t0.addingTimeInterval(3_600))
        let processor = ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: transcriber, diarizer: diarizer, embedder: FakeEmbedder(), summarizer: summarizer,
            audioStore: store, location: nil, conditions: FakeConditions(), background: background,
            settings: settings, reminders: nil, now: { clock.value }))
        processor.enqueue(segment("a.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        clock.value = t0.addingTimeInterval(8 * 86_400)
        processor.expireAudio()
        #expect(store.deleted == ["a.m4a"])
    }

    @Test func oldKeepAudioSwitchCarriesOver() {
        #expect(isolatedSettings([SettingsKey.keepAudio: true]).audioRetention == .never)
        #expect(isolatedSettings([SettingsKey.keepAudio: false]).audioRetention == .rightAway)
        #expect(isolatedSettings().audioRetention == .rightAway)
        #expect(isolatedSettings([SettingsKey.retentionDays: 0]).retentionDays == 0)     // Never stays Never
        #expect(isolatedSettings().retentionDays == 30)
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

    @Test func tryAgainRetriesAFailedConversation() async throws {
        transcriber.failingFiles = ["a.m4a"]
        let processor = makeProcessor()
        processor.enqueue(segment("a.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        for _ in 0..<3 { await processor.processAll() }
        let conversation = try #require(try conversations().first)
        #expect(conversation.status == .failed)
        #expect(processor.failedCount == 1)

        transcriber.failingFiles = []
        transcriber.linesByFile["a.m4a"] = [TranscribedLine(start: 0, end: 5, text: "the budget contract is due on Friday for Maya")]
        #expect(processor.retry(conversation))
        await processor.processAll()
        #expect(conversation.status == .summarized)
        #expect(processor.failedCount == 0)
    }

    @Test func oldestConversationIsFinishedFirst() async throws {
        let words = "we need to send the budget contract on Friday morning"
        transcriber.linesByFile = ["new.m4a": [TranscribedLine(start: 0, end: 5, text: words)],
                                   "old.m4a": [TranscribedLine(start: 0, end: 5, text: words)]]
        let processor = makeProcessor(settings: isolatedSettings([SettingsKey.processingMode: ProcessingMode.batterySaver.rawValue]),
                                      conditions: FakeConditions(isCharging: false))
        processor.enqueue(segment("old.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        processor.enqueue(segment("new.m4a", at: 1_000))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        #expect(transcriber.transcribedFiles == ["old.m4a", "new.m4a"])
        #expect(try conversations().allSatisfy { $0.status == .summarized })
        #expect(processor.queue.isEmpty)                      // cleared after the run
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

    // MARK: Editing

    func summarizedConversation(_ processor: ConversationProcessor) async throws -> Conversation {
        transcriber.linesByFile["a.m4a"] = [
            TranscribedLine(start: 0, end: 4, text: "Jon moved the launch to Friday."),
            TranscribedLine(start: 5, end: 9, text: "Okay, I will tell design about the new launch date today."),
        ]
        processor.enqueue(segment("a.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        return try #require(try conversations().first)
    }

    @Test func editingTranscriptKeepsOriginalAndFlagsSummary() async throws {
        let settings = isolatedSettings()
        let processor = makeProcessor(settings: settings)
        let conversation = try await summarizedConversation(processor)
        let line = conversation.orderedSegments[0]

        processor.editSegment(line, text: "John moved the launch to Friday.")
        #expect(line.text == "John moved the launch to Friday.")
        #expect(line.originalText == "Jon moved the launch to Friday.")
        #expect(conversation.needsSummaryUpdate)
        await processor.waitForReindex()     // Ask's index refreshes off the main thread
        #expect(conversation.chunks.contains { $0.text.contains("John moved") })

        processor.revertSegment(line)
        #expect(line.text == "Jon moved the launch to Friday.")
        #expect(!line.isEdited)
    }

    @Test func updateSummaryKeepsUserEdits() async throws {
        let processor = makeProcessor()
        let conversation = try await summarizedConversation(processor)
        conversation.taskItems[0].isDone = true
        conversation.keyPointItems[0].text = "Launch moved to Friday the 14th"
        conversation.keyPointItems[0].isUserEdited = true
        processor.editSegment(conversation.orderedSegments[0], text: "John moved the launch to Friday.")

        await processor.resummarize(conversation)
        #expect(!conversation.needsSummaryUpdate)
        #expect(conversation.taskItems.count == 1 && conversation.taskItems[0].isDone)
        #expect(conversation.keyPointItems.map(\.text) == ["Launch moved to Friday the 14th"])
        #expect(conversation.keyPoints == ["Launch moved to Friday the 14th"])
    }

    @Test func repeatedCorrectionsBecomeTranscriptionHints() async throws {
        let settings = isolatedSettings()
        let processor = makeProcessor(settings: settings)
        let conversation = try await summarizedConversation(processor)
        processor.editSegment(conversation.orderedSegments[0], text: "John moved the launch to Friday.")
        processor.revertSegment(conversation.orderedSegments[0])
        processor.editSegment(conversation.orderedSegments[0], text: "John moved the launch to Friday.")
        #expect(settings.personalVocabulary.terms == ["John"])

        transcriber.linesByFile["b.m4a"] = [TranscribedLine(start: 0, end: 4, text: "hello")]
        processor.enqueue(segment("b.m4a", at: 7_200))
        await processor.processAll()
        #expect(transcriber.receivedVocabulary.last == ["John"])
    }

    @Test func reassigningSpeakerFlagsSummary() async throws {
        diarizer.turns = [SpeakerTurn(speakerKey: "1", start: 0, end: 4.5), SpeakerTurn(speakerKey: "2", start: 4.5, end: 10)]
        let processor = makeProcessor()
        let conversation = try await summarizedConversation(processor)
        processor.reassignSpeaker(of: conversation.orderedSegments[1], to: "1")
        #expect(conversation.orderedSegments.map(\.speakerKey) == ["1", "1"])
        #expect(conversation.needsSummaryUpdate)
    }

    /// A paragraph changes speaker in one step (one save, one index refresh, done in the
    /// background), and a line deleted meanwhile is skipped instead of crashing.
    @Test func reassigningAParagraphIsOneChange() async throws {
        diarizer.turns = [SpeakerTurn(speakerKey: "1", start: 0, end: 4.5), SpeakerTurn(speakerKey: "2", start: 4.5, end: 10)]
        let processor = makeProcessor()
        let conversation = try await summarizedConversation(processor)
        conversation.speakerNames["1"] = "Maya"
        processor.reassignSpeaker(of: conversation.orderedSegments, to: "1")
        #expect(conversation.orderedSegments.map(\.speakerKey) == ["1", "1"])
        #expect(conversation.needsSummaryUpdate)
        await processor.waitForReindex()
        #expect(conversation.chunks.contains { $0.text.contains("Maya") })

        let first = conversation.orderedSegments[0], gone = conversation.orderedSegments[1]
        conversation.modelContext?.delete(gone)
        try conversation.modelContext?.save()
        processor.reassignSpeaker(of: [gone, first], to: "2")
        #expect(first.speakerKey == "2")
    }

    // MARK: To-dos and Reminders

    @Test func completingATaskSyncsEverywhere() async throws {
        let reminders = FakeReminders()
        let processor = makeProcessor(reminders: reminders)
        let conversation = try await summarizedConversation(processor)
        let task = try #require(conversation.taskItems.first)
        #expect(task.tags == [.personal])                             // no meeting, work place or event: Work → Personal
        let reminderID = try #require(task.reminderID)                 // pushed after summarizing
        #expect(reminders.reminders[reminderID]?.done == false)

        processor.updateTask(task.id, in: conversation) { $0.isDone = true }
        #expect(conversation.taskItems[0].isDone && conversation.taskItems[0].completedAt != nil)
        #expect(reminders.reminders[reminderID]?.done == true)

        reminders.reminders[reminderID]?.done = false                  // reopened in the Reminders app
        processor.pullReminderChanges()
        #expect(!conversation.taskItems[0].isDone)

        processor.updateTask(task.id, in: conversation) { $0.owner = "Maya" }   // not mine anymore
        #expect(reminders.reminders.isEmpty)
        #expect(conversation.taskItems[0].reminderID == nil)
    }

    /// Device bug (build 7): "What time is the party?" searched 0 conversations although a
    /// key point said "A party for Alex is scheduled at 4:30." Older builds skipped every
    /// passage when the embedding model returned nothing, so the store had no chunks.
    @Test func migratedConversationWithoutPassagesBecomesSearchable() async throws {
        let embedder = NilEmbedder()
        let processor = makeProcessor(embedder: embedder)
        let conversation = Conversation(startedAt: t0)
        conversation.endedAt = t0.addingTimeInterval(300)
        conversation.title = "Weekend plans"
        conversation.summary = "Talked about the weekend."
        conversation.keyPoints = ["A party for Alex is scheduled at 4:30.", "Me is reminded to do laundry tomorrow."]
        conversation.actionItems = [ActionItem(owner: "Me", task: "Do laundry tomorrow")]
        conversation.status = .summarized
        container.mainContext.insert(conversation)
        for (i, text) in ["Alex's party starts at four thirty.", "Don't forget the laundry tomorrow."].enumerated() {
            let segment = TranscriptSegment(startedAt: t0.addingTimeInterval(Double(i) * 10),
                                            endedAt: t0.addingTimeInterval(Double(i) * 10 + 10), text: text, speakerKey: "1")
            segment.conversation = conversation
            container.mainContext.insert(segment)
        }
        try container.mainContext.save()
        #expect(conversation.chunks.isEmpty)                    // what build 7 had on the phone

        await processor.upgradeLegacySummaries()

        #expect(conversation.chunks.contains { $0.kind == .summary })
        #expect(conversation.chunks.contains { $0.kind == .transcript })
        #expect(conversation.keyPointItems.map(\.text).contains("You are reminded to do laundry tomorrow."))

        let engine = RecallEngine(context: container.mainContext, embedder: embedder, answerer: FakeAnswerer(),
                                  now: { self.t0.addingTimeInterval(3_600) })
        let result = try engine.retrieve("What time is the party?")
        #expect(result.scope == "Searched 1 conversation")
        #expect(result.sources.contains { $0.text.contains("A party for Alex is scheduled at 4:30") })
    }

    /// Ask by meaning (2026-12-08): passages indexed by an older model are re-embedded
    /// with the current one, so every passage can be compared by meaning.
    @Test func passagesFromAnOlderModelAreReembedded() async throws {
        let processor = makeProcessor()
        let conversation = Conversation(startedAt: t0)
        conversation.endedAt = t0.addingTimeInterval(300)
        conversation.status = .summarized
        container.mainContext.insert(conversation)
        let old = MemoryChunk(startedAt: t0, text: "Budget review on Friday", embedding: [0.6, 0.8],
                              embeddingModel: "apple.sentence.en.r1")
        let none = MemoryChunk(startedAt: t0, text: "Lunch with Maya", embedding: [], embeddingModel: "")
        for chunk in [old, none] {
            chunk.conversation = conversation
            container.mainContext.insert(chunk)
        }
        try container.mainContext.save()

        await processor.upgradeLegacySummaries()

        #expect(old.embeddingModel == FakeEmbedder().modelID)
        #expect(old.embedding.count == FakeEmbedder().vocabulary.count)
        #expect(none.embeddingModel == FakeEmbedder().modelID)
    }

    @Test func clipsCutOffByAppTerminationAreRecovered() async throws {
        store.onDisk = [StoredClip(fileName: "known.aac", createdAt: t0, duration: 30),
                        StoredClip(fileName: "orphan.aac", createdAt: t0.addingTimeInterval(120), duration: 42)]
        let processor = makeProcessor()
        processor.enqueue(CapturedSegment(fileName: "known.aac", startedAt: t0, endedAt: t0.addingTimeInterval(30)))
        await processor.recoverInterruptedClips()
        let clips = try conversations().flatMap { $0.audioClips.map(\.fileName) }
        #expect(clips.sorted() == ["known.aac", "orphan.aac"])
        await processor.recoverInterruptedClips()                    // idempotent
        #expect(try conversations().flatMap(\.audioClips).count == 2)
    }

    /// Launch no longer blocks while it recovers clips, so listening can start meanwhile.
    @Test func recoveredClipsStayOutOfTheLiveConversation() async throws {
        store.onDisk = [StoredClip(fileName: "orphan.aac", createdAt: t0.addingTimeInterval(-20), duration: 15)]
        let processor = makeProcessor()
        processor.enqueue(CapturedSegment(fileName: "live-1.aac", startedAt: t0, endedAt: t0.addingTimeInterval(30)))
        await processor.recoverInterruptedClips()
        processor.enqueue(CapturedSegment(fileName: "live-2.aac", startedAt: t0.addingTimeInterval(35),
                                          endedAt: t0.addingTimeInterval(50)))
        let live = try #require(try conversations().first { $0.audioClips.contains { $0.fileName == "live-1.aac" } })
        #expect(live.audioClips.map(\.fileName) == ["live-1.aac", "live-2.aac"])
        #expect(live.endedAt == t0.addingTimeInterval(50))
        #expect(try conversations().count == 2)
    }

    /// iOS closed the app for taking over 10 s to launch (0x8BADF00D, 2026-12-17): launch must not
    /// open the audio of saved conversations, and must not open any file on the main thread.
    @Test func launchOpensOnlyUnclaimedAudioOffTheMainThread() async throws {
        store.onDisk = (0..<200).map { StoredClip(fileName: "saved-\($0).aac", createdAt: t0, duration: 30) }
            + [StoredClip(fileName: "orphan.aac", createdAt: t0.addingTimeInterval(120), duration: 42)]
        let processor = makeProcessor()
        let saved = Conversation(startedAt: t0)
        saved.audioClips = (0..<200).map {
            AudioClipRef(fileName: "saved-\($0).aac", startedAt: t0, endedAt: t0.addingTimeInterval(30))
        }
        container.mainContext.insert(saved)

        await processor.recoverInterruptedClips()
        #expect(store.openedFiles == ["orphan.aac"])
        #expect(!store.openedOnMainThread)
    }

    @Test func legacyConversationsGetTodosAndTalkTimeIsCounted() async throws {
        let settings = isolatedSettings()
        let processor = makeProcessor(settings: settings)
        let legacy = Conversation(startedAt: t0)
        legacy.endedAt = t0.addingTimeInterval(600)
        legacy.summary = "We talked."
        legacy.actionItems = [ActionItem(owner: "Me", task: "Send the deck")]
        legacy.status = .summarized
        container.mainContext.insert(legacy)

        await processor.upgradeLegacySummaries()
        #expect(legacy.taskItems.map(\.task) == ["Send the deck"])

        processor.seedTalkTimeIfNeeded()
        #expect(settings.talkTimeLedger.total == 600)
        processor.seedTalkTimeIfNeeded()                    // only once
        #expect(settings.talkTimeLedger.total == 600)
    }

    @Test func mentionedDateUsesTheEndOfARange() throws {
        let calendar = Calendar.current
        let due = try #require(Conversation.mentionedDate(in: "Review the vendor contract before April 1", relativeTo: t0))
        #expect(calendar.component(.month, from: due) == 4)
        #expect(calendar.component(.day, from: due) == 1)
        let onDay = try #require(Conversation.mentionedDate(in: "Bring the new insurance card on Dec 15", relativeTo: t0))
        #expect(calendar.component(.month, from: onDay) == 12)
        #expect(calendar.component(.day, from: onDay) == 15)
    }

    @Test func retentionKeepsSummariesSearchable() async throws {
        let processor = makeProcessor(now: t0.addingTimeInterval(40 * 86_400))
        let conversation = try await summarizedConversation(processor)
        #expect(conversation.chunks.contains { $0.kind == .summary })
        processor.purge(olderThanDays: 30)
        #expect(conversation.isArchived)
        #expect(conversation.segments.isEmpty)
        #expect(conversation.chunks.allSatisfy { $0.kind == .summary })
        #expect(conversation.chunks.first?.text.contains("Tell design") == true)
        #expect(conversation.taskItems.count == 1)
    }
}

// MARK: - Accuracy (Harvey 2026-12-08)

@MainActor
@Suite("Accuracy pipeline")
struct AccuracyPipelineTests {
    let container = Persistence.inMemory()
    let transcriber = FakeTranscriber()
    let summarizer = FakeSummarizer()
    let store = FakeAudioStore()
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func makeProcessor(settings: SettingsStore = isolatedSettings(), cleaner: TranscriptCleaning? = nil) -> ConversationProcessor {
        ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: transcriber, diarizer: FakeDiarizer(), embedder: FakeEmbedder(), summarizer: summarizer,
            audioStore: store, location: nil, conditions: FakeConditions(), background: FakeBackground(),
            settings: settings, reminders: nil, cleaner: cleaner, now: { self.t0.addingTimeInterval(3_600) }))
    }

    func clip(_ name: String, at offset: TimeInterval) -> CapturedSegment {
        CapturedSegment(fileName: name, startedAt: t0.addingTimeInterval(offset), endedAt: t0.addingTimeInterval(offset + 10))
    }

    func onlyConversation() throws -> Conversation {
        try #require(try container.mainContext.fetch(FetchDescriptor<Conversation>()).first)
    }

    /// Clips are joined and transcribed in one pass; a sentence across the clip edge stays whole.
    @Test func clipsAreTranscribedAsOneStream() async throws {
        // FakeAudioStore puts each clip 10 s into the joined audio.
        transcriber.streamLines = [
            TranscribedLine(start: 1, end: 4, text: "So for the survey we need the forms."),
            TranscribedLine(start: 8, end: 13, text: "They go out by Friday and then the report."),   // crosses into clip b
            TranscribedLine(start: 14, end: 18, text: "The report goes to Dana's team.")
        ]
        let processor = makeProcessor()
        processor.enqueue(clip("a.m4a", at: 0))
        processor.enqueue(clip("b.m4a", at: 40))         // 30 s of silence wasn't saved
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()

        let conversation = try onlyConversation()
        #expect(transcriber.transcribedFiles.isEmpty)               // no clip-by-clip pass
        #expect(transcriber.streamedSampleCounts.count == 1)
        let segments = conversation.orderedSegments
        #expect(segments.map(\.text).count == 3)
        #expect(segments[1].text == "They go out by Friday and then the report.")
        #expect(segments[1].startedAt == t0.addingTimeInterval(8))        // starts in clip a
        #expect(segments[2].startedAt == t0.addingTimeInterval(44))       // 4 s into clip b
        #expect(processor.pendingCount == 0)
    }

    /// Without continuous transcription, each clip is done on its own (as before).
    @Test func fallsBackToClipByClip() async throws {
        transcriber.linesByFile["a.m4a"] = [TranscribedLine(start: 0, end: 4, text: "First clip has enough words to keep.")]
        transcriber.linesByFile["b.m4a"] = [TranscribedLine(start: 0, end: 4, text: "Second clip also has words.")]
        let processor = makeProcessor()
        processor.enqueue(clip("a.m4a", at: 0))
        processor.enqueue(clip("b.m4a", at: 40))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        #expect(transcriber.transcribedFiles == ["a.m4a", "b.m4a"])
        #expect(try onlyConversation().orderedSegments.count == 2)
    }

    @Test func cleanupKeepsWhatWasHeardAndRespectsGuardrails() async throws {
        transcriber.linesByFile["a.m4a"] = [
            TranscribedLine(start: 0, end: 4, text: "so for the service we need the forms out by friday"),
            TranscribedLine(start: 5, end: 9, text: "the report goes to the team on monday"),
        ]
        let cleaner = FakeCleaner()
        cleaner.rewrites = [
            "so for the service we need the forms out by friday": "So for the survey, we need the forms out by Friday.",
            "the report goes to the team on monday": "Dana will email everyone the budget next week."     // rewrite: rejected
        ]
        let processor = makeProcessor(cleaner: cleaner)
        processor.enqueue(clip("a.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()

        let segments = try onlyConversation().orderedSegments
        #expect(segments[0].text == "So for the survey, we need the forms out by Friday.")
        #expect(segments[0].originalText == "so for the service we need the forms out by friday")
        #expect(segments[0].cleanedByOpenMic && !segments[0].isUserEdited)
        #expect(segments[1].text == "the report goes to the team on monday")      // kept as heard
        #expect(!segments[1].cleanedByOpenMic)
        // The summary reads the cleaned text.
        #expect(summarizer.receivedTranscripts.last?.contains("So for the survey") == true)

        // Restoring what was heard sticks, even when cleanup runs again.
        processor.revertSegment(segments[0])
        #expect(segments[0].text == "so for the service we need the forms out by friday" && segments[0].keepAsHeard)
        await processor.cleanTranscript(of: try onlyConversation())
        #expect(segments[0].text == "so for the service we need the forms out by friday")
    }

    @Test func asHeardSkipsCleanupAndCheckIsRecorded() async throws {
        transcriber.linesByFile["a.m4a"] = [TranscribedLine(start: 0, end: 4, text: "so for the service we need the forms out by friday")]
        let cleaner = FakeCleaner()
        summarizer.checkReport = SummaryCheckReport(corrections: 1, removed: 1)
        let processor = makeProcessor(settings: isolatedSettings([SettingsKey.transcriptCleanup: TranscriptCleanupMode.asHeard.rawValue]),
                                      cleaner: cleaner)
        processor.enqueue(clip("a.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()

        let conversation = try onlyConversation()
        #expect(cleaner.windows.isEmpty)
        #expect(conversation.summaryCheckedAt != nil)
        #expect(conversation.summaryCorrections == 2)
        #expect(processor.accuracyRedoCount() == 0)
    }
}

// MARK: - Summaries waiting banner (Javier 2026-12-16: "Summaries are unavailable right now",
// and Try Again did nothing visible)

@MainActor
@Suite("Summaries waiting banner")
struct SummaryBannerFlowTests {
    let container = Persistence.inMemory()
    let transcriber = FakeTranscriber()
    let summarizer = FakeSummarizer()
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func makeProcessor() -> ConversationProcessor {
        let clock = t0.addingTimeInterval(3_600)
        return ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: transcriber, diarizer: FakeDiarizer(), embedder: FakeEmbedder(), summarizer: summarizer,
            audioStore: FakeAudioStore(), location: nil, conditions: FakeConditions(), background: FakeBackground(),
            settings: isolatedSettings(), reminders: nil, now: { clock }))
    }

    func segment(_ name: String, at offset: TimeInterval, length: TimeInterval = 20) -> CapturedSegment {
        CapturedSegment(fileName: name, startedAt: t0.addingTimeInterval(offset),
                        endedAt: t0.addingTimeInterval(offset + length))
    }

    func conversations() throws -> [Conversation] {
        try container.mainContext.fetch(FetchDescriptor<Conversation>(sortBy: [SortDescriptor(\.startedAt)]))
    }

    private func savedWithoutSummary(_ error: any Error) async throws -> (ConversationProcessor, Conversation) {
        summarizer.thrown = error
        transcriber.linesByFile["a.m4a"] = [TranscribedLine(start: 0, end: 5, text: "one two three four five six seven eight nine")]
        let processor = makeProcessor()
        processor.enqueue(segment("a.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        return (processor, try #require(try conversations().first))
    }

    private func banner(_ processor: ConversationProcessor) -> SummaryBanner? {
        SummaryBanner.current(waiting: processor.summariesWaiting, lastError: processor.lastError,
                              retried: processor.summaryRetried, run: processor.summaryRun,
                              justFinished: processor.summariesJustFinished)
    }

    @Test func timeoutSaysWhyAndKeepsTheConversationWaiting() async throws {
        let (processor, conversation) = try await savedWithoutSummary(ModelGate.ModelTimeout(seconds: 180))
        #expect(processor.lastError == .summaryTimedOut)
        #expect(conversation.isWaitingForSummary)
        #expect(processor.summariesWaiting == 1)
        #expect(banner(processor) == .waiting(count: 1, reason: .timedOut, retried: false))
        #expect(banner(processor)?.actionTitle == "Summarize Now")
    }

    @Test func summarizeNowFinishesThemAndShowsTheReadyNote() async throws {
        let (processor, conversation) = try await savedWithoutSummary(ModelGate.ModelTimeout(seconds: 180))
        summarizer.thrown = nil                                     // Apple Intelligence answers now
        await processor.summarizeWaitingNow()
        #expect(conversation.summary == "Discussed the launch.")
        #expect(!conversation.isWaitingForSummary)
        #expect(processor.summariesWaiting == 0)
        #expect(processor.lastError == nil)
        #expect(processor.summaryRun == nil)
        #expect(banner(processor) == .done(count: 1))
        processor.clearSummariesDoneNote()
        #expect(banner(processor) == nil)
    }

    @Test func summarizeNowThatFailsAgainSaysSoAndOffersTryAgain() async throws {
        let (processor, conversation) = try await savedWithoutSummary(ModelGate.ModelTimeout(seconds: 180))
        await processor.summarizeWaitingNow()
        #expect(conversation.isWaitingForSummary)                   // still kept for later
        #expect(banner(processor) == .waiting(count: 1, reason: .timedOut, retried: true))
        #expect(banner(processor)?.actionTitle == "Try Again")
        processor.dismissError()
        #expect(banner(processor) == nil)
        #expect(!processor.summaryRetried)
    }

    @Test func summarizeNowWhileAppleIntelligenceIsUnavailableIsNeverSilent() async throws {
        let (processor, _) = try await savedWithoutSummary(OpenMicError.intelligenceUnavailable("fake"))
        #expect(banner(processor) == .waiting(count: 1, reason: .noAnswer, retried: false))
        summarizer.isAvailable = false
        summarizer.unavailableError = .intelligenceUnavailable("unavailable")
        await processor.summarizeWaitingNow()
        #expect(banner(processor) == .waiting(count: 1, reason: .noAnswer, retried: true))
    }

    @Test func busyAppleIntelligenceIsRetriedLater() async throws {
        let (processor, conversation) = try await savedWithoutSummary(OpenMicError.summaryBusy)
        #expect(conversation.isWaitingForSummary)
        #expect(banner(processor) == .waiting(count: 1, reason: .busy, retried: false))
        summarizer.thrown = nil
        await processor.retryWaitingSummaries()                     // on the charger, by itself
        #expect(conversation.summary == "Discussed the launch.")
        #expect(banner(processor) == .done(count: 1))               // the banner was up, so say it's done
    }

    @Test func settingsProblemsKeepTheirOwnBanner() async throws {
        let (processor, _) = try await savedWithoutSummary(OpenMicError.appleIntelligenceOff)
        #expect(processor.lastError == .appleIntelligenceOff)
        #expect(banner(processor) == nil)                           // "Turn it on in Settings" banner instead
    }

    @Test func oneSuccessDoesNotHideTheBannerWhileAnotherStillWaits() async throws {
        summarizer.thrown = ModelGate.ModelTimeout(seconds: 180)
        transcriber.linesByFile["a.m4a"] = [TranscribedLine(start: 0, end: 5, text: "one two three four five six seven eight nine")]
        transcriber.linesByFile["b.m4a"] = [TranscribedLine(start: 0, end: 5, text: "ten eleven twelve thirteen fourteen fifteen sixteen seventeen")]
        let processor = makeProcessor()
        processor.enqueue(segment("a.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        processor.enqueue(segment("b.m4a", at: 3_000))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        #expect(processor.summariesWaiting == 2)
        summarizer.thrown = nil
        await processor.retryWaitingSummaries(limit: 1)        // one gets its summary, one still waits
        #expect(processor.summariesWaiting == 1)
        #expect(banner(processor) == .waiting(count: 1, reason: .timedOut, retried: false))
        #expect(processor.lastError == .summaryTimedOut)       // still waiting, still says why
    }
}
