import CoreML
import Foundation
import os
import OpenMicCore

/// On-device sentence vectors for Ask "match by meaning" (Harvey chose 2026-12-08).
///
/// all-MiniLM-L6-v2 (Apache-2.0), converted to Core ML with int8 weights by
/// `scripts/convert_minilm.py` (mean pooling and L2 normalisation are inside the model,
/// so cosine similarity = dot product). 384 dimensions, 128 tokens per pass: longer text is
/// embedded in overlapping windows and averaged. Runs on the Neural Engine, fully offline.
/// Replaces Apple's `NLEmbedding.sentenceEmbedding`, which fails to load on iOS 27.
final class MiniLMEmbedding: EmbeddingProviding, @unchecked Sendable {
    static let sequenceLength = 128

    let modelID: String
    private let model: MLModel
    private let tokenizer: WordPieceTokenizer
    private let lock = NSLock()

    /// Nil when the model or vocabulary isn't in the app bundle.
    init?(bundle: Bundle = .main) {
        guard let modelURL = bundle.url(forResource: "MiniLM", withExtension: "mlmodelc"),
              let vocabURL = bundle.url(forResource: "minilm-vocab", withExtension: "txt"),
              let vocabulary = try? String(contentsOf: vocabURL, encoding: .utf8),
              let tokenizer = WordPieceTokenizer(vocabulary: vocabulary) else {
            Logger(subsystem: "app.openmic", category: "recall").error("MiniLM model missing from the bundle")
            return nil
        }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        do {
            model = try MLModel(contentsOf: modelURL, configuration: configuration)
        } catch {
            Logger(subsystem: "app.openmic", category: "recall")
                .error("MiniLM failed to load: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        self.tokenizer = tokenizer
        modelID = "minilm-l6-v2.coreml.int8.v1"
    }

    func embed(_ text: String) -> [Float]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let windows = tokenizer.windows(trimmed, maxLength: Self.sequenceLength)
        let vectors = lock.withLock { windows.compactMap(vector(for:)) }
        return VectorMath.meanNormalized(vectors)
    }

    private func vector(for ids: [Int]) -> [Double]? {
        let input = tokenizer.padded(ids, to: Self.sequenceLength)
        guard let idArray = try? MLMultiArray(shape: [1, NSNumber(value: Self.sequenceLength)], dataType: .int32),
              let maskArray = try? MLMultiArray(shape: [1, NSNumber(value: Self.sequenceLength)], dataType: .int32)
        else { return nil }
        for index in 0..<Self.sequenceLength {
            idArray[index] = NSNumber(value: input.ids[index])
            maskArray[index] = NSNumber(value: input.mask[index])
        }
        guard let features = try? MLDictionaryFeatureProvider(dictionary: [
            "input_ids": MLFeatureValue(multiArray: idArray),
            "attention_mask": MLFeatureValue(multiArray: maskArray)
        ]),
              let output = try? model.prediction(from: features),
              let embedding = output.featureValue(for: "embedding")?.multiArrayValue else { return nil }
        return (0..<embedding.count).map { embedding[$0].doubleValue }
    }
}
