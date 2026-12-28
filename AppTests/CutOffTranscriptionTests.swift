import Foundation
import OpenMicCore
import SwiftData
import Testing
@testable import OpenMic

/// WhisperKit doesn't throw when its task is cancelled: it returns the lines it has, often none.
/// That used to look like silence, so the next pass deleted the recording and the conversation.
@MainActor
@Suite("Transcription cut off part-way")
struct CutOffTranscriptionTests {
    private final class SwallowsCancellation: TranscriptionProviding, @unchecked Sendable {
        var started = false
        var isCutOff = true
        func prepare() async throws {}
        func transcribe(fileURL: URL, vocabulary: [String]) async throws -> [TranscribedLine] { await listen() }
        func transcribe(samples: [Float], vocabulary: [String]) async throws -> [TranscribedLine] { await listen() }
        private func listen() async -> [TranscribedLine] {
            started = true
            if isCutOff {
                try? await Task.sleep(for: .seconds(60))
                return []
            }
            return [TranscribedLine(start: 0, end: 9, text: "We moved the launch to Friday and design knows about it.")]
        }
    }

    /// One clip is transcribed on its own; two go through as one stream.
    @Test(arguments: [1, 2]) func theRecordingIsKeptAndTranscribedNextTime(clips: Int) async throws {
        let container = Persistence.inMemory()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let transcriber = SwallowsCancellation()
        let store = FakeAudioStore()
        let processor = ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: transcriber, diarizer: FakeDiarizer(), embedder: FakeEmbedder(), summarizer: FakeSummarizer(),
            audioStore: store, location: nil, conditions: FakeConditions(), background: FakeBackground(),
            settings: isolatedSettings(), reminders: nil, now: { t0.addingTimeInterval(3_600) }))
        for index in 0..<clips {
            let start = t0.addingTimeInterval(Double(index) * 20)
            processor.enqueue(CapturedSegment(fileName: "\(index).m4a", startedAt: start, endedAt: start.addingTimeInterval(10)))
        }
        processor.closeConversationIfIdle(force: true)

        let run = Task { await processor.processAll() }
        while !transcriber.started { try await Task.sleep(for: .milliseconds(10)) }
        run.cancel()
        await run.value
        #expect(try container.mainContext.fetchCount(FetchDescriptor<PendingAudio>()) == clips)
        #expect(store.deleted.isEmpty)

        transcriber.isCutOff = false
        await processor.processAll()
        let conversation = try #require(try container.mainContext.fetch(FetchDescriptor<Conversation>()).first)
        #expect(conversation.status == .summarized)
        #expect(!conversation.segments.isEmpty)
    }
}
