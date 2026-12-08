import Foundation
import Testing
@testable import OpenMicCore

@Suite("WordPiece tokenizer")
struct WordPieceTokenizerTests {
    static let tiny = ["[PAD]", "[UNK]", "[CLS]", "[SEP]", "what", "were", "the", "out", "##come", "##s",
                       "?", "'", "s", "cafe", "!", "un", "##believ", "##ably", ",", "."].joined(separator: "\n")

    @Test func splitsWordsPunctuationAndAccents() throws {
        let tokenizer = try #require(WordPieceTokenizer(vocabulary: Self.tiny))
        #expect(WordPieceTokenizer.basicTokens("What were the OUTCOMES?") == ["what", "were", "the", "outcomes", "?"])
        #expect(WordPieceTokenizer.basicTokens("Café!") == ["cafe", "!"])
        #expect(tokenizer.encode("What were the outcomes?") == [2, 4, 5, 6, 7, 8, 9, 10, 3])
        #expect(tokenizer.encode("Unbelievably, café.") == [2, 15, 16, 17, 18, 13, 19, 3])
        #expect(tokenizer.encode("zzz") == [2, 1, 3])                // unknown word → [UNK]
    }

    @Test func truncatesAndWindowsLongText() throws {
        let tokenizer = try #require(WordPieceTokenizer(vocabulary: Self.tiny))
        let text = Array(repeating: "the", count: 300).joined(separator: " ")
        #expect(tokenizer.encode(text).count == 128)
        let windows = tokenizer.windows(text, maxLength: 128, overlap: 16)
        #expect(windows.count == 3)                                  // 126 + 110 + 110 ≥ 300
        #expect(windows.allSatisfy { $0.first == 2 && $0.last == 3 && $0.count <= 128 })
        #expect(tokenizer.windows("the outcomes").count == 1)
        let padded = tokenizer.padded([2, 6, 3], to: 6)
        #expect(padded.ids == [2, 6, 3, 0, 0, 0])
        #expect(padded.mask == [1, 1, 1, 0, 0, 0])
    }

    // Reference ids from Hugging Face's tokenizer, written by scripts/convert_minilm.py.
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()   // …/Tests/OpenMicCoreTests
    static let golden = root.appendingPathComponent("Fixtures/wordpiece-golden.json")
    static let vocab = root.appendingPathComponent("../../../../App/Resources/Models/minilm-vocab.txt").standardizedFileURL

    struct Golden: Decodable { let text: String; let ids: [Int] }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: golden.path)
                   && FileManager.default.fileExists(atPath: vocab.path)))
    func matchesTheReferenceTokenizer() throws {
        let tokenizer = try #require(WordPieceTokenizer(vocabulary: String(contentsOf: Self.vocab, encoding: .utf8)))
        #expect(tokenizer.vocab.count == 30_522)
        let cases = try JSONDecoder().decode([Golden].self, from: Data(contentsOf: Self.golden))
        for item in cases {
            #expect(tokenizer.encode(item.text) == item.ids, "\(item.text)")
        }
    }
}
