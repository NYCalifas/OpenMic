import CoreML
import Foundation
import OpenMicCore
import SwiftData
import Testing
@testable import OpenMic

/// Javier 2026-12-16 (TestFlight 202612160500): tapped lines played other words. Name hints
/// shifted Whisper's word times, and a line could start before the silence in front of it.
@MainActor
@Suite("Line times")
struct LineTimingTests {
    let container = Persistence.inMemory()
    let transcriber = FakeTranscriber()
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func makeProcessor() -> ConversationProcessor {
        ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: transcriber, diarizer: FakeDiarizer(), embedder: FakeEmbedder(), summarizer: FakeSummarizer(),
            audioStore: FakeAudioStore(), location: nil, conditions: FakeConditions(), background: FakeBackground(),
            settings: isolatedSettings([SettingsKey.audioRetention: AudioRetention.week.rawValue]), reminders: nil,
            now: { self.t0.addingTimeInterval(3_600) }))
    }

    /// Heard from 9.6 s of the joined audio; every word is in the second clip, which starts at 10 s.
    private func streamedLine(_ engine: TranscriptionEngine) -> TranscribedLine {
        let words: [(String, Double, Double)] = [(" Give", 0, 1), (" me", 1, 1.3), (" your", 1.3, 1.6), (" hand.", 1.6, 2.2),
                                                 (" Where", 2.6, 3), (" is", 3, 3.2), (" my", 3.2, 3.4), (" phone?", 3.4, 4)]
        return TranscribedLine(start: 9.6, end: 13.6, text: "Give me your hand. Where is my phone?", engine: engine,
                               words: words.map { WordTime(text: $0.0, start: $0.1, end: $0.2) })
    }

    /// Two 10 s clips with 20 s of silence between them.
    private func record(_ processor: ConversationProcessor) async throws -> Conversation {
        processor.enqueue(CapturedSegment(fileName: "a.aac", startedAt: t0, endedAt: t0.addingTimeInterval(10)))
        processor.enqueue(CapturedSegment(fileName: "b.aac", startedAt: t0.addingTimeInterval(30), endedAt: t0.addingTimeInterval(40)))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        return try #require(try container.mainContext.fetch(FetchDescriptor<Conversation>()).first)
    }

    private func check(_ lines: [TranscriptSegment]) {
        #expect(lines.map(\.text) == ["Give me your hand.", "Where is my phone?"])
        guard lines.count == 2 else { return }
        #expect(abs(lines[0].startedAt.timeIntervalSince(t0) - 30) < 0.01)      // was 9.6
        #expect(abs(lines[0].endedAt.timeIntervalSince(t0) - 31.8) < 0.01)
        #expect(abs(lines[1].startedAt.timeIntervalSince(t0) - 32.2) < 0.01)
        #expect(abs(lines[1].endedAt.timeIntervalSince(t0) - 33.6) < 0.01)
        #expect(abs((lines[0].wordTimes.last?.start ?? 0) - 1.2) < 0.01)        // measured from the moved start
        #expect(lines[1].wordTimes.first?.start == 0)
    }

    @Test func aNewConversationGetsOneLinePerSentenceInItsOwnClip() async throws {
        transcriber.streamLines = [streamedLine(.whisper)]
        check(try await record(makeProcessor()).orderedSegments)
    }

    @Test func retranscribePlacesLinesTheSameWay() async throws {
        let processor = makeProcessor()
        transcriber.streamLines = [TranscribedLine(start: 1, end: 5, text: "something else entirely was heard in this recording at first")]
        let conversation = try await record(processor)
        transcriber.streamLines = [streamedLine(.whisper)]
        #expect(await processor.retranscribe(conversation))
        check(conversation.orderedSegments)
    }

    @Test func appleLinesAreNotCut() {
        #expect(streamedLine(.apple).sentences().count == 1)
        #expect(streamedLine(.whisper).sentences().count == 2)
    }

    // MARK: Name hints

    @Test func hintRowsAreCountedLikeWhisperKitDoes() {
        #expect(PromptAwareSegmentSeeker.promptRows(nil, specialTokenBegin: 100) == 0)
        #expect(PromptAwareSegmentSeeker.promptRows([], specialTokenBegin: 100) == 0)
        #expect(PromptAwareSegmentSeeker.promptRows([5, 6, 7], specialTokenBegin: 100) == 4)     // + "start of previous text"
        #expect(PromptAwareSegmentSeeker.promptRows([5, 200, 7], specialTokenBegin: 100) == 3)   // special tokens are dropped
        let long = [Int](repeating: 1, count: 400)
        #expect(PromptAwareSegmentSeeker.promptRows(long, specialTokenBegin: 100) == 112)        // it keeps the last 111
    }

    @Test func droppingHintRowsMovesTheTextRowsToTheTop() throws {
        // Whisper's table: 1,500 columns, each row padded to 1,504 values.
        let memory = UnsafeMutableRawPointer.allocate(byteCount: 224 * 1504 * 2, alignment: 64)
        memory.initializeMemory(as: UInt8.self, repeating: 0, count: 224 * 1504 * 2)
        let table = try MLMultiArray(dataPointer: memory, shape: [224, 1500], dataType: .float16, strides: [1504, 1],
                                     deallocator: { $0.deallocate() })
        for row in 0..<224 { for column in [0, 749, 1499] { table[[row, column] as [NSNumber]] = NSNumber(value: row + 1) } }
        let moved = try PromptAwareSegmentSeeker.dropping(rows: 50, from: table)
        #expect(moved.shape == table.shape)
        #expect(moved.strides == table.strides)    // WhisperKit copies it as one block
        for column in [0, 749, 1499] {
            #expect(moved[[0, column] as [NSNumber]].intValue == 51)
            #expect(moved[[173, column] as [NSNumber]].intValue == 224)
            #expect(moved[[174, column] as [NSNumber]].intValue == 0)
        }
        #expect(moved[[0, 1] as [NSNumber]].intValue == 0)
        #expect(try PromptAwareSegmentSeeker.dropping(rows: 0, from: table) === table)
    }
}
