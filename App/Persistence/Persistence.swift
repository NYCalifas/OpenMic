import Foundation
import SwiftData
import os

enum Persistence {
    static let models: [any PersistentModel.Type] = [
        Conversation.self, TranscriptSegment.self, MemoryChunk.self, PendingAudio.self,
        BatteryTest.self, BatterySample.self, InterruptionEvent.self, ListeningGap.self
    ]

    /// On-disk store. If it can't be opened (corruption, failed migration), the broken
    /// store is moved aside and a fresh one is created, instead of crashing at launch.
    ///
    /// Never call this before the first unlock after a restart (`ProtectedData.isAvailable`):
    /// the store is locked then, and a locked store must not be mistaken for a broken one.
    @MainActor
    static func makeContainer() -> ModelContainer {
        let schema = Schema(models)
        let log = Logger(subsystem: "app.openmic", category: "persistence")
        let configuration = ModelConfiguration(schema: schema)
        do {
            return try ModelContainer(for: schema, configurations: configuration)
        } catch {
            guard ProtectedData.isAvailable else {
                // Locked, not broken: leave the files alone and try again on the next launch.
                log.error("Store locked (device not unlocked yet); using a temporary store")
                return inMemory()
            }
            log.fault("Store failed to open, resetting: \(error.localizedDescription)")
            setAside(configuration.url)
            do {
                return try ModelContainer(for: schema, configurations: configuration)
            } catch {
                log.fault("Falling back to in-memory store: \(error.localizedDescription)")
                return inMemory()
            }
        }
    }

    /// Moves the store and its journal files (-wal, -shm) together, so the backup is
    /// complete and the fresh store doesn't pick up the old journal.
    static func setAside(_ url: URL, stamp: Int = Int(Date.now.timeIntervalSince1970)) {
        let backup = url.deletingPathExtension().appendingPathExtension("corrupt-\(stamp).store")
        let fileManager = FileManager.default
        try? fileManager.moveItem(at: url, to: backup)
        for suffix in ["-wal", "-shm"] {
            let from = URL(fileURLWithPath: url.path + suffix)
            guard fileManager.fileExists(atPath: from.path) else { continue }
            try? fileManager.moveItem(at: from, to: URL(fileURLWithPath: backup.path + suffix))
        }
    }

    /// Stores set aside by `setAside`, newest first.
    static func setAsideStores(near url: URL = ModelConfiguration(schema: Schema(models)).url) -> [URL] {
        let directory = url.deletingLastPathComponent()
        let prefix = url.deletingPathExtension().lastPathComponent + ".corrupt-"
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "store" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// For tests and previews.
    @MainActor
    static func inMemory() -> ModelContainer {
        // swiftlint:disable:next force_try
        try! ModelContainer(for: Schema(models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }
}

/// After a restart, iOS keeps the app's files and settings locked until the first
/// unlock. Places (visit monitoring) can wake OpenMic before that, so launch code
/// checks this before reading the database or settings.
enum ProtectedData {
    /// A tiny file with the same protection as the database ("until first unlock").
    /// If it can be read (or created), the database can be too.
    static var isAvailable: Bool {
        let fileManager = FileManager.default
        guard let directory = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return true
        }
        let marker = directory.appending(path: ".openmic-unlocked")
        if fileManager.fileExists(atPath: marker.path) {
            return (try? Data(contentsOf: marker)) != nil
        }
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            try Data("ok".utf8).write(to: marker, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            return false
        }
    }
}
