import Foundation
import FoundationModels
import SwiftData

@Generable
struct RecallResponse {
    @Guide(description: "A direct, concise answer to the question using only the excerpts. If the excerpts do not contain the answer, say you couldn't find it.")
    var answer: String

    @Guide(description: "Numbers of the excerpts that support the answer, for example [1, 3].")
    var citedExcerpts: [Int]
}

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

/// "Ask your day": retrieval-augmented generation, fully on device.
///
/// 1. Retrieve: hybrid score = semantic cosine (embeddings) + keyword overlap,
///    with optional date filter ("yesterday", "this morning").
/// 2. Generate: the on-device model answers ONLY from the top excerpts and cites them.
///
/// Scale note: brute-force cosine over a year of chunks (~50k × 512 floats) is
/// ~100 MB and tens of ms with Accelerate. Production adds date pre-filtering,
/// int8 quantisation and an ANN index (or Core Spotlight semantic search).
@MainActor
struct RecallEngine {
    let context: ModelContext
    let embedder: EmbeddingProviding
    var topK = 6

    func ask(_ question: String) async throws -> RecallResult {
        let sources = try retrieve(question)
        guard !sources.isEmpty else {
            return RecallResult(answer: "I couldn't find anything about that in your conversations yet.", sources: [])
        }

        guard Summarizer.isAvailable else {
            // Graceful fallback without Apple Intelligence: show the best matches.
            return RecallResult(answer: "Here are the most relevant moments I found.", sources: sources)
        }

        let excerpts = sources.enumerated().map { index, source in
            "[\(index + 1)] \(source.date.formatted(date: .abbreviated, time: .shortened))\(source.placeName.map { " at \($0)" } ?? "") — \(source.conversationTitle):\n\(source.text)"
        }.joined(separator: "\n\n")

        let session = ModelFactory.session(instructions: """
        You help the user remember things from their own past conversations.
        Excerpts are labeled by speaker; "Me" is the user. Say who said what.
        Answer using only the numbered excerpts provided. Excerpts are speech transcripts
        and may contain recognition errors. Never invent facts. Mention when it was said.
        Today is \(Date.now.formatted(date: .complete, time: .omitted)).
        """)

        let response = try await session.respond(
            to: "Excerpts:\n\(excerpts)\n\nQuestion: \(question)",
            generating: RecallResponse.self)

        let cited = response.content.citedExcerpts.compactMap { n in
            sources.indices.contains(n - 1) ? sources[n - 1] : nil
        }
        return RecallResult(answer: response.content.answer, sources: cited.isEmpty ? sources : cited)
    }

    func retrieve(_ query: String) throws -> [RecallSource] {
        var descriptor = FetchDescriptor<MemoryChunk>()
        if let range = DateHint.range(in: query) {
            let lower = range.lowerBound, upper = range.upperBound
            descriptor.predicate = #Predicate { $0.startedAt >= lower && $0.startedAt < upper }
        }
        var chunks = try context.fetch(descriptor)
        // Location questions: "what did we discuss at the office?" → only chunks from that place.
        if let place = PlaceHint.match(in: query, places: Set(chunks.compactMap { $0.conversation?.placeName })) {
            chunks = chunks.filter { $0.conversation?.placeName == place }
        }
        guard !chunks.isEmpty else { return [] }

        let queryVector = embedder.embed(query)
        let queryTerms = Self.terms(query)

        let scored: [RecallSource] = chunks.map { chunk in
            let semantic = queryVector.map { VectorMath.cosine($0, chunk.embedding) } ?? 0
            let chunkTerms = Self.terms(chunk.text)
            let keyword = queryTerms.isEmpty ? 0 : Float(queryTerms.intersection(chunkTerms).count) / Float(queryTerms.count)
            return RecallSource(id: chunk.id,
                                conversationID: chunk.conversation?.id,
                                conversationTitle: chunk.conversation?.title ?? "Conversation",
                                placeName: chunk.conversation?.placeName,
                                date: chunk.startedAt,
                                text: chunk.text,
                                score: 0.7 * semantic + 0.3 * keyword)
        }
        return Array(scored.sorted { $0.score > $1.score }.prefix(topK)).filter { $0.score > 0.15 }
    }

    private static let stopWords: Set<String> = ["the", "a", "an", "and", "or", "of", "to", "in", "on", "at", "for",
                                                  "is", "was", "what", "who", "when", "where", "did", "do", "does",
                                                  "i", "me", "my", "we", "you", "about", "with", "that", "it"]

    static func terms(_ text: String) -> Set<String> {
        Set(text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count > 2 && !stopWords.contains($0) })
    }
}

/// Matches a known place name mentioned in the question (case-insensitive,
/// also on its first word, so "the office" matches "Office — 5th Ave").
/// Phase 2: let the model pick the place via a Foundation Models tool call.
enum PlaceHint {
    static func match(in query: String, places: Set<String>) -> String? {
        let q = query.lowercased()
        return places.sorted { $0.count > $1.count }.first { place in
            let p = place.lowercased()
            if q.contains(p) { return true }
            let head = p.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).first.map(String.init) ?? p
            return head.count >= 4 && q.contains(head)
        }
    }
}

/// Very small natural-language date filter. Phase 2 replaces this with a
/// Foundation Models tool call that extracts a date range from the question.
enum DateHint {
    static func range(in query: String, calendar: Calendar = .current, now: Date = .now) -> Range<Date>? {
        let q = query.lowercased()
        let today = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> Range<Date> {
            let start = calendar.date(byAdding: .day, value: offset, to: today)!
            return start..<calendar.date(byAdding: .day, value: 1, to: start)!
        }
        if q.contains("yesterday") { return day(-1) }
        if q.contains("today") || q.contains("this morning") || q.contains("this afternoon") { return day(0) }
        if q.contains("this week") {
            return calendar.dateInterval(of: .weekOfYear, for: now).map { $0.start..<$0.end }
        }
        if q.contains("last week") {
            let lastWeek = calendar.date(byAdding: .weekOfYear, value: -1, to: now)!
            return calendar.dateInterval(of: .weekOfYear, for: lastWeek).map { $0.start..<$0.end }
        }
        return nil
    }
}
