import Foundation

/// A transcript line as the core sees it (decoupled from SwiftData models).
public struct TranscriptLine: Sendable, Equatable {
    /// Segment id, when the line comes from a stored transcript (used for source links).
    public var id: UUID?
    public var start: Date
    public var text: String
    public var speakerKey: String?

    public init(id: UUID? = nil, start: Date, text: String, speakerKey: String? = nil) {
        self.id = id
        self.start = start
        self.text = text
        self.speakerKey = speakerKey
    }
}

public struct TextChunk: Sendable, Equatable {
    public let start: Date
    public let text: String
}

/// Splits a conversation into overlapping word windows for retrieval, keeping
/// "who said it" inside the text ("Maya: we moved the launch…").
public enum Chunker {
    public static func chunks(from lines: [TranscriptLine],
                              speakerName: (String) -> String = { "Speaker \($0)" },
                              targetWords: Int = 180,
                              overlapWords: Int = 30) -> [TextChunk] {
        precondition(targetWords > overlapWords && overlapWords >= 0, "overlap must be smaller than the window")
        var words: [(word: String, time: Date)] = []
        var lastKey: String?
        for line in lines {
            if let key = line.speakerKey, key != lastKey {
                words.append((speakerName(key) + ":", line.start))
                lastKey = key
            }
            for word in line.text.split(whereSeparator: \.isWhitespace) {
                words.append((String(word), line.start))
            }
        }
        guard !words.isEmpty else { return [] }

        var result: [TextChunk] = []
        var index = 0
        while index < words.count {
            let end = min(index + targetWords, words.count)
            let slice = words[index..<end]
            result.append(TextChunk(start: slice.first!.time, text: slice.map(\.word).joined(separator: " ")))
            if end == words.count { break }
            index = end - overlapWords
        }
        return result
    }

    /// "Me: …\nSpeaker 2: …" — consecutive lines by the same speaker are merged.
    public static func labeledTranscript(_ lines: [TranscriptLine],
                                         speakerName: (String) -> String) -> String {
        var out: [String] = []
        var lastKey: String?
        for line in lines {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if out.isEmpty || line.speakerKey != lastKey {
                out.append("\(line.speakerKey.map(speakerName) ?? "Unknown"): \(text)")
                lastKey = line.speakerKey
            } else {
                out[out.count - 1] += " " + text
            }
        }
        return out.joined(separator: "\n")
    }

    public static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    /// Splits line-based text ("[n] Speaker: …") into slices of whole lines of about
    /// `maxWords` words, so line numbers and speakers stay intact in every slice.
    public static func lineSlices(of text: String, maxWords: Int) -> [String] {
        precondition(maxWords > 0)
        var slices: [String] = []
        var current: [Substring] = []
        var words = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let count = wordCount(String(line))
            if !current.isEmpty, words + count > maxWords {
                slices.append(current.joined(separator: "\n"))
                current = []
                words = 0
            }
            current.append(line)
            words += count
        }
        if !current.isEmpty { slices.append(current.joined(separator: "\n")) }
        return slices
    }

    /// Splits text into slices of at most `maxWords` words (map-reduce summarizing).
    public static func slices(of text: String, maxWords: Int) -> [String] {
        precondition(maxWords > 0)
        let words = text.split(whereSeparator: \.isWhitespace)
        return stride(from: 0, to: words.count, by: maxWords).map {
            words[$0..<min($0 + maxWords, words.count)].joined(separator: " ")
        }
    }
}
