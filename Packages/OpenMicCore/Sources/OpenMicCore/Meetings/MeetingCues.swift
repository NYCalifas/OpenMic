import Foundation

// Meeting start/end cues: the phrase list is a set of hints, not exact matches.
// Words may sit in between ("okay let's go ahead and get started" matches
// "let's get started"), apostrophes and punctuation are ignored, and the on-device
// model adds lines that mean the same thing in other words (MeetingLine.modelCue).

/// What a line says about the meeting's shape.
public enum MeetingCueKind: String, Codable, CaseIterable, Sendable {
    /// Opening: "Can everyone hear me?", "Okay, let's get started".
    case start
    /// Already underway: "Sorry I'm late". The real start is earlier.
    case late
    /// Nearing the end: "I have to drop", scheduling the next meeting.
    case nearEnd
    /// Closing: "Let's wrap up", "Thanks, everyone", "I'll send the notes".
    case end

    public var title: String {
        switch self {
        case .start: "Start"
        case .late: "Already underway"
        case .nearEnd: "Nearing the end"
        case .end: "Closing"
        }
    }
}

/// One cue heard on one transcript line.
public struct MeetingCue: Codable, Equatable, Sendable {
    public var kind: MeetingCueKind
    /// 2 strong, 1 medium, 0.5 weak (supporting hint only).
    public var weight: Double
    /// The hint phrase it matched, or the line's own words when only the model heard it.
    public var phrase: String
    /// Index of the line in the conversation (MeetingLine order).
    public var line: Int
    public var time: Date
    /// Found by the on-device model rather than the phrase list.
    public var fromModel: Bool

    public init(kind: MeetingCueKind, weight: Double, phrase: String, line: Int, time: Date, fromModel: Bool = false) {
        self.kind = kind
        self.weight = weight
        self.phrase = phrase
        self.line = line
        self.time = time
        self.fromModel = fromModel
    }
}

/// The hint phrases from Harvey's list (2026-12-12) and common variants, with weights.
public enum MeetingCueLexicon {
    public struct Hint: Sendable {
        public let kind: MeetingCueKind
        public let weight: Double
        public let phrase: String
        let tokens: [String]
        init(_ kind: MeetingCueKind, _ weight: Double, _ phrase: String) {
            self.kind = kind
            self.weight = weight
            self.phrase = phrase
            self.tokens = MeetingCueLexicon.tokens(phrase)
        }
    }

    public static let hints: [Hint] = {
        func list(_ kind: MeetingCueKind, _ weight: Double, _ phrases: [String]) -> [Hint] {
            phrases.map { Hint(kind, weight, $0) }
        }
        return list(.start, 2, [
            "let's get started", "let's get going", "let's kick off", "let's kick it off", "let's begin", "let's start",
            "can everyone hear me", "can you all hear me", "can you hear me okay", "can everybody hear me",
            "are we ready", "is everyone here", "are we all here", "thanks for joining", "thanks everyone for joining",
            "welcome everyone", "let's dive in", "first item on the agenda", "first thing on the agenda",
        ]) + list(.start, 1, [
            "hi everyone", "hey everyone", "hello everyone", "hi all", "hey all", "hi everybody",
            "how's everyone doing", "how is everyone", "how are we all doing",
            "let's wait a few minutes", "wait for others to join", "wait for a few more people", "give people a minute",
            "can you see my screen", "i'll share my screen", "you're on mute",
        ]) + list(.start, 0.5, [
            "how was everybody's weekend", "how was everyone's weekend", "how was your weekend",
            "good morning everyone", "good afternoon everyone",
        ]) + list(.late, 2, [
            "sorry i'm late", "sorry i was late", "sorry for being late", "apologies for being late",
            "sorry to join late", "sorry i'm a few minutes late", "what did i miss",
        ]) + list(.nearEnd, 1, [
            "i have to drop", "i need to drop", "i have to hop off", "i need to hop off", "i need to jump",
            "i have a hard stop", "same time next week", "let's schedule", "let's find a time", "next meeting",
            "we're almost out of time", "running out of time", "a few minutes left", "before we wrap",
            "to recap", "any other business", "last thing",
        ]) + list(.end, 2, [
            "let's wrap up", "let's wrap it up", "let's wrap here", "wrap things up", "our meeting is about to wrap up",
            "thanks everyone", "thank you everyone", "thank you all", "thanks all", "thanks everybody",
            "i'll send out the notes", "i'll send the notes", "i'll send out the minutes", "i'll send the minutes",
            "i'll send out an update", "i'll send an update", "i'll send a recap", "i'll send a summary",
            "i'll send out what we talked about", "let's end here", "that's all for today", "that's it for today",
            "we'll end there", "meeting adjourned",
        ]) + list(.end, 1, [
            "talk soon", "have a good one", "have a great weekend", "have a good day", "have a good rest of your day",
            "see you next week", "see you all", "bye everyone", "bye all", "take care everyone",
        ])
    }()

    /// Lowercased words with apostrophes and punctuation removed ("Let's" → "lets").
    public static func tokens(_ text: String) -> [String] {
        let folded = text.lowercased()
            .replacingOccurrences(of: "’", with: "")
            .replacingOccurrences(of: "'", with: "")
        return folded.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// Up to this many other words may sit between a hint's words.
    static let slack = 3
    /// One line counts at most this much for one kind of cue.
    static let lineCap = 3.0

    /// Cues in one line, one entry per kind. Different hints in the same line add up
    /// ("Hi everyone, can everyone hear me?" = 1 + 2), up to `lineCap`. A hint inside a
    /// longer one that also matched ("thanks everyone" in "thanks everyone for joining") doesn't count.
    public static func cues(in text: String) -> [(kind: MeetingCueKind, weight: Double, phrase: String)] {
        let words = tokens(text)
        guard !words.isEmpty else { return [] }
        let found = hints.compactMap { hint in match(hint.tokens, in: words).map { (hint: hint, range: $0) } }
        let kept = found.filter { candidate in
            !found.contains { other in
                other.range != candidate.range && other.range.contains(candidate.range.lowerBound)
                    && other.range.contains(candidate.range.upperBound) && other.hint.tokens.count > candidate.hint.tokens.count
            }
        }
        return MeetingCueKind.allCases.compactMap { kind in
            let ofKind = kept.filter { $0.hint.kind == kind }.sorted { $0.hint.weight > $1.hint.weight }
            guard let strongest = ofKind.first else { return nil }
            // The same words can match two hints of one kind; count each stretch of words once.
            var used: [ClosedRange<Int>] = [], total = 0.0
            for item in ofKind where !used.contains(where: { $0.overlaps(item.range) }) {
                used.append(item.range)
                total += item.hint.weight
            }
            return (kind, min(total, lineCap), strongest.hint.phrase)
        }
    }

    /// The hint's words appear in order, with at most `slack` extra words in between overall.
    static func matches(_ hint: [String], in words: [String]) -> Bool { match(hint, in: words) != nil }

    /// Where the hint matched (word positions), if it did.
    static func match(_ hint: [String], in words: [String]) -> ClosedRange<Int>? {
        guard let first = hint.first else { return nil }
        for start in words.indices where words[start] == first {
            var position = start + 1, next = 1
            while next < hint.count, position < words.count, position - start - next <= slack {
                if words[position] == hint[next] { next += 1 }
                position += 1
            }
            if next == hint.count, position - start - hint.count <= slack { return start...(position - 1) }
        }
        return nil
    }
}
