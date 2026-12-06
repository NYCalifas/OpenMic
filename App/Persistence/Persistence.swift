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
    @MainActor
    static func makeContainer() -> ModelContainer {
        let schema = Schema(models)
        let log = Logger(subsystem: "app.openmic", category: "persistence")
        let configuration = ModelConfiguration(schema: schema)
        do {
            return try ModelContainer(for: schema, configurations: configuration)
        } catch {
            log.fault("Store failed to open, resetting: \(error.localizedDescription)")
            let url = configuration.url
            let backup = url.deletingPathExtension().appendingPathExtension("corrupt-\(Int(Date.now.timeIntervalSince1970)).store")
            try? FileManager.default.moveItem(at: url, to: backup)
            do {
                return try ModelContainer(for: schema, configurations: configuration)
            } catch {
                log.fault("Falling back to in-memory store: \(error.localizedDescription)")
                return inMemory()
            }
        }
    }

    /// For tests and previews.
    @MainActor
    static func inMemory() -> ModelContainer {
        // swiftlint:disable:next force_try
        try! ModelContainer(for: Schema(models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }
}
