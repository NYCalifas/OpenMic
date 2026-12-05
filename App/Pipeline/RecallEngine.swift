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
    var now: () -> Date = { .now }

    func ask(_ question: String) async throws -> RecallResult {
        let sources = try retrieve(question)
        guard !sources.isEmpty else {
            return RecallResult(answer: "I couldn't find anything about that in your conversations yet.", sources: [])
        }
        guard answerer.isAvailable else {
            return RecallResult(answer: "Here are the most relevant moments I found.", sources: sources)
        }
        let excerpts = sources.enumerated().map { index, source in
            RecallExcerpt(number: index + 1, date: source.date, placeName: source.placeName,
                          conversationTitle: source.conversationTitle, text: source.text)
        }
        do {
            let (answer, cited) = try await answerer.answer(question: question, excerpts: excerpts)
            let citedSources = cited.compactMap { sources.indices.contains($0 - 1) ? sources[$0 - 1] : nil }
            return RecallResult(answer: answer, sources: citedSources.isEmpty ? sources : citedSources)
        } catch {
            // Retrieval still worked: show the matches rather than an error.
            return RecallResult(answer: "Here are the most relevant moments I found.", sources: sources)
        }
    }

    func retrieve(_ query: String) throws -> [RecallSource] {
        var descriptor = FetchDescriptor<MemoryChunk>()
        if let range = DateHint.range(in: query, now: now()) {
            let lower = range.lowerBound, upper = range.upperBound
            descriptor.predicate = #Predicate { $0.startedAt >= lower && $0.startedAt < upper }
        }
        var chunks = try context.fetch(descriptor)
        if let place = PlaceHint.match(in: query, places: Set(chunks.compactMap { $0.conversation?.placeName })) {
            chunks = chunks.filter { $0.conversation?.placeName == place }
        }
        guard !chunks.isEmpty else { return [] }

        let byID = Dictionary(chunks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ranked = ranker.rank(
            query: query,
            queryEmbedding: embedder.embed(query),
            candidates: chunks.map { HybridRanker.Candidate(id: $0.id, text: $0.text, embedding: $0.embedding) })

        return ranked.compactMap { scored in
            guard let chunk = byID[scored.id] else { return nil }
            return RecallSource(id: chunk.id,
                                conversationID: chunk.conversation?.id,
                                conversationTitle: chunk.conversation?.title ?? "Conversation",
                                placeName: chunk.conversation?.placeName,
                                date: chunk.startedAt,
                                text: chunk.text,
                                score: scored.score)
        }
    }
}
