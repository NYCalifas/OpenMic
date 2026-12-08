import Foundation
import NaturalLanguage
import os
import OpenMicCore

/// On-device text embeddings for semantic recall.
///
/// Phase 1: Apple's built-in `NLEmbedding.sentenceEmbedding` (no download, no cost),
/// averaged over sentences and L2-normalised so cosine similarity = dot product.
///
/// Upgrade path (Phase 2), behind the same protocol: a small Core ML sentence model
/// (MiniLM / E5-small) for quality and more languages, or Core Spotlight semantic search.
/// `modelID` is stored with each chunk so a model change triggers re-indexing.
final class AppleSentenceEmbedding: EmbeddingProviding, @unchecked Sendable {
    let modelID: String
    private let embedding: NLEmbedding?
    private let lock = NSLock()   // NLEmbedding is not documented as thread-safe

    init(language: NLLanguage = .english) {
        embedding = NLEmbedding.sentenceEmbedding(for: language)
        modelID = "apple.sentence.\(language.rawValue).r\(embedding?.revision ?? 0)"
        if embedding == nil {
            // Ask still works: passages are stored and ranked by keywords only.
            Logger(subsystem: "app.openmic", category: "recall")
                .error("Sentence embedding unavailable for \(language.rawValue, privacy: .public); keyword search only")
        }
    }

    func embed(_ text: String) -> [Float]? {
        guard let embedding else { return nil }
        let vectors = lock.withLock { Self.sentences(in: text).compactMap { embedding.vector(for: $0) } }
        return VectorMath.meanNormalized(vectors)
    }

    static func sentences(in text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var result: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let sentence = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty { result.append(sentence) }
            return true
        }
        return result.isEmpty ? [text] : result
    }
}
