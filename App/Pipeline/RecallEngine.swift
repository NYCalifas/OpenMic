import Foundation
import OpenMicCore
import SwiftData

struct RecallSource: Identifiable, Hashable {
    let id: UUID              // MemoryChunk id
    let conversationID: UUID?
    let conversationTitle: String
    let placeName: String?
    let date: Date
    let text: String
    let score: Float
}

struct RecallResult {
    let answer: String
    let sources: [RecallSource]
    /// e.g. "Searched 42 conversations · last week · with Maya"
    var scope: String = ""
}

/// "Ask your day": retrieval-augmented generation.
///
/// 1. Retrieve: `HybridRanker` (semantic cosine + keyword overlap), pre-filtered by
///    date ("yesterday") and place ("at the office") hints.
/// 2. Generate: the answering model uses ONLY the top excerpts and cites them.
///    Without Apple Intelligence it degrades to showing the best matches.
///
/// Scale note: brute-force cosine over a year of chunks (~50k × 512 floats) is
/// ~100 MB and tens of ms. Phase 2 adds int8 quantisation and an ANN index.
@MainActor
struct RecallEngine {
    let context: ModelContext
    let embedder: EmbeddingProviding
    let answerer: RecallAnswering
    var ranker = HybridRanker()
    /// "Flag this moment" taps, for "what did I flag?" questions.
    var flags: [FlaggedMoment] = []
    var now: () -> Date = { .now }

    func ask(_ question: String, history: [RecallTurn] = []) async throws -> RecallResult {
        let query = FollowUp.retrievalQuery(question, previous: history.last?.question)
        let (sources, scope) = try retrieve(query)
        let facts = (try? self.facts()) ?? []
        guard answerer.isAvailable else {
            let answer = sources.isEmpty ? "I couldn't find anything about that in your conversations yet."
                                         : "Here are the most relevant moments I found."
            return RecallResult(answer: answer, sources: sources, scope: scope)
        }
        // Even with no matching passages, lookups (to-dos, counts) may answer it.
        guard !sources.isEmpty || !facts.isEmpty else {
            return RecallResult(answer: "I couldn't find anything about that in your conversations yet.", sources: [], scope: scope)
        }
        let excerpts = sources.enumerated().map { index, source in
            RecallExcerpt(number: index + 1, date: source.date, placeName: source.placeName,
                          conversationTitle: source.conversationTitle, text: source.text)
        }
        do {
            let (answer, cited) = try await answerer.answer(question: question, excerpts: excerpts, facts: facts,
                                                            history: Array(history.suffix(3)))
            let citedSources = cited.compactMap { sources.indices.contains($0 - 1) ? sources[$0 - 1] : nil }
            return RecallResult(answer: answer, sources: citedSources.isEmpty ? sources : citedSources, scope: scope)
        } catch {
            // Retrieval still worked: show the matches rather than an error.
            let answer = sources.isEmpty ? "I couldn't find anything about that in your conversations yet."
                                         : "Here are the most relevant moments I found."
            return RecallResult(answer: answer, sources: sources, scope: scope)
        }
    }

    /// Ranked passages plus a human description of what was searched.
    func retrieve(_ query: String) throws -> (sources: [RecallSource], scope: String) {
        var descriptor = FetchDescriptor<MemoryChunk>()
        let dateMatch = DateHint.match(in: query, now: now())
        if let range = dateMatch?.range {
            let lower = range.lowerBound, upper = range.upperBound
            descriptor.predicate = #Predicate { $0.startedAt >= lower && $0.startedAt < upper }
        }
        var chunks = try context.fetch(descriptor)
        var filters: [String] = dateMatch.map { [$0.label] } ?? []
        if let place = PlaceHint.match(in: query, places: Set(chunks.compactMap { $0.conversation?.placeName })) {
            chunks = chunks.filter { $0.conversation?.placeName == place }
            filters.append("at \(place)")
        }
        if FlagHint.matches(query), !flags.isEmpty {
            let flaggedChunks = chunks.filter { FlagHint.passage(startingAt: $0.startedAt, isNear: flags) }
            if !flaggedChunks.isEmpty {
                chunks = flaggedChunks
                filters.append("flagged")
            }
        }
        let names = Set(chunks.compactMap { $0.conversation?.speakerNames.values }.joined())
        if let person = PersonHint.match(in: query, names: names) {
            let withPerson = chunks.filter { $0.conversation?.speakerNames.values.contains(person) == true }
            if !withPerson.isEmpty {
                chunks = withPerson
                filters.append("with \(person)")
            }
        }
        let searched = Set(chunks.compactMap { $0.conversation?.id }).count
        let scope = (["Searched \(searched) conversation\(searched == 1 ? "" : "s")"] + filters).joined(separator: " · ")
        guard !chunks.isEmpty else { return ([], scope) }

        let byID = Dictionary(chunks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ranked = ranker.rank(
            query: query,
            queryEmbedding: embedder.embed(query),
            candidates: chunks.map { HybridRanker.Candidate(id: $0.id, text: $0.text, embedding: $0.embedding) })

        let sources: [RecallSource] = ranked.compactMap { scored in
            guard let chunk = byID[scored.id] else { return nil }
            return RecallSource(id: chunk.id,
                                conversationID: chunk.conversation?.id,
                                conversationTitle: chunk.conversation?.title ?? "Conversation",
                                placeName: chunk.conversation?.placeName,
                                date: chunk.startedAt,
                                text: chunk.text,
                                score: scored.score)
        }
        return (sources, scope)
    }

    /// Snapshot for the lookup tools: every stored conversation, including archived summaries.
    func facts() throws -> [ConversationFact] {
        // Only processed conversations, so counts match what Ask searched.
        let summarized = ConversationStatus.summarized.rawValue
        return try context.fetch(FetchDescriptor<Conversation>(predicate: #Predicate { $0.statusRaw == summarized })).map { conversation in
            ConversationFact(title: conversation.title, start: conversation.startedAt, duration: conversation.duration,
                             place: conversation.placeName,
                             people: conversation.speakerNames.values.filter { $0 != "Me" },
                             todos: conversation.visibleTasks.map {
                                 .init(task: $0.task, owner: $0.owner, isDone: $0.isDone, dueDate: $0.dueDate)
                             })
        }
    }
}
