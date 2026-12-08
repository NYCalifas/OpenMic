import Foundation

/// BERT "uncased" WordPiece tokenizer, matching Hugging Face `BertTokenizer`
/// (clean text → CJK spacing → lowercase → strip accents → split punctuation → WordPiece).
/// Feeds the on-device MiniLM search model behind Ask "match by meaning".
/// Checked against reference ids from the Python tokenizer (Fixtures/wordpiece-golden.json).
public struct WordPieceTokenizer: Sendable {
    public let vocab: [String: Int]
    public let cls: Int
    public let sep: Int
    public let pad: Int
    public let unk: Int
    static let maxCharsPerWord = 100

    /// - Parameter vocabulary: the contents of `vocab.txt`, one token per line (line number = id).
    public init?(vocabulary: String) {
        var vocab: [String: Int] = [:]
        for (index, line) in vocabulary.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let token = line.hasSuffix("\r") ? String(line.dropLast()) : String(line)
            if !token.isEmpty, vocab[token] == nil { vocab[token] = index }
        }
        guard let cls = vocab["[CLS]"], let sep = vocab["[SEP]"], let pad = vocab["[PAD]"], let unk = vocab["[UNK]"]
        else { return nil }
        self.vocab = vocab
        self.cls = cls; self.sep = sep; self.pad = pad; self.unk = unk
    }

    /// `[CLS] tokens… [SEP]`, truncated to `maxLength`.
    public func encode(_ text: String, maxLength: Int = 128) -> [Int] {
        [cls] + wordPieces(text).prefix(max(0, maxLength - 2)) + [sep]
    }

    /// Long text split into `[CLS] … [SEP]` windows of at most `maxLength`, overlapping by
    /// `overlap` tokens, so nothing past the model's limit is dropped. At most `limit` windows.
    public func windows(_ text: String, maxLength: Int = 128, overlap: Int = 16, limit: Int = 8) -> [[Int]] {
        let pieces = wordPieces(text)
        let size = max(1, maxLength - 2)
        guard pieces.count > size else { return [[cls] + pieces + [sep]] }
        let step = max(1, size - overlap)
        var result: [[Int]] = []
        var start = 0
        while start < pieces.count, result.count < limit {
            result.append([cls] + pieces[start..<min(pieces.count, start + size)] + [sep])
            if start + size >= pieces.count { break }
            start += step
        }
        return result
    }

    /// Ids padded to `length`, with the attention mask (1 = token, 0 = padding).
    public func padded(_ ids: [Int], to length: Int = 128) -> (ids: [Int32], mask: [Int32]) {
        let kept = ids.prefix(length)
        let padding = length - kept.count
        return (kept.map { Int32($0) } + Array(repeating: Int32(pad), count: padding),
                Array(repeating: 1, count: kept.count) + Array(repeating: 0, count: padding))
    }

    // MARK: Tokenizing

    /// Word-piece ids without [CLS]/[SEP].
    public func wordPieces(_ text: String) -> [Int] {
        Self.basicTokens(text).flatMap(wordPiece)
    }

    private func wordPiece(_ word: String) -> [Int] {
        let chars = Array(word.unicodeScalars)
        guard chars.count <= Self.maxCharsPerWord else { return [unk] }
        var ids: [Int] = []
        var start = 0
        while start < chars.count {
            var end = chars.count
            var found: Int?
            while start < end {
                var piece = String(String.UnicodeScalarView(chars[start..<end]))
                if start > 0 { piece = "##" + piece }
                if let id = vocab[piece] { found = id; break }
                end -= 1
            }
            guard let found else { return [unk] }
            ids.append(found)
            start = end
        }
        return ids
    }

    /// BERT BasicTokenizer with lowercasing and accent stripping.
    static func basicTokens(_ text: String) -> [String] {
        var cleaned = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if value == 0 || value == 0xFFFD || isControl(scalar) { continue }
            if isWhitespace(scalar) {
                cleaned.append(" ")
            } else if isCJK(value) {
                cleaned.append(" "); cleaned.append(scalar); cleaned.append(" ")
            } else {
                cleaned.append(scalar)
            }
        }
        var tokens: [String] = []
        for word in String(cleaned).split(whereSeparator: { $0.unicodeScalars.allSatisfy(isWhitespace) }) {
            let lowered = stripAccents(String(word).lowercased())
            var current = String.UnicodeScalarView()
            for scalar in lowered.unicodeScalars {
                if isPunctuation(scalar) {
                    if !current.isEmpty { tokens.append(String(current)); current = .init() }
                    tokens.append(String(scalar))
                } else {
                    current.append(scalar)
                }
            }
            if !current.isEmpty { tokens.append(String(current)) }
        }
        return tokens
    }

    static func stripAccents(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.decomposedStringWithCanonicalMapping.unicodeScalars
        where scalar.properties.generalCategory != .nonspacingMark {
            out.append(scalar)
        }
        return String(out)
    }

    static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case " ", "\t", "\n", "\r": return true
        default: return scalar.properties.generalCategory == .spaceSeparator
        }
    }

    static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "\t", "\n", "\r": return false
        default:
            switch scalar.properties.generalCategory {
            case .control, .format, .surrogate, .privateUse, .unassigned: return true
            default: return false
            }
        }
    }

    static func isPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        if (33...47).contains(value) || (58...64).contains(value) || (91...96).contains(value) || (123...126).contains(value) {
            return true
        }
        switch scalar.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation:
            return true
        default:
            return false
        }
    }

    static func isCJK(_ value: UInt32) -> Bool {
        (0x4E00...0x9FFF).contains(value) || (0x3400...0x4DBF).contains(value)
            || (0x20000...0x2A6DF).contains(value) || (0x2A700...0x2B73F).contains(value)
            || (0x2B740...0x2B81F).contains(value) || (0x2B820...0x2CEAF).contains(value)
            || (0xF900...0xFAFF).contains(value) || (0x2F800...0x2FA1F).contains(value)
    }
}
