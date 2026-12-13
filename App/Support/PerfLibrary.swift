#if DEBUG
import Foundation
import OpenMicCore
import SwiftData

/// A large, made-up library for performance tests and Instruments runs (debug builds only).
///
/// - `conversations` short conversations spread over the last `days` days, each with a
///   summary, key points, to-dos, ~40 transcript lines and searchable chunks.
/// - One long conversation (default 60 minutes, ~1,400 lines, 4 speakers) for the
///   "open a long conversation / scroll / edit" paths.
///
/// Vectors are pseudo-random but deterministic (fixed seed), so runs are comparable and
/// no model has to load. Launch the app with `-perfLibrary` to seed an empty store.
@MainActor
enum PerfLibrary {
    static let longTitle = "Perf: 1-hour planning meeting"
    nonisolated static let vectorSize = 384

    struct Seeded {
        let long: Conversation
        let all: [Conversation]
    }

    private static let phrases = [
        "we moved the launch to March and design gets two more sprints",
        "cloud spend is over plan so we need to look at reserved instances",
        "can you send me the onboarding deck before Friday",
        "the vendor contract renews in April and legal wants a review",
        "I'll call the dentist tomorrow to move the cleaning",
        "the new hire starts Monday and needs a laptop and accounts",
        "let's meet at the café near the office after lunch",
        "the budget review slipped because finance is still closing the quarter",
        "remind me to pick up the dry cleaning on the way home",
        "the customer asked for a demo of the export feature next week",
    ]

    @discardableResult
    static func seed(into context: ModelContext, conversations: Int = 300, days: Int = 60,
                     longMinutes: Int = 60, now: Date = .now) -> Seeded {
        var rng = SplitMix64(seed: 42)
        var all: [Conversation] = []
        let today = Calendar.current.startOfDay(for: now)

        for index in 0..<conversations {
            let day = Calendar.current.date(byAdding: .day, value: -(index % days), to: today)!
            let start = day.addingTimeInterval(TimeInterval(8 * 3600 + (index / days) * 1800))
            let conversation = makeConversation(start: start, minutes: 10, lines: 40, speakers: 2,
                                                title: "Perf conversation \(index + 1)", rng: &rng, into: context)
            all.append(conversation)
        }
        let longStart = today.addingTimeInterval(14 * 3600)
        let lineCount = longMinutes * 24          // ~2.5 s per line, like a real meeting
        let long = makeConversation(start: longStart, minutes: longMinutes, lines: lineCount, speakers: 4,
                                    title: longTitle, rng: &rng, into: context)
        all.append(long)
        try? context.save()
        return Seeded(long: long, all: all)
    }

    /// Seeds only when the store is empty (launch argument `-perfLibrary`).
    static func seedIfRequested(into context: ModelContext) {
        guard ProcessInfo.processInfo.arguments.contains("-perfLibrary"),
              ((try? context.fetchCount(FetchDescriptor<Conversation>())) ?? 0) == 0 else { return }
        seed(into: context)
    }

    private static func makeConversation(start: Date, minutes: Int, lines: Int, speakers: Int, title: String,
                                         rng: inout SplitMix64, into context: ModelContext) -> Conversation {
        let conversation = Conversation(startedAt: start)
        conversation.endedAt = start.addingTimeInterval(TimeInterval(minutes * 60))
        conversation.title = title
        conversation.summary = "We talked about the launch, the budget and next steps. " + phrases[Int(rng.next() % 10)]
        conversation.keyPoints = ["Launch moved", "Budget over plan", "Contract review"]
        conversation.topics = ["work", "budget"]
        conversation.speakerNames = ["1": "Me", "2": "Maya"]
        conversation.placeName = "Office"
        conversation.latitude = 37.79
        conversation.longitude = -122.40
        conversation.status = .summarized
        context.insert(conversation)

        let step = conversation.duration / Double(lines)
        var segments: [TranscriptSegment] = []
        segments.reserveCapacity(lines)
        for line in 0..<lines {
            // Speakers take turns in runs of 1-6 lines, like real talk.
            let speaker = "\(Int(rng.next() % UInt64(speakers)) + 1)"
            let segment = TranscriptSegment(startedAt: start.addingTimeInterval(step * Double(line)),
                                            endedAt: start.addingTimeInterval(step * Double(line + 1) - 0.2),
                                            text: phrases[Int(rng.next() % 10)].capitalizedFirst + ".",
                                            speakerKey: speaker)
            segment.conversation = conversation
            context.insert(segment)
            segments.append(segment)
        }
        conversation.taskItems = (0..<3).map { item in
            TaskItem(task: "Follow up on item \(item + 1)", owner: item == 0 ? "Me" : "Maya",
                     sourceIDs: [segments[min(item * 5, segments.count - 1)].id])
        }
        for chunk in Chunker.chunks(from: segments.map { TranscriptLine(id: $0.id, start: $0.startedAt, text: $0.text,
                                                                       speakerKey: $0.speakerKey) },
                                    speakerName: conversation.speakerName(for:)) {
            let memory = MemoryChunk(startedAt: chunk.start, text: chunk.text,
                                     embedding: randomVector(&rng), embeddingModel: "perf.random.v1")
            memory.conversation = conversation
            context.insert(memory)
        }
        return conversation
    }

    private static func randomVector(_ rng: inout SplitMix64) -> [Float] {
        VectorMath.normalized((0..<vectorSize).map { _ in Double(rng.next() % 2000) / 1000 - 1 }) ?? []
    }
}

/// Small, fast, deterministic random numbers (public-domain SplitMix64).
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
#endif
