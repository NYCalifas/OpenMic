import Foundation
import OpenMicCore
import SwiftData

struct RecallSource: Identifiable, Hashable, Sendable {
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
    /// The answer cites these sources. False = they're only the closest matches
    /// (nothing was answered from them), shown under "Closest matches".
    var isCited = true
    /// Set when the question was answered as a follow-up: what it continued ("next meeting").
    var followUpTopic: String?
    /// The text that was searched (the standalone question for a follow-up).
    var query = ""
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
        let history = Self.trimmed(history)
        let (query, topic) = await resolve(question, history: history)
        let found = try await searchOffMain(query)
        let scope = found.scope, facts = found.facts
        var sources = found.sources
        if topic != nil, let carried = history.last?.sources, !carried.isEmpty {
            // Keep the moments the last answer used, so "What day?" still sees that meeting.
            let carriedIDs = Set(carried.map(\.id))
            sources = Array((carried.prefix(2) + sources.filter { !carriedIDs.contains($0.id) }).prefix(ranker.topK))
        }
        func result(_ answer: String, _ sources: [RecallSource], isCited: Bool = true) -> RecallResult {
            RecallResult(answer: answer, sources: sources, scope: scope, isCited: isCited, followUpTopic: topic, query: query)
        }
        guard answerer.isAvailable else {
            let answer = sources.isEmpty ? "I couldn't find anything about that in your conversations yet."
                                         : "Here are the most relevant moments I found."
            return result(answer, sources, isCited: false)
        }
        // Even with no matching passages, lookups (to-dos, counts) may answer it.
        guard !sources.isEmpty || !facts.isEmpty else {
            return result("I couldn't find anything about that in your conversations yet.", [])
        }
        let excerpts = sources.enumerated().map { index, source in
            RecallExcerpt(number: index + 1, date: source.date, placeName: source.placeName,
                          conversationTitle: source.conversationTitle, text: source.text)
        }
        // A follow-up is answered as its full question, with the short one kept for tone.
        let asked = query == question ? question : "\(question) (meaning: \(query))"
        do {
            let (raw, cited) = try await answerer.answer(question: asked, excerpts: excerpts, facts: facts,
                                                         history: history)
            let answer = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let citedSources = cited.compactMap { sources.indices.contains($0 - 1) ? sources[$0 - 1] : nil }
            guard !answer.isEmpty else {
                return result(Self.notAnswered, sources, isCited: false)
            }
            // No citations: the passages didn't answer it. Show them as closest matches, not sources.
            return result(answer, citedSources.isEmpty ? sources : citedSources,
                          isCited: !citedSources.isEmpty || sources.isEmpty)
        } catch {
            // Retrieval still worked: show the matches rather than an error.
            let answer = sources.isEmpty ? "I couldn't find anything about that in your conversations yet."
                                         : "I couldn't write an answer just now. These are the closest moments I found."
            return result(answer, sources, isCited: false)
        }
    }

    /// What to search for, and the topic a follow-up continues (nil for a new question).
    /// The model rewrites the follow-up as a standalone question; if it can't, the previous
    /// question is put in front of it so the search still finds the same moments.
    func resolve(_ question: String, history: [RecallTurn]) async -> (query: String, topic: String?) {
        guard let last = history.last, FollowUp.isFollowUp(question) else { return (question, nil) }
        let previous = last.query ?? last.question
        if answerer.isAvailable, let rewrite = await answerer.rewrite(followUp: question, history: history) {
            let standalone = rewrite.question.trimmingCharacters(in: .whitespacesAndNewlines)
            let topic = rewrite.topic.trimmingCharacters(in: .whitespacesAndNewlines)
            if !standalone.isEmpty {
                return (standalone, topic.isEmpty ? FollowUp.topic(of: previous) : topic)
            }
        }
        return (previous + " " + question, FollowUp.topic(of: previous))
    }

    /// The last 3 turns, with long answers cut, so the prompt fits the on-device model's
    /// context (4K tokens on iPhone 15 Pro). Each turn keeps its searched query and sources.
    static func trimmed(_ history: [RecallTurn]) -> [RecallTurn] {
        let kept = FollowUp.trimmedHistory(history.map { ($0.question, $0.answer) })
        return zip(history.suffix(kept.count), kept).map { turn, short in
            RecallTurn(question: turn.question, answer: short.answer, query: turn.query, sources: turn.sources)
        }
    }

    static let notAnswered = "I couldn't answer that from your conversations. These are the closest moments I found."

    /// The search and the lookups run on their own database connection, off the main thread.
    /// Scoring every stored passage took 250-350 ms on a 300-conversation library (iPhone 15 Pro
    /// simulator, 2026-12-13), which froze the Ask screen while it ran.
    private func searchOffMain(_ query: String) async throws
        -> (sources: [RecallSource], scope: String, facts: [ConversationFact]) {
        if context.hasChanges { try? context.save() }      // search what's on screen right now
        let container = context.container, embedder = embedder, ranker = ranker, flags = flags, now = now()
        return try await Task.detached(priority: .userInitiated) {
            let background = ModelContext(container)
            let (sources, scope) = try Self.search(query, in: background, embedder: embedder, ranker: ranker,
                                                   flags: flags, now: now)
            let facts = (try? Self.facts(in: background)) ?? []
            return (sources, scope, facts)
        }.value
    }

    /// Ranked passages plus a human description of what was searched.
    func retrieve(_ query: String) throws -> (sources: [RecallSource], scope: String) {
        try Self.search(query, in: context, embedder: embedder, ranker: ranker, flags: flags, now: now())
    }

    nonisolated static func search(_ query: String, in context: ModelContext, embedder: EmbeddingProviding,
                                   ranker: HybridRanker, flags: [FlaggedMoment], now: Date)
        throws -> (sources: [RecallSource], scope: String) {
        var descriptor = FetchDescriptor<MemoryChunk>()
        let dateMatch = DateHint.match(in: query, now: now)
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
        let people = PersonHint.matches(in: query, names: names)
        if !people.isEmpty {
            // Everyone named ("Juan and Peter's meeting"); if no conversation has them all, anyone named.
            let withAll = chunks.filter { chunk in
                let present = Set(chunk.conversation?.speakerNames.values.map { $0 } ?? [])
                return people.allSatisfy(present.contains)
            }
            let withAny = chunks.filter { chunk in
                people.contains { chunk.conversation?.speakerNames.values.contains($0) == true }
            }
            if !withAll.isEmpty {
                chunks = withAll
                filters.append("with " + ListFormatter.localizedString(byJoining: people))
            } else if !withAny.isEmpty {
                chunks = withAny
                filters.append("with " + ListFormatter.localizedString(byJoining: people).replacingOccurrences(of: " and ", with: " or "))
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

        func source(_ chunk: MemoryChunk, score: Float) -> RecallSource {
            RecallSource(id: chunk.id,
                         conversationID: chunk.conversation?.id,
                         conversationTitle: chunk.conversation?.title ?? "Conversation",
                         placeName: chunk.conversation?.placeName,
                         date: chunk.startedAt,
                         text: chunk.text,
                         score: score)
        }
        var sources: [RecallSource] = ranked.compactMap { scored in byID[scored.id].map { source($0, score: scored.score) } }
        var scopeText = scope
        // "What were the outcomes…": lead with the summaries (decisions, key points, to-dos)
        // of the conversations it's about, which word matching on the transcript misses.
        if OutcomeHint.matches(query) {
            var conversationIDs: [UUID] = []
            for id in sources.compactMap(\.conversationID) + chunks.compactMap({ $0.conversation?.id })
            where !conversationIDs.contains(id) { conversationIDs.append(id) }
            let summaries = conversationIDs.prefix(2).compactMap { id in
                chunks.first { $0.conversation?.id == id && $0.kindRaw == MemoryChunk.Kind.summary.rawValue }
            }
            let summaryIDs = Set(summaries.map(\.id))
            sources = summaries.map { source($0, score: 1) } + sources.filter { !summaryIDs.contains($0.id) }
            sources = Array(sources.prefix(ranker.topK))
            if summaries.isEmpty, !conversationIDs.isEmpty {
                scopeText += " · not summarized yet"
            }
        }
        return (sources, scopeText)
    }

    /// Snapshot for the lookup tools: every stored conversation, including archived summaries.
    func facts() throws -> [ConversationFact] { try Self.facts(in: context) }

    nonisolated static func facts(in context: ModelContext) throws -> [ConversationFact] {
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
