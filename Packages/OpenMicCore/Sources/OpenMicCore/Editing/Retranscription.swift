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
        /// What speech recognition heard, when the text was changed (`mergeByWords` matches on it).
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

    /// A new line takes an old line's speaker when at least this share of its words is in it, in order.
    public static let minimumWordMatch = 0.6
    /// Old times were wrong by up to one 30 s Whisper window, so look this close first.
    static let searchWindow: TimeInterval = 60
    /// Further away (a wrong time could land before a long silence), only a clear match counts.
    static let farMinimumWords = 4
    static let farWordMatch = 0.8
    /// Lines an edit replaces are next to each other: at most this far apart.
    static let editPartGap: TimeInterval = 5

    /// Like `merge`, for transcripts whose old line times are wrong (Whisper with name hints,
    /// fixed 2026-12-16: words up to 10 s off, lines 0.02 s long or 28 s over others). Matching
    /// by time would give lines the wrong speaker and drop new lines under a misplaced edit, so
    /// speakers and edits carry over by the words instead:
    /// - Each new line takes the speaker of the old line that holds most of its words.
    /// - A user edit replaces the new lines whose words came from it, at their (new, right) times.
    ///   An edit no new line matches stays where it was.
    /// - A new line with no match takes the speaker of the line right before it (within 1.5 s).
    public static func mergeByWords(old: [OldLine], new: [NewLine]) -> [Merged] {
        var match = matches(old: old, new: new)
        // An edit replaces one run of neighboring lines. Another line with the same words
        // ("Okay.") elsewhere stays, so nothing that was said is lost.
        for index in old.indices where old[index].isUserEdited {
            var runs: [[Int]] = []
            for line in new.indices where match[line] == index {
                if let last = runs.last?.last, new[line].start.timeIntervalSince(new[last].end) <= editPartGap,
                   match[last...line].allSatisfy({ $0 == nil || $0 == index }) {
                    runs[runs.count - 1].append(line)
                } else {
                    runs.append([line])
                }
            }
            let size = { (run: [Int]) in run.reduce(0) { $0 + words(in: new[$1].text).count } }
            guard let main = runs.max(by: { size($0) < size($1) }) else { continue }
            for line in runs.joined() where !main.contains(line) { match[line] = nil }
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

    /// For each new line, the old line its words came from. Each old word is used once, so a
    /// second "Okay." goes to the next line that has one.
    private static func matches(old: [OldLine], new: [NewLine]) -> [Int?] {
        var left = old.map { words(in: $0.heard ?? $0.text) }
        var last = 0
        return new.map { line in
            let said = words(in: line.text)
            guard !said.isEmpty else { return nil }
            func best(in candidates: [Int], atLeast share: Double) -> (index: Int, used: [Int])? {
                var found: (index: Int, used: [Int])?
                // From the last match onward first: on equal matches, the conversation's order wins.
                for index in candidates.filter({ $0 >= last }) + candidates.filter({ $0 < last }).reversed() {
                    let most = common(said, left[index])
                    guard most > found?.used.count ?? 0, Double(most) >= share * Double(said.count) else { continue }
                    let used = inOrder(said, left[index])
                    if used.count > found?.used.count ?? 0, Double(used.count) >= share * Double(said.count) { found = (index, used) }
                }
                return found
            }
            let near = old.indices.filter {
                old[$0].start.timeIntervalSince(line.end) <= searchWindow && line.start.timeIntervalSince(old[$0].end) <= searchWindow
            }
            var found = best(in: near, atLeast: minimumWordMatch)
            if found == nil, said.count >= farMinimumWords { found = best(in: Array(old.indices), atLeast: farWordMatch) }
            guard let found else { return nil }
            for position in found.used.reversed() { left[found.index].remove(at: position) }
            last = found.index
            return found.index
        }
    }

    /// Words both lists hold, counting repeats: a quick upper limit for `inOrder`.
    static func common(_ a: [String], _ b: [String]) -> Int {
        var counts: [String: Int] = [:]
        b.forEach { counts[$0, default: 0] += 1 }
        return a.reduce(0) { total, word in
            guard let left = counts[word], left > 0 else { return total }
            counts[word] = left - 1
            return total + 1
        }
    }

    /// Positions in `b` of the longest run of words that `a` and `b` share in the same order.
    static func inOrder(_ a: [String], _ b: [String]) -> [Int] {
        var length = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in a.indices.reversed() {
            for j in b.indices.reversed() {
                length[i][j] = a[i] == b[j] ? length[i + 1][j + 1] + 1 : max(length[i + 1][j], length[i][j + 1])
            }
        }
        var i = 0, j = 0, positions: [Int] = []
        while i < a.count, j < b.count {
            if a[i] == b[j] { positions.append(j); i += 1; j += 1 } else if length[i + 1][j] >= length[i][j + 1] { i += 1 } else { j += 1 }
        }
        return positions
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
