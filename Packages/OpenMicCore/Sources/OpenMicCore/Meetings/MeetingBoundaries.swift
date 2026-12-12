import Foundation

// Finds where unscheduled meetings start and end inside a recording, from the
// transcript alone (times, speakers, words), so it also works on older conversations
// whose audio is gone. One pipeline: cues (phrase hints + the on-device model),
// people trading turns, quiet gaps, and typical meeting lengths.
// Defaults confirmed by Harvey on 2026-12-12; all of them are in Settings › Meetings.

/// How sure OpenMic must be before calling something a meeting.
public enum MeetingSensitivity: String, Codable, CaseIterable, Identifiable, Sendable {
    case fewer, balanced, more

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .fewer: "Fewer"
        case .balanced: "Balanced"
        case .more: "More"
        }
    }

    /// Start-cue points needed within 3 minutes (strong 2, medium 1, weak 0.5).
    public var startThreshold: Double {
        switch self {
        case .fewer: 3.5
        case .balanced: 2.5
        case .more: 1.5
        }
    }

    /// Closing-cue points that mark the meeting as wrapping up.
    public var closingThreshold: Double {
        switch self {
        case .fewer: 3
        case .balanced, .more: 2
        }
    }

    /// Speaker changes needed in 2 minutes to count as people trading turns.
    public var minimumTurns: Int {
        switch self {
        case .fewer: 6
        case .balanced: 4
        case .more: 3
        }
    }

    public var detail: String {
        switch self {
        case .fewer: "Only clear meetings: several start cues and lots of back-and-forth."
        case .balanced: "Start cues plus 2 or more people trading turns for 2 minutes."
        case .more: "One clear start cue and a little back-and-forth is enough."
        }
    }
}

/// Settings › Meetings. Stored as JSON (SettingsKey.meetingSettings).
public struct MeetingSettings: Codable, Equatable, Sendable {
    /// Find meetings that aren't on the calendar.
    public var findMeetings: Bool = true
    /// A clear meeting becomes its own conversation; the chat before and after gets its own rows.
    public var splitBeforeAfter: Bool = true
    public var sensitivity: MeetingSensitivity = .balanced
    /// Quiet after closing words that ends the meeting.
    public var quietAfterClosing: TimeInterval = 45
    /// Quiet that ends a meeting when no closing words were heard.
    public var quietWithoutClosing: TimeInterval = 180
    /// Typical lengths in minutes. Closing words near these marks count 1.5×.
    public var typicalLengths: [Int] = [30, 60]

    /// Start cues are added up over this window.
    public static let startWindow: TimeInterval = 180
    /// Turn-taking is checked over this window.
    public static let turnWindow: TimeInterval = 120
    /// "Sorry I'm late" moves the start back at most this far.
    public static let lateBackdate: TimeInterval = 600
    /// Shorter stretches aren't meetings.
    public static let minimumLength: TimeInterval = 300
    /// "Near a typical length" = within this many seconds of it.
    public static let typicalMargin: TimeInterval = 300
    /// Closing words followed by this much more discussion (and no new closing) were a false alarm.
    public static let falseClosing: TimeInterval = 180

    public static let quietAfterClosingChoices: [TimeInterval] = [15, 30, 45, 60, 90, 120]
    public static let quietWithoutClosingChoices: [TimeInterval] = [120, 180, 300, 600]

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = MeetingSettings()
        findMeetings = try c.decodeIfPresent(Bool.self, forKey: .findMeetings) ?? defaults.findMeetings
        splitBeforeAfter = try c.decodeIfPresent(Bool.self, forKey: .splitBeforeAfter) ?? defaults.splitBeforeAfter
        sensitivity = (try? c.decodeIfPresent(MeetingSensitivity.self, forKey: .sensitivity)) ?? defaults.sensitivity
        quietAfterClosing = try c.decodeIfPresent(TimeInterval.self, forKey: .quietAfterClosing) ?? defaults.quietAfterClosing
        quietWithoutClosing = try c.decodeIfPresent(TimeInterval.self, forKey: .quietWithoutClosing) ?? defaults.quietWithoutClosing
        typicalLengths = try c.decodeIfPresent([Int].self, forKey: .typicalLengths) ?? defaults.typicalLengths
    }

    /// Valid typical lengths: 5…240 minutes, sorted, no repeats.
    public static func cleanLengths(_ minutes: [Int]) -> [Int] {
        Array(Set(minutes.filter { (5...240).contains($0) })).sorted()
    }

    /// Within `typicalMargin` of a typical length.
    public func isNearTypicalLength(_ elapsed: TimeInterval) -> Bool {
        typicalLengths.contains { abs(elapsed - Double($0) * 60) <= Self.typicalMargin }
    }
}

/// One transcript line, as the detector sees it.
public struct MeetingLine: Sendable, Equatable {
    public var start: Date
    public var end: Date
    public var speaker: String?
    public var text: String
    /// What the on-device model said this line does, if it was asked.
    public var modelCue: MeetingCueKind?

    public init(start: Date, end: Date, speaker: String?, text: String, modelCue: MeetingCueKind? = nil) {
        self.start = start
        self.end = end
        self.speaker = speaker
        self.text = text
        self.modelCue = modelCue
    }
}

public enum MeetingConfidence: String, Codable, Sendable {
    /// Start cues and a clear ending: it becomes its own conversation.
    case high
    /// Started clearly but faded out (only quiet, or the recording ended): shown as a band with Split.
    case low
}

/// A meeting found inside a conversation.
public struct MeetingSpan: Codable, Equatable, Sendable, Identifiable {
    public var firstLine: Int
    public var lastLine: Int
    public var start: Date
    public var end: Date
    public var confidence: MeetingConfidence
    /// "\"Okay, let's get started\" + 3 people taking turns".
    public var startReason: String
    /// "\"Thanks, everyone\" + 45 s quiet".
    public var endReason: String
    /// The cues heard inside it (shown in "Why").
    public var cues: [MeetingCue]
    /// Still going when the recording stopped, with no closing words: the next
    /// conversation may continue it (MeetingJoin).
    public var openAtEnd: Bool

    public init(firstLine: Int, lastLine: Int, start: Date, end: Date, confidence: MeetingConfidence,
                startReason: String, endReason: String, cues: [MeetingCue], openAtEnd: Bool = false) {
        self.firstLine = firstLine
        self.lastLine = lastLine
        self.start = start
        self.end = end
        self.confidence = confidence
        self.startReason = startReason
        self.endReason = endReason
        self.cues = cues
        self.openAtEnd = openAtEnd
    }

    public var duration: TimeInterval { end.timeIntervalSince(start) }
    public var id: Date { start }
}

public enum MeetingBoundaryDetector {
    /// Cues on every line: phrase hints, plus the model's reading (a match on both counts +0.5;
    /// the model alone counts 1.5, so it can't start a meeting by itself on Balanced).
    public static func cues(for lines: [MeetingLine]) -> [MeetingCue] {
        var result: [MeetingCue] = []
        for (index, line) in lines.enumerated() {
            var found = MeetingCueLexicon.cues(in: line.text).map {
                MeetingCue(kind: $0.kind, weight: $0.weight, phrase: $0.phrase, line: index, time: line.start)
            }
            if let model = line.modelCue {
                if let match = found.firstIndex(where: { $0.kind == model }) {
                    found[match].weight += 0.5
                } else {
                    found.append(MeetingCue(kind: model, weight: 1.5, phrase: excerpt(line.text), line: index,
                                            time: line.start, fromModel: true))
                }
            }
            result += found
        }
        return result
    }

    /// Meetings inside these lines (in time order), oldest first.
    public static func detect(_ lines: [MeetingLine], settings: MeetingSettings = MeetingSettings()) -> [MeetingSpan] {
        guard settings.findMeetings, lines.count >= 2 else { return [] }
        let cues = cues(for: lines)
        let byLine = Dictionary(grouping: cues, by: \.line)
        let hasSpeakers = lines.contains { $0.speaker != nil }
        let sensitivity = settings.sensitivity

        /// Start cues from line `index` over the next 3 minutes.
        func opening(at index: Int) -> (score: Double, cues: [MeetingCue])? {
            guard byLine[index]?.contains(where: { $0.kind == .start || $0.kind == .late }) == true else { return nil }
            let limit = lines[index].start.addingTimeInterval(MeetingSettings.startWindow)
            var window: [MeetingCue] = []
            var line = index
            while line < lines.count, lines[line].start <= limit {
                window += (byLine[line] ?? []).filter { $0.kind == .start || $0.kind == .late }
                line += 1
            }
            let score = window.reduce(0) { $0 + $1.weight }
            guard score >= sensitivity.startThreshold else { return nil }
            if hasSpeakers {
                guard tradingTurns(lines, from: index, minimumTurns: sensitivity.minimumTurns) else { return nil }
            } else if score < sensitivity.startThreshold + 1 {
                return nil       // no speaker labels: needs one more cue instead
            }
            return (score, window)
        }

        var spans: [MeetingSpan] = []
        var index = 0
        while index < lines.count {
            guard let open = opening(at: index) else { index += 1; continue }

            // "Sorry I'm late" without its own opening: it was already underway, so the start
            // moves back to where this stretch of talk began (at most 10 minutes).
            var first = index
            let startCues = open.cues.filter { $0.kind == .start }
            let startOnly = startCues.reduce(0) { $0 + $1.weight }
            let lateCue = open.cues.first { $0.kind == .late }
            var startReason: String
            if let lateCue, startOnly < sensitivity.startThreshold {
                while first > 0,
                      lines[first].start.timeIntervalSince(lines[first - 1].end) < settings.quietWithoutClosing,
                      lines[index].start.timeIntervalSince(lines[first - 1].start) <= MeetingSettings.lateBackdate {
                    first -= 1
                }
                startReason = "already underway: \(quote(lateCue))"
            } else {
                startReason = startCues.sorted { $0.weight > $1.weight }.prefix(2).map(quote).joined(separator: " + ")
            }
            if hasSpeakers {
                let people = Set(lines[index...].prefix { $0.start <= lines[index].start.addingTimeInterval(MeetingSettings.turnWindow) }
                    .compactMap(\.speaker)).count
                startReason += " + \(people) people taking turns"
            }

            // Walk forward to the end.
            var seenSpeakers = Set(lines[first...index].compactMap(\.speaker))
            var closing: (line: Int, cues: [MeetingCue])?
            var last = lines.count - 1
            var endReason = "recording ended"
            var clearEnd = false
            var openAtEnd = true
            var line = index + 1
            while line < lines.count {
                let gap = lines[line].start.timeIntervalSince(lines[line - 1].end)
                let elapsed = lines[line].start.timeIntervalSince(lines[first].start)
                if let close = closing {
                    if gap >= settings.quietAfterClosing {
                        last = line - 1
                        endReason = closingText(close.cues) + " + \(seconds(gap)) quiet"
                        clearEnd = true; openAtEnd = false
                        break
                    }
                    if opening(at: line) != nil {           // back-to-back: a new round of greetings
                        last = line - 1
                        endReason = closingText(close.cues) + ", then a new meeting started"
                        clearEnd = true; openAtEnd = false
                        break
                    }
                    if lines[line].start.timeIntervalSince(lines[close.line].start) > MeetingSettings.falseClosing,
                       byLine[line]?.contains(where: { $0.kind == .end }) != true {
                        closing = nil                         // they kept going: it wasn't the end
                    }
                }
                if gap >= settings.quietWithoutClosing {
                    last = line - 1
                    endReason = "\(minutes(gap)) quiet"
                    openAtEnd = false
                    break
                }
                // Back-to-back with no closing words: new greetings plus new voices, or near a typical length.
                if closing == nil, elapsed >= MeetingSettings.minimumLength, opening(at: line) != nil,
                   newVoices(lines, from: line, known: seenSpeakers) || settings.isNearTypicalLength(elapsed) {
                    last = line - 1
                    endReason = "new greetings started another meeting"
                    openAtEnd = false
                    break
                }
                if byLine[line]?.contains(where: { $0.kind == .end }) == true {
                    let since = lines[line].start.addingTimeInterval(-MeetingSettings.startWindow)
                    let window = cues.filter { $0.line >= first && $0.line <= line && $0.time >= since
                        && ($0.kind == .end || $0.kind == .nearEnd) }
                    let boost = settings.isNearTypicalLength(elapsed) ? 1.5 : 1
                    let score = window.reduce(0) { $0 + ($1.kind == .end ? $1.weight * boost : $1.weight) }
                    if score >= sensitivity.closingThreshold || closing != nil {
                        closing = (line, window)
                    }
                }
                if let speaker = lines[line].speaker { seenSpeakers.insert(speaker) }
                line += 1
            }
            if line >= lines.count, let close = closing {
                endReason = closingText(close.cues)
                clearEnd = true; openAtEnd = false
            }

            let span = MeetingSpan(
                firstLine: first, lastLine: last, start: lines[first].start, end: lines[last].end,
                confidence: clearEnd && hasSpeakers ? .high : .low,
                startReason: startReason, endReason: endReason,
                cues: cues.filter { $0.line >= first && $0.line <= last }, openAtEnd: openAtEnd)
            if span.duration >= MeetingSettings.minimumLength { spans.append(span) }
            index = last + 1
        }
        return spans
    }

    /// Two or more people, with at least `minimumTurns` changes of speaker in 2 minutes.
    static func tradingTurns(_ lines: [MeetingLine], from index: Int, minimumTurns: Int) -> Bool {
        let limit = lines[index].start.addingTimeInterval(MeetingSettings.turnWindow)
        let speakers = lines[index...].prefix { $0.start <= limit }.compactMap(\.speaker)
        guard Set(speakers).count >= 2 else { return false }
        let changes = zip(speakers, speakers.dropFirst()).filter { $0 != $1 }.count
        return changes >= minimumTurns
    }

    /// Most of the voices in the next 3 minutes weren't in the meeting so far.
    static func newVoices(_ lines: [MeetingLine], from index: Int, known: Set<String>) -> Bool {
        let limit = lines[index].start.addingTimeInterval(MeetingSettings.startWindow)
        let upcoming = Set(lines[index...].prefix { $0.start <= limit }.compactMap(\.speaker))
        guard !upcoming.isEmpty else { return false }
        return upcoming.subtracting(known).count * 2 >= upcoming.count
    }

    static func quote(_ cue: MeetingCue) -> String { "“\(cue.phrase.prefix(1).uppercased() + cue.phrase.dropFirst())”" }

    static func closingText(_ cues: [MeetingCue]) -> String {
        let closers = cues.filter { $0.kind == .end }.sorted { $0.weight > $1.weight }
        return closers.isEmpty ? "closing words" : closers.prefix(2).map(quote).joined(separator: " + ")
    }

    static func excerpt(_ text: String) -> String {
        let words = text.split(separator: " ")
        return words.prefix(8).joined(separator: " ") + (words.count > 8 ? "…" : "")
    }

    static func seconds(_ gap: TimeInterval) -> String {
        gap >= 120 ? minutes(gap) : "\(Int(gap.rounded())) s"
    }

    static func minutes(_ gap: TimeInterval) -> String { "\(max(1, Int((gap / 60).rounded()))) min" }
}

// MARK: - Splitting and joining

/// One part of a conversation after splitting out its meetings.
public struct MeetingPiece: Equatable, Sendable {
    public var lines: ClosedRange<Int>
    /// The meeting in this piece; nil for the chat before, between or after.
    public var span: MeetingSpan?

    public init(lines: ClosedRange<Int>, span: MeetingSpan?) {
        self.lines = lines
        self.span = span
    }
}

public enum MeetingSplitPlan {
    /// The pieces a conversation splits into around these meetings. Chat too short to keep
    /// on its own (fewer than `minimumWords` words) stays with the meeting next to it.
    /// Empty when there's nothing to split (one piece).
    public static func pieces(lineCount: Int, spans: [MeetingSpan], words: [Int], minimumWords: Int = 8) -> [MeetingPiece] {
        guard lineCount > 0, !spans.isEmpty else { return [] }
        var pieces: [MeetingPiece] = []
        var next = 0
        for span in spans.sorted(by: { $0.firstLine < $1.firstLine })
        where span.firstLine >= next && span.lastLine < lineCount && span.firstLine <= span.lastLine {
            if span.firstLine > next { pieces.append(MeetingPiece(lines: next...(span.firstLine - 1), span: nil)) }
            pieces.append(MeetingPiece(lines: span.firstLine...span.lastLine, span: span))
            next = span.lastLine + 1
        }
        if next < lineCount { pieces.append(MeetingPiece(lines: next...(lineCount - 1), span: nil)) }

        func wordCount(_ range: ClosedRange<Int>) -> Int { range.reduce(0) { $0 + (words.indices.contains($1) ? words[$1] : 0) } }
        var merged: [MeetingPiece] = []
        var carry: ClosedRange<Int>?          // short chat waiting to join the next meeting
        for piece in pieces {
            if piece.span == nil, wordCount(piece.lines) < minimumWords {
                if let previous = merged.last, previous.span != nil {
                    merged[merged.count - 1].lines = previous.lines.lowerBound...piece.lines.upperBound
                } else {
                    carry = carry.map { $0.lowerBound...piece.lines.upperBound } ?? piece.lines
                }
                continue
            }
            var piece = piece
            if let short = carry {
                piece.lines = short.lowerBound...piece.lines.upperBound
                carry = nil
            }
            merged.append(piece)
        }
        if let short = carry {
            if merged.isEmpty { return [] }
            merged[merged.count - 1].lines = merged[merged.count - 1].lines.lowerBound...short.upperBound
        }
        return merged.count > 1 ? merged : []
    }
}

/// A meeting with a long pause (a break, screen sharing) was cut in two by the
/// 2-minute conversation gap: put it back together.
public enum MeetingJoin {
    /// The next conversation continues a meeting that was still open (no closing words)
    /// when the quiet between them is shorter than "no closing words" quiet, and it
    /// doesn't open a meeting of its own.
    public static func continues(previousOpenAtEnd: Bool, gap: TimeInterval, nextOpensMeeting: Bool,
                                 settings: MeetingSettings) -> Bool {
        settings.findMeetings && previousOpenAtEnd && !nextOpensMeeting && gap >= 0 && gap < settings.quietWithoutClosing
    }
}

/// Which lines the on-device model reads for meeting cues. Reading every line of a long
/// day would be slow, so it reads the edges, the lines around phrase hints, and the lines
/// right after a pause, where meetings usually start and end.
public enum MeetingCueWindows {
    /// Worth asking the model at all: long enough, and more than one voice (or no labels).
    public static func worthReading(_ lines: [MeetingLine]) -> Bool {
        guard let first = lines.first, let last = lines.last,
              last.end.timeIntervalSince(first.start) >= MeetingSettings.minimumLength else { return false }
        let speakers = Set(lines.compactMap(\.speaker))
        return speakers.count != 1
    }

    /// Line indices to read, in order, at most `limit`.
    public static func candidates(_ lines: [MeetingLine], edge: Int = 20, around: Int = 4, limit: Int = 240,
                                  pause: TimeInterval = 45) -> [Int] {
        guard !lines.isEmpty else { return [] }
        var picked = Set<Int>()
        func add(_ range: ClosedRange<Int>) {
            let clamped = max(0, range.lowerBound)...min(lines.count - 1, range.upperBound)
            picked.formUnion(clamped)
        }
        add(0...(edge - 1))
        add((lines.count - edge)...(lines.count - 1))
        for (index, line) in lines.enumerated() {
            if !MeetingCueLexicon.cues(in: line.text).isEmpty { add((index - around)...(index + around)) }
            if index > 0, line.start.timeIntervalSince(lines[index - 1].end) >= pause {
                add((index - around)...(index + around))
            }
        }
        return Array(picked.sorted().prefix(limit))
    }
}
