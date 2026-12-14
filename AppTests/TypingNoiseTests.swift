import Foundation
import OpenMicCore
import SwiftData
import Testing
@testable import OpenMic

/// Keyboard typing must not turn into "Thank you. Thank you." (Javier 2026-12-12).
@MainActor
@Suite("Typing noise")
struct TypingNoiseTests {
    let container = Persistence.inMemory()
    let transcriber = FakeTranscriber()
    let store = FakeAudioStore()
    let check = FakeSpeechCheck()
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func makeProcessor(settings: SettingsStore = isolatedSettings(), speechCheck: Bool = true) -> ConversationProcessor {
        let clock = t0.addingTimeInterval(3_600)
        return ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: transcriber, diarizer: FakeDiarizer(), embedder: FakeEmbedder(), summarizer: FakeSummarizer(),
            audioStore: store, location: nil, conditions: FakeConditions(), background: FakeBackground(),
            settings: settings, reminders: nil, speechCheck: speechCheck ? check : nil, now: { clock }))
    }

    func segment(_ name: String, at offset: TimeInterval) -> CapturedSegment {
        CapturedSegment(fileName: name, startedAt: t0.addingTimeInterval(offset), endedAt: t0.addingTimeInterval(offset + 20))
    }

    func lines(_ conversation: Conversation) -> [String] { conversation.orderedSegments.map(\.text) }

    @Test func typingOnlyClipIsSkippedAndItsAudioDeleted() async throws {
        transcriber.linesByFile["talk.m4a"] = [
            TranscribedLine(start: 0, end: 5, text: "We moved the launch to Friday, tell design today please."),
        ]
        transcriber.linesByFile["keys.m4a"] = [TranscribedLine(start: 0, end: 3, text: "Thank you. Thank you. Thank you.")]
        check.byFile = ["talk.m4a": FakeSpeechCheck.speech([0...6]), "keys.m4a": FakeSpeechCheck.typing]
        let processor = makeProcessor()
        processor.enqueue(segment("talk.m4a", at: 0))
        processor.enqueue(segment("keys.m4a", at: 30))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()

        let conversation = try #require(try container.mainContext.fetch(FetchDescriptor<Conversation>()).first)
        #expect(lines(conversation) == ["We moved the launch to Friday, tell design today please."])
        #expect(!transcriber.transcribedFiles.contains("keys.m4a"))
        #expect(store.deleted.contains("keys.m4a"))
    }

    @Test func quietSpeechClipIsKept() async throws {
        transcriber.linesByFile["far.m4a"] = [TranscribedLine(start: 0, end: 4, text: "Can you send me the budget by Monday?")]
        check.byFile = ["far.m4a": SpeechPresence(windows: [.init(start: 0, end: 20, speech: 0.2, typing: 0)])]
        let processor = makeProcessor()
        processor.enqueue(segment("far.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()

        let conversation = try #require(try container.mainContext.fetch(FetchDescriptor<Conversation>()).first)
        #expect(lines(conversation) == ["Can you send me the budget by Monday?"])
        #expect(transcriber.transcribedFiles.contains("far.m4a"))   // not skipped by the typing filter
    }

    @Test func madeUpThankYouDuringTypingIsDroppedButSpeechKept() async throws {
        transcriber.linesByFile["mixed.m4a"] = [
            TranscribedLine(start: 0, end: 5, text: "Can you send me the deck before the call tomorrow?"),
            TranscribedLine(start: 10, end: 12, text: "Thank you."),       // typing, no speech here
        ]
        check.byFile = ["mixed.m4a": SpeechPresence(windows: [
            .init(start: 0, end: 6, speech: 0.9, typing: 0),
            .init(start: 8, end: 20, speech: 0.05, typing: 0.8),
        ])]
        let processor = makeProcessor()
        processor.enqueue(segment("mixed.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()

        let conversation = try #require(try container.mainContext.fetch(FetchDescriptor<Conversation>()).first)
        #expect(lines(conversation) == ["Can you send me the deck before the call tomorrow?"])
    }

    @Test func withoutClassifierOnlyLoopsAreDropped() async throws {
        transcriber.linesByFile["a.m4a"] = [
            TranscribedLine(start: 0, end: 5, text: "Can you send me the deck before the call tomorrow?"),
            TranscribedLine(start: 6, end: 7, text: "Thank you."),
            TranscribedLine(start: 10, end: 13, text: "Thank you, thank you, thank you."),
        ]
        let processor = makeProcessor(speechCheck: false)
        processor.enqueue(segment("a.m4a", at: 0))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()

        let conversation = try #require(try container.mainContext.fetch(FetchDescriptor<Conversation>()).first)
        #expect(lines(conversation) == ["Can you send me the deck before the call tomorrow?", "Thank you."])
    }

    @Test func olderTranscriptsLoseThankYouLoopsOnce() throws {
        let context = container.mainContext
        let conversation = Conversation(startedAt: t0)
        context.insert(conversation)
        let texts = ["Let's go over the budget numbers for next quarter now.", "Thank you.", "Thank you.", "Thank you.",
                     "Thanks for watching!"]
        for (index, text) in texts.enumerated() {
            let segment = TranscriptSegment(startedAt: t0.addingTimeInterval(Double(index) * 5),
                                            endedAt: t0.addingTimeInterval(Double(index) * 5 + 4), text: text)
            segment.conversation = conversation
            context.insert(segment)
        }
        try context.save()
        let settings = isolatedSettings()
        makeProcessor(settings: settings).removeNoiseLinesOnce()
        #expect(lines(conversation) == ["Let's go over the budget numbers for next quarter now."])
        #expect(settings.defaults.bool(forKey: ConversationProcessor.noiseCleanupKey))
    }
}
