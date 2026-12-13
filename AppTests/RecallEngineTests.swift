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
        let results = try engine().retrieve("When is the launch?").sources
        #expect(results.first?.conversationTitle == "Launch")
    }

    @Test func dateHintFilters() throws {
        add("budget review with Maya", at: now.addingTimeInterval(-86_400), title: "Yesterday")
        add("budget review with Maya", at: now.addingTimeInterval(-10 * 86_400), title: "Old")
        let results = try engine().retrieve("What did we say about the budget yesterday?").sources
        #expect(results.map(\.conversationTitle) == ["Yesterday"])
    }

    @Test func placeHintFilters() throws {
        add("contract budget talk", at: now.addingTimeInterval(-3_600), place: "Office", title: "At office")
        add("contract budget talk", at: now.addingTimeInterval(-3_600), place: "Home", title: "At home")
        let results = try engine().retrieve("contract discussion at the office").sources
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

    @Test func followUpKeepsTheTopic() async throws {
        add("Juan: I'll set up the next meeting for Thursday at ten", at: now.addingTimeInterval(-3_600), title: "Budget review")
        add("Dentist moved my cleaning to Monday", at: now.addingTimeInterval(-7_200), title: "Dentist")
        let earlier = RecallTurn(question: "Who set up the next meeting?", answer: "Juan set it up.")
        let result = try await engine().ask("What day?", history: [earlier])
        #expect(result.followUpTopic == "next meeting")
        #expect(result.query == "Who set up the next meeting? What day?")
        #expect(result.sources.first?.conversationTitle == "Budget review")
    }

    @Test func followUpUsesTheModelRewrite() async throws {
        add("Juan: I'll set up the next meeting for Thursday at ten", at: now.addingTimeInterval(-3_600), title: "Budget review")
        var answerer = FakeAnswerer()
        answerer.rewriteTo = FollowUpRewrite(question: "What day is the next meeting Juan set up?", topic: "Juan's next meeting")
        let earlier = RecallTurn(question: "Who set up the next meeting?", answer: "Juan set it up.")
        let result = try await engine(answerer: answerer).ask("What day?", history: [earlier])
        #expect(result.query == "What day is the next meeting Juan set up?")
        #expect(result.followUpTopic == "Juan's next meeting")
    }

    @Test func followUpCarriesTheLastAnswersSources() async throws {
        add("Juan: I'll set up the next meeting for Thursday at ten", at: now.addingTimeInterval(-3_600), title: "Budget review")
        add("Dentist moved my cleaning to Monday", at: now.addingTimeInterval(-7_200), title: "Dentist")
        let cited = try engine().retrieve("next meeting").sources.filter { $0.conversationTitle == "Budget review" }
        var answerer = FakeAnswerer()
        answerer.rewriteTo = FollowUpRewrite(question: "What day is the dentist cleaning?", topic: "dentist")
        let earlier = RecallTurn(question: "Who set up the next meeting?", answer: "Juan.", sources: cited)
        let result = try await engine(answerer: answerer).ask("What day?", history: [earlier])
        #expect(result.sources.first?.conversationTitle == "Budget review")
    }

    @Test func newQuestionIsNotAFollowUp() async throws {
        add("Dentist moved my cleaning to Monday", at: now.addingTimeInterval(-7_200), title: "Dentist")
        let earlier = RecallTurn(question: "Who set up the next meeting?", answer: "Juan set it up.")
        let result = try await engine().ask("When is my dentist cleaning?", history: [earlier])
        #expect(result.followUpTopic == nil)
        #expect(result.query == "When is my dentist cleaning?")
    }

    @Test func historyIsTrimmedForTheSmallContext() {
        let long = String(repeating: "word ", count: 400)
        let turns = (1...5).map { RecallTurn(question: "Q\($0)", answer: long, query: "q\($0)") }
        let kept = RecallEngine.trimmed(turns)
        #expect(kept.count <= 3)
        #expect(kept.last?.query == "q5")
        #expect(kept.allSatisfy { $0.answer.count <= 401 })
    }

    @Test func flagQuestionsSearchOnlyFlaggedMoments() throws {
        add("budget numbers due Wednesday", at: now.addingTimeInterval(-3_600), title: "Flagged")
        add("budget numbers for marketing", at: now.addingTimeInterval(-7_200), title: "Other")
        var flagged = engine()
        flagged.flags = [FlaggedMoment(at: now.addingTimeInterval(-3_590))]
        let (sources, scope) = try flagged.retrieve("What did I flag about the budget?")
        #expect(sources.map(\.conversationTitle) == ["Flagged"])
        #expect(scope.hasSuffix("· flagged"))
    }

    @Test func personFilterAndScope() throws {
        add("budget review", at: now.addingTimeInterval(-3_600), title: "With Maya")
        add("budget review", at: now.addingTimeInterval(-3_600), title: "With Daniel")
        let conversations = try container.mainContext.fetch(FetchDescriptor<Conversation>())
        conversations.first { $0.title == "With Maya" }?.speakerNames = ["2": "Maya"]
        conversations.first { $0.title == "With Daniel" }?.speakerNames = ["2": "Daniel"]
        let (sources, scope) = try engine().retrieve("What did Maya say about the budget?")
        #expect(sources.map(\.conversationTitle) == ["With Maya"])
        #expect(scope == "Searched 1 conversation · with Maya")
    }

    @Test func followUpReusesPreviousQuestion() async throws {
        add("Maya: the launch moved to Friday", at: now.addingTimeInterval(-3_600), title: "Launch")
        let answerer = FakeAnswerer()
        let result = try await engine(answerer: answerer).ask("and why?", history: [RecallTurn(question: "When is the launch?", answer: "Friday")])
        #expect(result.sources.first?.conversationTitle == "Launch")
    }

    // MARK: Harvey 2026-12-08: "What were the outcomes from Juan and Peter's meeting?"

    @Test func outcomeQuestionsLeadWithTheSummaryOfTheMeetingWithEveryoneNamed() throws {
        add("Juan: we also talked about the weather", at: now.addingTimeInterval(-3_600), title: "Check-in")
        add("Peter: feedback points from all the users", at: now.addingTimeInterval(-7_200), title: "Peter only")
        let context = container.mainContext
        let conversations = try context.fetch(FetchDescriptor<Conversation>())
        let meeting = try #require(conversations.first { $0.title == "Check-in" })
        meeting.speakerNames = ["1": "Juan", "2": "Peter"]
        conversations.first { $0.title == "Peter only" }?.speakerNames = ["2": "Peter"]
        let summary = MemoryChunk(startedAt: meeting.startedAt, text: "Summary of \"Check-in\": Juan will send the survey by Friday.",
                                  embedding: [], embeddingModel: "", kind: .summary)
        summary.conversation = meeting
        context.insert(summary)
        try context.save()

        let (sources, scope) = try engine().retrieve("What were the outcomes from Juan and Peter's meeting?")
        #expect(scope == "Searched 1 conversation · with Juan and Peter")
        #expect(sources.first?.text.hasPrefix("Summary of") == true)
        #expect(Set(sources.map(\.conversationTitle)) == ["Check-in"])
    }

    @Test func outcomeQuestionWithoutASummarySaysSo() throws {
        add("Juan: we also talked about the weather", at: now.addingTimeInterval(-3_600), title: "Check-in")
        try container.mainContext.fetch(FetchDescriptor<Conversation>()).first?.speakerNames = ["1": "Juan"]
        let (_, scope) = try engine().retrieve("What were the outcomes with Juan?")
        #expect(scope.hasSuffix("· not summarized yet"))
    }

    @Test func uncitedAnswerShowsClosestMatches() async throws {
        add("Maya: the launch moved to Friday", at: now.addingTimeInterval(-3_600), title: "Launch")
        let result = try await engine(answerer: FakeAnswerer(reply: ("I couldn't find that in your conversations.", []))).ask("launch?")
        #expect(!result.isCited)
        #expect(result.sources.count == 1)
    }

    @Test func emptyAnswerIsNeverShownBlank() async throws {
        add("Maya: the launch moved to Friday", at: now.addingTimeInterval(-3_600), title: "Launch")
        let result = try await engine(answerer: FakeAnswerer(reply: ("  ", [1]))).ask("launch?")
        #expect(result.answer == RecallEngine.notAnswered)
        #expect(!result.isCited)
    }

    /// Ask must not freeze the screen: the search (embedding the question and scoring every
    /// passage) runs off the main thread.
    @Test func searchRunsOffTheMainThread() async throws {
        add("Maya: the launch moved to Friday", at: now.addingTimeInterval(-3_600), title: "Launch")
        let probe = MainThreadProbe()
        let engine = RecallEngine(context: container.mainContext, embedder: probe, answerer: FakeAnswerer(), now: { now })
        let result = try await engine.ask("launch date?")
        #expect(result.sources.count == 1)
        #expect(probe.calls > 0)
        #expect(probe.callsOnMain == 0)
    }
}

/// Records whether the question was embedded on the main thread.
final class MainThreadProbe: EmbeddingProviding, @unchecked Sendable {
    let modelID = FakeEmbedder().modelID
    private let lock = NSLock()
    private var counts = (all: 0, main: 0)
    var calls: Int { lock.withLock { counts.all } }
    var callsOnMain: Int { lock.withLock { counts.main } }
    func embed(_ text: String) -> [Float]? {
        let onMain = Thread.isMainThread
        lock.withLock { counts.all += 1; if onMain { counts.main += 1 } }
        return FakeEmbedder().embed(text)
    }
}
