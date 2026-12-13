import Darwin
import Foundation
import OpenMicCore
import SwiftData
import Testing
@testable import OpenMic

/// Speed and memory budgets on a big library: 300 conversations plus one 1-hour
/// conversation (~1,400 lines), stored on disk and re-opened so SwiftData has to
/// load from the file the way the app does.
///
/// Each test prints a `PERF` line (median time, memory growth) so runs can be compared,
/// and fails when a budget is exceeded. Budgets are for the iPhone 15 Pro simulator on
/// a Mac; a real iPhone is slower, so they are set well below one 120 Hz frame (8 ms)
/// for anything that runs on a tap, and below 100 ms for anything that opens a screen.
@MainActor
@Suite("Performance budgets", .serialized)
final class PerformanceBudgetTests {
    /// Re-opened store with the perf library in it. Kept alive for the whole test.
    private let container: ModelContainer
    private let context: ModelContext
    private let storeURL: URL

    init() throws {
        storeURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("perf-\(UUID().uuidString).store")
        let schema = Schema(Persistence.models)
        do {
            let seeding = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: storeURL))
            PerfLibrary.seed(into: seeding.mainContext)
        }
        // A fresh container: nothing is cached in memory, like opening the app.
        container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: storeURL))
        context = container.mainContext
    }

    deinit {
        // Remove the test database and its journal files (~5 MB per test).
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: storeURL.path + suffix)
        }
        // SwiftData's hidden folder for external storage: ".<name>_SUPPORT".
        let name = storeURL.deletingPathExtension().lastPathComponent
        try? FileManager.default.removeItem(at: storeURL.deletingLastPathComponent().appendingPathComponent(".\(name)_SUPPORT"))
    }

    private func longConversation() throws -> Conversation {
        let title = PerfLibrary.longTitle
        return try #require(try context.fetch(FetchDescriptor<Conversation>(predicate: #Predicate { $0.title == title })).first)
    }

    // MARK: Conversation screen

    /// Opening the 1-hour conversation: order lines, find speakers and pauses, build paragraphs.
    @Test func openLongConversation() throws {
        let long = try longConversation()
        let result = Perf.measure("open 1-hour conversation", runs: 5) {
            _ = TranscriptSnapshot(conversation: long, gaps: [])
        }
        #expect(long.segments.count >= 1_400)
        #expect(result.medianMS < PerfBudget.openConversationMS)
        #expect(result.memoryMB < PerfBudget.openConversationMemoryMB)
    }

    /// A tap, highlight or playback step on the open 1-hour conversation re-renders the
    /// screen. It must reuse the transcript snapshot, not rebuild it.
    @Test func tapInLongConversation() throws {
        let long = try longConversation()
        let cache = TranscriptCache()
        cache.refresh(conversation: long, gaps: [])
        let result = Perf.measure("tap in 1-hour conversation", runs: 20) {
            cache.refresh(conversation: long, gaps: [])
        }
        #expect(cache.builds == 1)
        #expect(result.medianMS < PerfBudget.tapMS)
    }

    // MARK: Lists

    /// Library tab: every conversation, newest first, grouped by day.
    @Test func libraryList() throws {
        let result = Perf.measure("library list (301 conversations)", runs: 5) {
            let all = (try? context.fetch(FetchDescriptor<Conversation>(sortBy: [SortDescriptor(\.startedAt, order: .reverse)]))) ?? []
            let byDay = Dictionary(grouping: all.live) { Calendar.current.startOfDay(for: $0.startedAt) }
            _ = byDay.keys.sorted(by: >).map { day in byDay[day]!.map(\.title) }
        }
        #expect(result.medianMS < PerfBudget.listMS)
    }

    /// Today tab, "My open to-dos" tile: counts across every conversation.
    @Test func todayOpenTodos() throws {
        let result = Perf.measure("today open to-dos", runs: 5) {
            let all = (try? context.fetch(FetchDescriptor<Conversation>())) ?? []
            _ = all.live.reduce(0) { $0 + $1.visibleTasks.filter { $0.isMine && !$0.isDone && !$0.needsReview }.count }
        }
        #expect(result.medianMS < PerfBudget.listMS)
    }

    /// To-dos tab: every to-do from every conversation, filtered and grouped (the first draw).
    @Test func todosList() throws {
        let result = Perf.measure("to-dos list (first draw)", runs: 5) {
            let all = (try? context.fetch(FetchDescriptor<Conversation>(sortBy: [SortDescriptor(\.startedAt, order: .reverse)]))) ?? []
            let entries = TaskEntry.all(in: all.live)
            _ = TaskBoard.groups(TaskBoard.filter(entries, list: .mine, tag: nil), by: .date, list: .mine)
        }
        #expect(result.medianMS < PerfBudget.listMS)
    }

    /// A checkmark, toast or background save re-draws the To-dos tab: it must reuse the
    /// to-dos it already read, not decode every conversation's to-dos again.
    @Test func todosRedraw() throws {
        let all = try context.fetch(FetchDescriptor<Conversation>(sortBy: [SortDescriptor(\.startedAt, order: .reverse)])).live
        let cache = DerivedCache<[PersistentIdentifier], [TaskEntry]>()
        _ = cache.value(for: all.modelIDs) { TaskEntry.all(in: all) }
        let result = Perf.measure("to-dos redraw", runs: 20) {
            let entries = cache.value(for: all.modelIDs) { TaskEntry.all(in: all) }
            _ = TaskBoard.groups(TaskBoard.filter(entries, list: .mine, tag: nil), by: .date, list: .mine)
        }
        #expect(cache.builds == 1)
        #expect(result.medianMS < PerfBudget.redrawMS)
    }

    /// Each To-dos row builds its Reassign menu as it scrolls in. The owner choices must come
    /// from a cache: working them out reads every conversation's transcript lines.
    @Test func todosRowMenu() throws {
        let all = try context.fetch(FetchDescriptor<Conversation>()).live
        let people = PeopleStore(defaults: UserDefaults(suiteName: "perf-\(UUID().uuidString)")!)
        let uncached = Perf.measure("to-dos row menu, uncached (before)", runs: 3) {
            _ = people.ownerChoices(for: all)
        }
        let cache = DerivedCache<[PersistentIdentifier], [String]>()
        let cached = Perf.measure("to-dos row menu, cached", runs: 20) {
            _ = cache.value(for: all.modelIDs) { people.ownerChoices(for: all) }
        }
        #expect(cache.builds == 1)
        #expect(cached.medianMS < PerfBudget.redrawMS)
        #expect(cached.medianMS < uncached.medianMS)
    }

    // MARK: Ask

    /// Ask: find the best passages across the whole library. Runs off the main thread in the
    /// app (see RecallEngineTests.searchRunsOffTheMainThread); this is how long the answer waits.
    @Test func askRetrieve() throws {
        let engine = RecallEngine(context: context, embedder: PerfEmbedder(), answerer: FakeAnswerer())
        let result = Perf.measure("ask retrieve", runs: 5) {
            _ = try? engine.retrieve("what did Maya say about the budget")
        }
        #expect(result.medianMS < PerfBudget.askRetrieveMS)
        #expect(result.memoryMB < PerfBudget.askRetrieveMemoryMB)
    }
}

/// Budgets (iPhone 15 Pro simulator on a Mac, about 2-3× faster than the phone).
/// Baseline 2026-12-13: open 1-hour conversation 11-21 ms, Library 23-30 ms, Today to-dos
/// 16-29 ms, Ask 255-353 ms. Tighten them as fixes land; never loosen one to pass.
enum PerfBudget {
    static let tapMS = 2.0
    /// A list re-draw that reuses its cached data (filter, group, sort only).
    static let redrawMS = 5.0
    static let openConversationMS = 60.0
    static let openConversationMemoryMB = 30.0
    static let listMS = 60.0
    static let askRetrieveMS = 400.0
    static let askRetrieveMemoryMB = 80.0
}

/// A fixed 384-number vector, so Ask ranking runs without loading the search model.
struct PerfEmbedder: EmbeddingProviding {
    let modelID = "perf.random.v1"
    func embed(_ text: String) -> [Float]? {
        var rng = SplitMix64(seed: UInt64(truncatingIfNeeded: text.count))
        return VectorMath.normalized((0..<PerfLibrary.vectorSize).map { _ in Double(rng.next() % 2000) / 1000 - 1 })
    }
}

enum Perf {
    struct Result {
        let medianMS: Double
        /// Growth of the app's memory footprint during the first run (what iOS counts toward its limit).
        let memoryMB: Double
    }

    @MainActor
    static func measure(_ name: String, runs: Int, _ work: () -> Void) -> Result {
        let before = footprintMB()
        var times: [Double] = []
        var peak = before
        for _ in 0..<runs {
            let start = ContinuousClock.now
            work()
            let elapsed = ContinuousClock.now - start
            times.append(Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000)
            peak = max(peak, footprintMB())
        }
        let median = times.sorted()[times.count / 2]
        let result = Result(medianMS: median, memoryMB: peak - before)
        print(String(format: "PERF %@: median %.1f ms (first %.1f, max %.1f), memory +%.1f MB",
                     name, median, times.first ?? 0, times.max() ?? 0, result.memoryMB))
        return result
    }

    /// Physical footprint, the number Xcode's memory gauge and iOS's memory limit use.
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}
