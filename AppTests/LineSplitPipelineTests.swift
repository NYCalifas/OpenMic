import Foundation
import OpenMicCore
import SwiftData
import Testing
@testable import OpenMic

/// Javier 2026-12-13: one paragraph held two voices because a long recognized line got one
/// speaker by majority. Lines are now cut where the voice changes, and any line can be given
/// to You, a person or someone new from the hold menu (which splits its paragraph).
@MainActor
@Suite("Split lines by voice")
struct LineSplitPipelineTests {
    let container = Persistence.inMemory()
    let transcriber = FakeTranscriber()
    let diarizer = FakeDiarizer()
    let store = FakeAudioStore()
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func makeProcessor() -> ConversationProcessor {
        ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: transcriber, diarizer: diarizer, embedder: FakeEmbedder(), summarizer: FakeSummarizer(),
            audioStore: store, location: nil, conditions: FakeConditions(), background: FakeBackground(),
            settings: isolatedSettings(), reminders: nil, voiceProfiles: FakeVoiceStore(),
            now: { self.t0.addingTimeInterval(3_600) }))
    }

    /// "Is it eight?" (speaker 1, 0–3 s) then "Milford has eight." (speaker 2, 3.2–5 s) in one line.
    private var mixedLine: TranscribedLine {
        let words = ["Milk", " the", " campus", " has", " eight,", " is", " it?", " Milford", " has", " eight.", " Okay,", " check", " that."]
        let times: [Double] = [0, 0.4, 0.8, 1.2, 1.6, 2.0, 2.4, 3.2, 3.6, 4.0, 4.4, 4.8, 5.2]
        return TranscribedLine(start: 1, end: 6.6, text: words.joined(),
                               words: zip(words, times).map { WordTime(text: $0, start: $1, end: $1 + 0.35) })
    }

    @Test func aLineWithTwoVoicesBecomesTwoLines() async throws {
        transcriber.linesByFile["a.m4a"] = [mixedLine]
        diarizer.turns = [SpeakerTurn(speakerKey: "1", start: 0, end: 4.0), SpeakerTurn(speakerKey: "2", start: 4.0, end: 10)]
        let processor = makeProcessor()
        processor.enqueue(CapturedSegment(fileName: "a.m4a", startedAt: t0, endedAt: t0.addingTimeInterval(10)))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        let conversation = try #require(try container.mainContext.fetch(FetchDescriptor<Conversation>()).first)
        let lines = conversation.orderedSegments
        #expect(lines.map(\.text) == ["Milk the campus has eight, is it?", "Milford has eight. Okay, check that."])
        #expect(lines.map(\.speakerKey) == ["1", "2"])
        #expect(lines[1].startedAt == t0.addingTimeInterval(1 + 3.2))
        #expect(lines[1].endedAt == t0.addingTimeInterval(6.6))
    }

    @Test func oneVoiceKeepsTheLineWhole() async throws {
        transcriber.linesByFile["a.m4a"] = [mixedLine]
        diarizer.turns = [SpeakerTurn(speakerKey: "1", start: 0, end: 10)]
        let processor = makeProcessor()
        processor.enqueue(CapturedSegment(fileName: "a.m4a", startedAt: t0, endedAt: t0.addingTimeInterval(10)))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        let conversation = try #require(try container.mainContext.fetch(FetchDescriptor<Conversation>()).first)
        #expect(conversation.segments.count == 1)
        #expect(conversation.segments.first?.speakerKey == "1")
    }
}
