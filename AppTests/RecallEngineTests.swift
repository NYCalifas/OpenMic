import Foundation
import OpenMicCore
import SwiftData
import Testing
@testable import OpenMic

@MainActor
@Suite("RecallEngine")
struct RecallEngineTests {
    let container = Persistence.inMemory()
    let embedder = FakeEmbedder()
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func add(_ text: String, at date: Date, place: String? = nil, title: String = "Chat") {
        let context = container.mainContext
        let conversation = Conversation(startedAt: date)
        conversation.title = title
        conversation.placeName = place
        context.insert(conversation)
        let chunk = MemoryChunk(startedAt: date, text: text, embedding: embedder.embed(text) ?? [], embeddingModel: embedder.modelID)
        chunk.conversation = conversation
        context.insert(chunk)
        try? context.save()
    }

    func engine(answerer: FakeAnswerer = FakeAnswerer()) -> RecallEngine {
        RecallEngine(context: container.mainContext, embedder: embedder, answerer: answerer, now: { now })
    }

    @Test func findsRelevantChunk() throws {
        add("Maya: the launch moved to Friday", at: now.addingTimeInterval(-3_600), title: "Launch")
        add("lunch at the dentist", at: now.addingTimeInterval(-7_200), title: "Errands")
        let results = try engine().retrieve("When is the launch?")
        #expect(results.first?.conversationTitle == "Launch")
    }

    @Test func dateHintFilters() throws {
        add("budget review with Maya", at: now.addingTimeInterval(-86_400), title: "Yesterday")
        add("budget review with Maya", at: now.addingTimeInterval(-10 * 86_400), title: "Old")
        let results = try engine().retrieve("What did we say about the budget yesterday?")
        #expect(results.map(\.conversationTitle) == ["Yesterday"])
    }

    @Test func placeHintFilters() throws {
        add("contract budget talk", at: now.addingTimeInterval(-3_600), place: "Office", title: "At office")
        add("contract budget talk", at: now.addingTimeInterval(-3_600), place: "Home", title: "At home")
        let results = try engine().retrieve("contract discussion at the office")
        #expect(results.map(\.conversationTitle) == ["At office"])
    }

    @Test func answersWithCitations() async throws {
        add("Maya: the launch moved to Friday", at: now.addingTimeInterval(-3_600), title: "Launch")
        let result = try await engine().ask("launch date?")
        #expect(result.answer == "Found 1")
        #expect(result.sources.count == 1)
    }

    @Test func fallsBackWithoutModel() async throws {
        add("Maya: the launch moved to Friday", at: now.addingTimeInterval(-3_600))
        let result = try await engine(answerer: FakeAnswerer(isAvailable: false)).ask("launch")
        #expect(result.answer.contains("most relevant"))
        #expect(!result.sources.isEmpty)
    }

    @Test func emptyStoreSaysNothingFound() async throws {
        let result = try await engine().ask("anything about the launch?")
        #expect(result.sources.isEmpty)
        #expect(result.answer.contains("couldn't find"))
    }
}
