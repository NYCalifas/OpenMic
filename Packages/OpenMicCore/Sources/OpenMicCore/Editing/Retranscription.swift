import Foundation

/// Re-transcribe (backlog: "Re-transcribe an old conversation with a better model").
/// A new engine pass replaces the heard text, but what the user did stays:
/// - Lines the user edited are kept word for word; new lines over the same moment are dropped.
/// - Speakers carry over by time, so names given to "Speaker 2" stay on the same voice.
/// Pins and to-dos live on the summary, which the summarizer keeps across rewrites.
public enum Retranscription {
    public struct OldLine: Sendable, Equatable {
        public var start: Date
        public var end: Date
        public var text: String
        public var speakerKey: String?
        public var isUserEdited: Bool
        /// What speech recognition heard, when the user changed the text (`mergeByWords` matches on it).
        public var heard: String?
        public init(start: Date, end: Date, text: String, speakerKey: String?, isUserEdited: Bool, heard: String? = nil) {
            self.start = start; self.end = end; self.text = text
            self.speakerKey = speakerKey; self.isUserEdited = isUserEdited; self.heard = heard
        }
    }

    public struct NewLine: Sendable, Equatable {
        public var start: Date
        public var end: Date
        public var text: String
        /// Word times relative to `start`, so Find Speakers can cut the line where the voice changes.
        public var words: [WordTime]
        public init(start: Date, end: Date, text: String, words: [WordTime] = []) {
            self.start = start; self.end = end; self.text = text; self.words = words
        }
    }

    public struct Merged: Sendable, Equatable {
        public var start: Date
        public var end: Date
        public var text: String
        public var speakerKey: String?
        /// Index into `old` when this is a kept user edit (copy its edit history from there).
        public var keptOldIndex: Int?
        /// The new line's word times (none for a kept edit).
        public var words: [WordTime] = []
    }

    /// A new line closer than this to an old one (with no overlap) takes its speaker.
    public static let nearestSpeakerGap: TimeInterval = 1.5

    public static func merge(old: [OldLine], new: [NewLine]) -> [Merged] {
        let edited = old.enumerated().filter { $0.element.isUserEdited }
        var result: [Merged] = edited.map {
            Merged(start: $0.element.start, end: $0.element.end, text: $0.element.text,
                   speakerKey: $0.element.speakerKey, keptOldIndex: $0.offset)
        }
        for line in new {
            // Covered by an edit the user made: their words win.
            if edited.contains(where: { covers($0.element, line) }) { continue }
            result.append(Merged(start: line.start, end: line.end, text: line.text,
                                 speakerKey: speaker(for: line, in: old), keptOldIndex: nil, words: line.words))
        }
        return result.sorted { $0.start < $1.start }
    }

    /// The speaker of the old line overlapping this one most, else the nearest within 1.5 s.
    static func speaker(for line: NewLine, in old: [OldLine]) -> String? {
        let labeled = old.filter { $0.speakerKey != nil }
        var best: (key: String?, overlap: TimeInterval) = (nil, 0)
        for candidate in labeled {
            let overlap = min(line.end, candidate.end).timeIntervalSince(max(line.start, candidate.start))
            if overlap > best.overlap { best = (candidate.speakerKey, overlap) }
        }
        if best.key != nil { return best.key }
        let nearest = labeled.map { candidate -> (String?, TimeInterval) in
            let gap = max(candidate.start.timeIntervalSince(line.end), line.start.timeIntervalSince(candidate.end))
            return (candidate.speakerKey, gap)
        }.min { $0.1 < $1.1 }
        guard let nearest, nearest.1 <= nearestSpeakerGap else { return nil }
        return nearest.0
    }

    // MARK: Old times can't be trusted

    /// A new line takes an old line's speaker when at least this share of its words is in it.
    public static let minimumWordMatch = 0.6

    /// Like `merge`, for transcripts whose old line times are wrong (Whisper with name hints,
    /// fixed 2026-12-16: words up to 10 s off, lines 0.02 s long or 28 s over others). Matching
    /// by time would give lines the wrong speaker and drop new lines under a misplaced edit, so
    /// speakers and edits carry over by the words instead:
    /// - Each new line takes the speaker of the old line that holds most of its words.
    /// - A user edit replaces the new lines whose words came from it, at their (new, right) times.
    ///   An edit no new line matches stays where it was.
    /// - A new line with no match takes the speaker of the line right before it (within 1.5 s).
    public static func mergeByWords(old: [OldLine], new: [NewLine]) -> [Merged] {
        let oldWords = old.map { words(in: $0.isUserEdited ? ($0.heard ?? $0.text) : $0.text) }
        let match: [Int?] = new.map { line in
            let heard = words(in: line.text)
            guard !heard.isEmpty else { return nil }
            var best: (index: Int?, share: Double) = (nil, 0)
            for (index, candidate) in oldWords.enumerated() {
                let share = Double(common(heard, candidate)) / Double(heard.count)
                if share > best.share { best = (index, share) }
            }
            return best.share >= minimumWordMatch ? best.index : nil
        }

        var result: [Merged] = []
        var placedEdits = Set<Int>()
        for (index, line) in new.enumerated() {
            if let from = match[index], old[from].isUserEdited {
                guard !placedEdits.contains(from) else { continue }
                placedEdits.insert(from)
                let parts = new.indices.filter { match[$0] == from }.map { new[$0] }
                result.append(Merged(start: parts.map(\.start).min() ?? line.start, end: parts.map(\.end).max() ?? line.end,
                                     text: old[from].text, speakerKey: old[from].speakerKey, keptOldIndex: from))
                continue
            }
            var speaker = match[index].flatMap { old[$0].speakerKey }
            if speaker == nil, let previous = result.last, line.start.timeIntervalSince(previous.end) <= nearestSpeakerGap {
                speaker = previous.speakerKey
            }
            result.append(Merged(start: line.start, end: line.end, text: line.text, speakerKey: speaker,
                                 keptOldIndex: nil, words: line.words))
        }
        for (index, line) in old.enumerated() where line.isUserEdited && !placedEdits.contains(index) {
            result.append(Merged(start: line.start, end: line.end, text: line.text, speakerKey: line.speakerKey,
                                 keptOldIndex: index))
        }
        return result.sorted { $0.start < $1.start }
    }

    static func words(in text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
    }

    /// Words both lists hold, counting repeats.
    static func common(_ a: [String], _ b: [String]) -> Int {
        var counts: [String: Int] = [:]
        b.forEach { counts[$0, default: 0] += 1 }
        return a.reduce(0) { total, word in
            guard let left = counts[word], left > 0 else { return total }
            counts[word] = left - 1
            return total + 1
        }
    }

    /// The new line's middle falls inside the edited line.
    static func covers(_ edit: OldLine, _ line: NewLine) -> Bool {
        let middle = line.start.addingTimeInterval(line.end.timeIntervalSince(line.start) / 2)
        return middle >= edit.start && middle <= edit.end
    }
}

/// The transcript as it was before a Re-transcribe, so Undo can put it back.
public struct RetranscribeUndo: Codable, Sendable, Equatable {
    public struct Line: Codable, Sendable, Equatable {
        public var start: Date
        public var end: Date
        public var text: String
        public var speakerKey: String?
        public var originalText: String?
        public var cleanedByOpenMic: Bool
        public var keepAsHeard: Bool
        public var recordedOnWatch: Bool
        public init(start: Date, end: Date, text: String, speakerKey: String?, originalText: String?,
                    cleanedByOpenMic: Bool, keepAsHeard: Bool, recordedOnWatch: Bool) {
            self.start = start; self.end = end; self.text = text; self.speakerKey = speakerKey
            self.originalText = originalText; self.cleanedByOpenMic = cleanedByOpenMic
            self.keepAsHeard = keepAsHeard; self.recordedOnWatch = recordedOnWatch
        }
    }
    public var engine: TranscriptionEngine
    public var lines: [Line]
    public init(engine: TranscriptionEngine, lines: [Line]) {
        self.engine = engine; self.lines = lines
    }

    public func encoded() -> Data? { try? JSONEncoder().encode(self) }
    public static func decode(_ data: Data?) -> RetranscribeUndo? {
        data.flatMap { try? JSONDecoder().decode(RetranscribeUndo.self, from: $0) }
    }
}
