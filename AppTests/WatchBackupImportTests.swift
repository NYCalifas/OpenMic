import Foundation
import OpenMicCore
import SwiftData
import Testing
@testable import OpenMic

/// Option B: clips from the Watch backup mic arriving on the iPhone.
@MainActor
@Suite("Watch backup mic import")
struct WatchBackupImportTests {
    let container = Persistence.inMemory()
    let transcriber = FakeTranscriber()
    let store = FakeAudioStore()
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "watch-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store.root = folder
    }

    func makeProcessor() -> ConversationProcessor {
        let clock = t0.addingTimeInterval(3_600)
        return ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: transcriber, diarizer: FakeDiarizer(), embedder: FakeEmbedder(), summarizer: FakeSummarizer(),
            audioStore: store, location: nil, conditions: FakeConditions(), background: FakeBackground(),
            settings: isolatedSettings(), reminders: nil, now: { clock }))
    }

    /// A clip file as WatchConnectivity would hand it over.
    func incoming(at offset: TimeInterval, length: TimeInterval = 60) throws -> (WatchClip, URL) {
        let clip = WatchClip(startedAt: t0.addingTimeInterval(offset), endedAt: t0.addingTimeInterval(offset + length),
                             peakPower: -20)
        let file = folder.appending(path: "incoming-\(clip.id.uuidString)")
        try Data([1, 2, 3]).write(to: file)
        return (clip, file)
    }

    func conversations() throws -> [Conversation] {
        try container.mainContext.fetch(FetchDescriptor<Conversation>(sortBy: [SortDescriptor(\.startedAt)]))
    }

    @Test func watchClipsJoinTheOpenConversationNearby() throws {
        let processor = makeProcessor()
        processor.enqueue(CapturedSegment(fileName: "a.aac", startedAt: t0, endedAt: t0.addingTimeInterval(20)))
        let (clip, file) = try incoming(at: 60)                    // 40 s after the iPhone clip
        #expect(processor.importWatchClip(clip, from: file))
        let all = try conversations()
        #expect(all.count == 1)
        #expect(all[0].audioClips.map(\.fileName) == ["a.aac", clip.fileName])
        #expect(all[0].endedAt == clip.endedAt)
        #expect(FileManager.default.fileExists(atPath: store.url(for: clip.fileName).path))
        #expect(processor.pendingCount == 2)
    }

    @Test func lateWatchClipsStartTheirOwnConversation() throws {
        let processor = makeProcessor()
        let (first, firstFile) = try incoming(at: -3_000)
        let (second, secondFile) = try incoming(at: -2_940)        // next minute
        processor.importWatchClip(first, from: firstFile)
        processor.importWatchClip(second, from: secondFile)
        let all = try conversations()
        #expect(all.count == 1)
        #expect(all[0].startedAt == first.startedAt)
        #expect(all[0].endedAt == second.endedAt)
    }

    @Test func watchLinesAreLabeledAndWaitForMoreClips() async throws {
        let processor = makeProcessor()
        let (clip, file) = try incoming(at: -600)
        transcriber.linesByFile[clip.fileName] = [TranscribedLine(start: 1, end: 5, text: "Recorded on the wrist today.")]
        processor.importWatchClip(clip, from: file)
        await processor.processAll()
        let conversation = try #require(try conversations().first)
        #expect(conversation.orderedSegments.map(\.recordedOnWatch) == [true])
        // Clips are still arriving (about one a minute), so it isn't summarized yet.
        #expect(conversation.status == .transcribed)
    }

    @Test func duplicateDeliveryIsIgnored() throws {
        let processor = makeProcessor()
        let (clip, file) = try incoming(at: 0)
        processor.importWatchClip(clip, from: file)
        let again = folder.appending(path: "again")
        try Data([1]).write(to: again)
        #expect(processor.importWatchClip(clip, from: again))
        #expect(try conversations().first?.audioClips.count == 1)
    }
}
