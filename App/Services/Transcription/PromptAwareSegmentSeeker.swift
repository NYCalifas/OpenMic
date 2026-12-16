import CoreML
import Foundation
import WhisperKit

/// Gives words their right times when Whisper is given name hints.
///
/// Whisper's decoder leaves one row of audio-alignment weights for every token it reads: first the
/// hints, then the text it writes. WhisperKit 1.1.1 drops the hints from the text but still reads
/// the rows from the top, so each word got the time of a token that came earlier. With 12 names
/// the words were about 10 s off and most had no length (measured 2026-12-16), and a tapped line
/// played other words. This drops the hints' rows first; WhisperKit does the rest.
/// Remove it once WhisperKit does this itself: both together would skip the rows twice.
struct PromptAwareSegmentSeeker: SegmentSeeking {
    private let base = SegmentSeeker()

    // WhisperKit's protocol sets these parameter lists.
    // swiftlint:disable function_parameter_count

    func findSeekPointAndSegments(decodingResult: DecodingResult, options: DecodingOptions, allSegmentsCount: Int,
                                  currentSeek seek: Int, segmentSize: Int, sampleRate: Int, timeToken: Int,
                                  specialToken: Int, tokenizer: WhisperTokenizer) -> (Int, [TranscriptionSegment]?) {
        base.findSeekPointAndSegments(decodingResult: decodingResult, options: options, allSegmentsCount: allSegmentsCount,
                                      currentSeek: seek, segmentSize: segmentSize, sampleRate: sampleRate,
                                      timeToken: timeToken, specialToken: specialToken, tokenizer: tokenizer)
    }

    func addWordTimestamps(segments: [TranscriptionSegment], alignmentWeights: MLMultiArray, tokenizer: WhisperTokenizer,
                           seek: Int, segmentSize: Int, prependPunctuations: String, appendPunctuations: String,
                           lastSpeechTimestamp: Float, options: DecodingOptions,
                           timings: TranscriptionTimings) throws -> [TranscriptionSegment]? {
        let rows = Self.promptRows(options.promptTokens, specialTokenBegin: tokenizer.specialTokens.specialTokenBegin)
        return try base.addWordTimestamps(segments: segments,
                                          alignmentWeights: try Self.dropping(rows: rows, from: alignmentWeights),
                                          tokenizer: tokenizer, seek: seek, segmentSize: segmentSize,
                                          prependPunctuations: prependPunctuations, appendPunctuations: appendPunctuations,
                                          lastSpeechTimestamp: lastSpeechTimestamp, options: options, timings: timings)
    }
    // swiftlint:enable function_parameter_count

    /// Rows before the text: the hints WhisperKit keeps (same trimming as its `TextDecoder`), plus
    /// the "start of previous text" token it puts in front of them.
    static func promptRows(_ promptTokens: [Int]?, specialTokenBegin: Int) -> Int {
        let kept = (promptTokens ?? []).suffix(Constants.maxTokenContext / 2 - 1).filter { $0 < specialTokenBegin }.count
        return kept == 0 ? 0 : kept + 1
    }

    /// The same table without its first `count` rows (zeros fill the end), laid out in memory exactly
    /// like the original. That matters: rows are padded (1,504 values for 1,500 columns), and
    /// WhisperKit copies the table as one block without looking at the padding. A table with
    /// unpadded rows made each word drift a little further (3 s in the test).
    static func dropping(rows count: Int, from weights: MLMultiArray) throws -> MLMultiArray {
        guard count > 0, weights.shape.count == 2, weights.dataType == .float16 else { return weights }
        let rows = weights.shape[0].intValue, columns = weights.shape[1].intValue
        let size = MemoryLayout<UInt16>.size   // a Float16's bytes
        let rowBytes = weights.strides[0].intValue * size
        let memory = UnsafeMutableRawPointer.allocate(byteCount: rows * rowBytes, alignment: 64)
        memory.initializeMemory(as: UInt8.self, repeating: 0, count: rows * rowBytes)
        if count < rows {
            weights.withUnsafeBytes { source in
                for row in count..<rows {
                    (memory + (row - count) * rowBytes).copyMemory(from: source.baseAddress! + row * rowBytes,
                                                                   byteCount: columns * size)
                }
            }
        }
        return try MLMultiArray(dataPointer: memory, shape: weights.shape, dataType: .float16,
                                strides: weights.strides, deallocator: { $0.deallocate() })
    }
}
