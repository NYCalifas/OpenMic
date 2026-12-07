import Foundation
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
