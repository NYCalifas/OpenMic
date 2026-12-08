import Foundation
import OpenMicCore
import SwiftData
import Testing
@testable import OpenMic

@Suite("Persistence")
struct PersistenceTests {
    /// A store set aside must take its journal with it: the -wal file holds the most
    /// recent changes, and a fresh store must not pick up the old journal.
    @Test func settingAsideMovesTheJournalToo() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = directory.appending(path: "default.store")
        for suffix in ["", "-wal", "-shm"] {
            try Data("x".utf8).write(to: URL(fileURLWithPath: store.path + suffix))
        }

        Persistence.setAside(store, stamp: 42)

        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        #expect(names == ["default.corrupt-42.store", "default.corrupt-42.store-shm", "default.corrupt-42.store-wal"])
        #expect(Persistence.setAsideStores(near: store).map(\.lastPathComponent) == ["default.corrupt-42.store"])
    }

    @Test func protectedDataIsAvailableWhenUnlocked() {
        #expect(ProtectedData.isAvailable)      // the Simulator never locks app files
    }
}

@MainActor
@Suite("Store recovery")
struct StoreRecoveryTests {
    /// Harvey 2026-12-07: after a restart, build 202612070530 set the locked database aside
    /// and his conversations disappeared. They must come back, without duplicates.
    @Test func setAsideConversationsComeBackOnce() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let backup = directory.appending(path: "default.corrupt-1.store")
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        // The old database, as it was before it was set aside.
        do {
            let schema = Schema(Persistence.models)
            let old = try ModelContainer(for: schema, configurations: ModelConfiguration("old", schema: schema, url: backup))
            let context = ModelContext(old)
            let conversation = Conversation(startedAt: start)
            conversation.title = "Dinner plans"
            conversation.taskItems = [TaskItem(task: "Book the table", owner: "Me")]
            conversation.audioClips = [AudioClipRef(fileName: "a.aac", startedAt: start, endedAt: start.addingTimeInterval(30))]
            conversation.status = .summarized
            context.insert(conversation)
            let segment = TranscriptSegment(startedAt: start, endedAt: start.addingTimeInterval(5), text: "Let's book it.", speakerKey: "1")
            segment.conversation = conversation
            context.insert(segment)
            let chunk = MemoryChunk(startedAt: start, text: "Let's book it.", embedding: [0.1, 0.2], embeddingModel: "m")
            chunk.conversation = conversation
            context.insert(chunk)
            context.insert(PendingAudio(fileName: "waiting.aac", startedAt: start, endedAt: start, conversationID: UUID()))
            try context.save()
            withExtendedLifetime(old) {}
        }

        // The new database: its leftover audio "a.aac" became a duplicate conversation.
        let container = Persistence.inMemory()      // keep the container alive: a context does not retain it
        let current = container.mainContext
        let duplicate = Conversation(startedAt: start)
        duplicate.audioClips = [AudioClipRef(fileName: "a.aac", startedAt: start, endedAt: start.addingTimeInterval(30))]
        current.insert(duplicate)
        let newer = Conversation(startedAt: start.addingTimeInterval(86_400))
        newer.title = "After the restart"
        current.insert(newer)
        try current.save()

        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let result = await StoreRecovery.recoverIfNeeded(into: current, defaults: defaults, backups: [backup]) { _ in true }
        #expect(result == StoreRecovery.Result(conversations: 1, pendingClips: 1, duplicatesRemoved: 1))

        let titles = try current.fetch(FetchDescriptor<Conversation>(sortBy: [SortDescriptor(\.startedAt)])).map(\.title)
        #expect(titles == ["Dinner plans", "After the restart"])
        let restored = try #require(try current.fetch(FetchDescriptor<Conversation>()).first { $0.title == "Dinner plans" })
        #expect(restored.segments.map(\.text) == ["Let's book it."])
        #expect(restored.chunks.count == 1 && !restored.chunks[0].embeddingInt8.isEmpty)
        #expect(restored.taskItems.map(\.task) == ["Book the table"])
        #expect(FileManager.default.fileExists(atPath: backup.path))      // never deleted

        let again = await StoreRecovery.recoverIfNeeded(into: current, defaults: defaults, backups: [backup]) { _ in true }
        #expect(again == StoreRecovery.Result())
    }
}
