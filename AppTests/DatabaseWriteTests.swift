import Darwin
import Foundation
import SwiftData
import Testing
@testable import OpenMic

/// Loading a list must not write to disk. Build 202612171307 wrote 17 GB in under a day on an
/// iPhone Duo (MetricKit, 2026-12-23), 98% of it while screens fetched from the database.
@MainActor
@Suite("Database writes", .serialized)
final class DatabaseWriteTests {
    private let storeURL = FileManager.default.temporaryDirectory.appendingPathComponent("writes-\(UUID().uuidString).store")

    deinit {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: storeURL.path + suffix) }
        let name = storeURL.deletingPathExtension().lastPathComponent
        try? FileManager.default.removeItem(at: storeURL.deletingLastPathComponent().appendingPathComponent(".\(name)_SUPPORT"))
    }

    private func open() throws -> ModelContainer {
        let schema = Schema(Persistence.models)
        return try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: storeURL))
    }

    @Test func loadingListsWritesNothing() throws {
        do {
            let seeding = try open()          // keep the container alive while seeding
            PerfLibrary.seed(into: seeding.mainContext, conversations: 600)
        }
        let newestFirst = [SortDescriptor(\Conversation.startedAt, order: .reverse)]
        let lists: [(String, FetchDescriptor<Conversation>)] = [
            ("sorted", FetchDescriptor(sortBy: newestFirst)),
            ("places", FetchDescriptor(predicate: #Predicate { $0.latitude != nil }, sortBy: newestFirst)),
            ("unsorted", FetchDescriptor())
        ]
        for (name, descriptor) in lists {
            let container = try open()
            let context = ModelContext(container)
            _ = try context.fetchCount(FetchDescriptor<Conversation>())      // open the file first
            let before = Self.bytesWritten()
            for _ in 0..<10 { #expect(try context.fetch(descriptor).count == 601) }
            let perLoad = Double(Self.bytesWritten() - before) / 10 / 1024
            print(String(format: "WRITES %@: %.0f KB per load", name, perLoad))
            #expect(perLoad < 16, "\(name) list writes to disk every time it loads")
        }
    }

    /// Bytes this process has asked the file system to write.
    private static func bytesWritten() -> UInt64 {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return status == 0 ? info.ri_logical_writes : 0
    }
}

@_silgen_name("proc_pid_rusage")
private func proc_pid_rusage(_ pid: Int32, _ flavor: Int32, _ buffer: UnsafeMutablePointer<rusage_info_t?>) -> Int32
