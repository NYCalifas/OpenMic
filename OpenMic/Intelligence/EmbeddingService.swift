import Foundation
import NaturalLanguage

/// On-device text embeddings for semantic recall.
///
/// Prototype: Apple's built-in `NLEmbedding.sentenceEmbedding` (no download, no cost),
/// averaged over sentences and L2-normalised so cosine similarity = dot product.
///
/// Upgrade path (Phase 2), behind the same protocol:
/// - A small Core ML sentence-embedding model (e.g. a MiniLM / E5-small conversion) for
///   higher retrieval quality and more languages.
/// - Core Spotlight semantic search / the Foundation Models Spotlight search tool for
///   OS-managed indexing.
protocol EmbeddingProviding {
    var modelID: String { get }
    func embed(_ text: String) -> [Float]?
}

final class AppleSentenceEmbedding: EmbeddingProviding {
    let modelID: String
    private let embedding: NLEmbedding?
    private let language: NLLanguage

    init(language: NLLanguage = .english) {
        self.language = language
        self.embedding = NLEmbedding.sentenceEmbedding(for: language)
        self.modelID = "apple.sentence.\(language.rawValue).r\(embedding?.revision ?? 0)"
    }

    func embed(_ text: String) -> [Float]? {
        guard let embedding else { return nil }
        let sentences = Self.sentences(in: text)
        var sum = [Double](repeating: 0, count: embedding.dimension)
        var count = 0
        for sentence in sentences {
            guard let v = embedding.vector(for: sentence) else { continue }
            for i in 0..<min(v.count, sum.count) { sum[i] += v[i] }
            count += 1
        }
        guard count > 0 else { return nil }
        let norm = sqrt(sum.reduce(0) { $0 + $1 * $1 })
        guard norm > 0 else { return nil }
        return sum.map { Float($0 / norm) }
    }

    static func sentences(in text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var result: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let s = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty { result.append(s) }
            return true
        }
        return result.isEmpty ? [text] : result
    }
}

enum VectorMath {
    /// Vectors are pre-normalised, so the dot product is the cosine similarity.
    static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0
        for i in 0..<a.count { dot += a[i] * b[i] }
        return dot
    }
}

/// Splits a conversation into overlapping ~180-word windows for retrieval.
enum Chunker {
    static func chunks(from segments: [TranscriptSegment],
                       speakerName: (String) -> String = { "Speaker \($0)" },
                       targetWords: Int = 180,
                       overlapWords: Int = 30) -> [(start: Date, text: String)] {
        var words: [(word: String, time: Date)] = []
        var lastKey: String?
        for segment in segments {
            // Keep "who said it" inside the retrieval text: "Maya: we moved the launch…"
            if let key = segment.speakerKey, key != lastKey {
                words.append((speakerName(key) + ":", segment.startedAt))
                lastKey = key
            }
            for word in segment.text.split(separator: " ") { words.append((String(word), segment.startedAt)) }
        }
        guard !words.isEmpty else { return [] }

        var result: [(Date, String)] = []
        var index = 0
        while index < words.count {
            let end = min(index + targetWords, words.count)
            let slice = words[index..<end]
            result.append((slice.first!.time, slice.map { $0.word }.joined(separator: " ")))
            if end == words.count { break }
            index = end - overlapWords
        }
        return result
    }
}
