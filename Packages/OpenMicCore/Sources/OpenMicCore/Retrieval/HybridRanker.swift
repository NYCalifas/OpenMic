/// Ranks candidate chunks by a blend of semantic similarity and keyword overlap.
/// Keyword overlap rescues names, numbers and rare words that small embedding
/// models miss; semantics rescues paraphrases.
public struct HybridRanker: Sendable {
    public struct Candidate<ID: Hashable & Sendable>: Sendable {
        public let id: ID
        public let text: String
        public let embedding: [Float]
        public init(id: ID, text: String, embedding: [Float]) {
            self.id = id; self.text = text; self.embedding = embedding
        }
    }

    public struct Scored<ID: Hashable & Sendable>: Sendable, Equatable {
        public let id: ID
        public let score: Float
    }

    public var semanticWeight: Float
    public var minimumScore: Float
    public var topK: Int

    public init(semanticWeight: Float = 0.7, minimumScore: Float = 0.15, topK: Int = 6) {
        self.semanticWeight = semanticWeight
        self.minimumScore = minimumScore
        self.topK = topK
    }

    public func rank<ID>(query: String, queryEmbedding: [Float]?, candidates: [Candidate<ID>]) -> [Scored<ID>] {
        let queryTerms = Self.terms(query)
        let scored = candidates.map { candidate -> Scored<ID> in
            let keyword: Float = queryTerms.isEmpty ? 0
                : Float(queryTerms.intersection(Self.terms(candidate.text)).count) / Float(queryTerms.count)
            // Keyword-only when either side has no usable vector (embedding model
            // unavailable, or a chunk stored before it was), so such chunks still rank.
            let comparable = queryEmbedding.map { !$0.isEmpty && $0.count == candidate.embedding.count } ?? false
            let semantic = comparable ? VectorMath.dot(queryEmbedding ?? [], candidate.embedding) : 0
            let weight = comparable ? semanticWeight : 0
            return Scored(id: candidate.id, score: weight * semantic + (1 - weight) * keyword)
        }
        return Array(scored.filter { $0.score >= minimumScore }
            .sorted { $0.score > $1.score }
            .prefix(topK))
    }

    static let stopWords: Set<String> = [
        "the", "and", "for", "was", "what", "who", "when", "where", "did", "does", "you", "about",
        "with", "that", "this", "are", "were", "have", "has", "from", "our", "your", "my", "we",
        "discuss", "discussed", "said", "say", "tell", "week", "today", "yesterday"
    ]

    public static func terms(_ text: String) -> Set<String> {
        var result = Set<String>()
        var current = ""
        for scalar in text.lowercased().unicodeScalars {
            if scalar.properties.isAlphabetic || ("0"..."9").contains(Character(scalar)) {
                current.unicodeScalars.append(scalar)
            } else {
                if current.count > 2, !stopWords.contains(current) { result.insert(current) }
                current = ""
            }
        }
        if current.count > 2, !stopWords.contains(current) { result.insert(current) }
        return result
    }
}
