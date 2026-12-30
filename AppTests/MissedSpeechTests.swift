import Foundation
import OpenMicCore
import SwiftData
import Testing
@testable import OpenMic

/// Whisper given names to spell can write nothing for a noisy stretch where people talk.
/// That stretch is listened to again without the names.
@MainActor
@Suite("Speech missed because of name hints")
struct MissedSpeechRetryTests {
    /// Writes `withHints` when it gets names and the next of `withoutHints`
    /// (timed from the piece's start) when it doesn't.
    private final class SilencedByNames: TranscriptionProviding, @unchecked Sendable {
        var withHints: [TranscribedLine] = []
        var withoutHints: [[TranscribedLine]] = []
        var secondListenFails = false
        private(set) var secondListens: [Double] = []      // seconds of audio in each
        func prepare() async throws {}
        func transcribe(fileURL: URL, vocabulary: [String]) async throws -> [TranscribedLine] { withHints }
        func transcribe(samples: [Float], vocabulary: [String]) async throws -> [TranscribedLine] {
            guard vocabulary.isEmpty else { return withHints }
            secondListens.append(Double(samples.count) / 16_000)
            if secondListenFails { throw OpenMicError.transcriptionFailed("fake") }
            return withoutHints.isEmpty ? [] : withoutHints.removeFirst()
        }
    }

    private let container = Persistence.inMemory()
    private let transcriber = SilencedByNames()
    private let check = FakeSpeechCheck()
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let opening = "We moved the launch to Friday and design knows about it."
    private let missed = "Priya will send the budget on Monday."

    private func line(_ start: Double, _ end: Double, _ text: String, _ engine: TranscriptionEngine = .whisper) -> TranscribedLine {
        TranscribedLine(start: start, end: end, text: text, engine: engine)
    }

    private func makeProcessor(names: Bool = true) -> ConversationProcessor {
        let people = PeopleBook(people: names ? [Person(name: "Priya")] : [])
        let settings = isolatedSettings([SettingsKey.audioRetention: AudioRetention.week.rawValue,
                                         SettingsKey.peopleBook: (try? JSONEncoder().encode(people)) ?? Data()])
        return ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: transcriber, diarizer: FakeDiarizer(), embedder: FakeEmbedder(), summarizer: FakeSummarizer(),
            audioStore: FakeAudioStore(), location: nil, conditions: FakeConditions(), background: FakeBackground(),
            settings: settings, reminders: nil, speechCheck: check, now: { t0.addingTimeInterval(3_600) }))
    }

    /// Back-to-back 10 s clips, with talk all the way through.
    private func record(_ processor: ConversationProcessor, clips: Int) async throws -> Conversation {
        for index in 0..<clips {
            let start = t0.addingTimeInterval(Double(index) * 10)
            check.byFile["\(index).m4a"] = FakeSpeechCheck.speech([0...10])
            processor.enqueue(CapturedSegment(fileName: "\(index).m4a", startedAt: start, endedAt: start.addingTimeInterval(10)))
        }
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        return try #require(try container.mainContext.fetch(FetchDescriptor<Conversation>()).first)
    }

    /// One clip is transcribed from its file; two go through as one stream.
    @Test(arguments: [1, 2]) func theMissedStretchIsRecoveredInItsPlace(clips: Int) async throws {
        transcriber.withHints = [line(0, 4, opening)]
        transcriber.withoutHints = [[line(1, 4, missed)]]
        let conversation = try await record(makeProcessor(), clips: clips)
        #expect(conversation.orderedSegments.map(\.text) == [opening, missed])
        // Only the part with no text, then only what that left.
        #expect(transcriber.secondListens == [Double(clips) * 10 - 4, Double(clips) * 10 - 8])
        let start = try #require(conversation.orderedSegments.last).startedAt.timeIntervalSince(t0)
        #expect(abs(start - 5) < 0.01)
        #expect(conversation.transcriptionEngine == .whisper)
    }

    /// In noise the second listen can stop early too.
    @Test func whatIsStillMissingIsHeardAgain() async throws {
        let later = "Then we can order the new chairs."
        transcriber.withHints = [line(0, 4, opening)]
        transcriber.withoutHints = [[line(0, 6, missed)], [line(0, 9.5, later)]]
        let conversation = try await record(makeProcessor(), clips: 2)
        #expect(conversation.orderedSegments.map(\.text) == [opening, missed, later])
        #expect(transcriber.secondListens == [16, 10])
    }

    @Test func aStretchThatGivesNothingIsNotTriedTwiceAndRoundsAreLimited() async throws {
        let presence = FakeSpeechCheck.speech([0...60])
        let audio = [Float](repeating: 0, count: 960_000)
        _ = try await transcriber.recoveringMissedSpeech([], hints: ["Priya"], presence: presence, duration: 60) { audio }
        #expect(transcriber.secondListens == [60])

        transcriber.withoutHints = (0..<10).map { _ in [line(0, 5, missed)] }
        _ = try await transcriber.recoveringMissedSpeech([], hints: ["Priya"], presence: presence, duration: 60) { audio }
        #expect(transcriber.secondListens == [60, 60, 55, 50])
    }

    /// Whisper pads short audio with silence, and once made up a line there (65 s into 60 s of audio).
    @Test func aLineAfterTheAudioEndsIsMadeUp() async throws {
        transcriber.withoutHints = [[line(2, 5, missed), line(12, 14, "Mind of the")]]
        let lines = try await transcriber.recoveringMissedSpeech([], hints: ["Priya"], presence: FakeSpeechCheck.speech([0...10]),
                                                                 duration: 10) { [Float](repeating: 0, count: 160_000) }
        #expect(lines.map(\.text) == [missed])
    }

    @Test func retranscribeRecoversItToo() async throws {
        transcriber.withHints = [line(0, 20, opening)]
        let processor = makeProcessor()
        let conversation = try await record(processor, clips: 2)
        #expect(transcriber.secondListens.isEmpty)
        transcriber.withHints = [line(0, 4, opening)]
        transcriber.withoutHints = [[line(1, 4, missed)]]
        #expect(await processor.retranscribe(conversation))
        #expect(conversation.orderedSegments.map(\.text) == [opening, missed])
    }

    @Test func nothingIsHeardTwiceWithoutNamesOrWithApple() async throws {
        transcriber.withHints = [line(0, 4, opening)]
        transcriber.withoutHints = [[line(0, 4, opening)]]
        _ = try await record(makeProcessor(names: false), clips: 1)
        #expect(transcriber.secondListens.isEmpty)

        let apple = [line(0, 4, opening, .apple)]
        let same = try await transcriber.recoveringMissedSpeech(apple, hints: ["Priya"], presence: FakeSpeechCheck.speech([0...20]),
                                                                duration: 20) { [Float](repeating: 0, count: 320_000) }
        #expect(same == apple)
        #expect(transcriber.secondListens.isEmpty)
    }

    @Test func aFailedSecondListenKeepsTheFirst() async throws {
        transcriber.withHints = [line(0, 4, opening)]
        transcriber.secondListenFails = true
        let conversation = try await record(makeProcessor(), clips: 2)
        #expect(conversation.orderedSegments.map(\.text) == [opening])
        #expect(conversation.status == .summarized)
    }

    @Test func aStretchFilledByAppleKeepsTheWhisperTag() {
        #expect([line(0, 1, "a", .apple), line(1, 2, "b", .whisper)].mainEngine == .whisper)
        #expect([line(0, 1, "a", .apple)].mainEngine == .apple)
        #expect([TranscribedLine]().mainEngine == nil)
    }
}
