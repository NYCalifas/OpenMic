import Foundation

/// Keeps keyboard typing, clicks and other non-speech sounds out of transcripts.
///
/// The energy VAD (`EnergyVAD`) only measures loudness, so fast typing near the phone
/// can open a clip. Speech recognizers, Whisper above all, then "hear" stock phrases in
/// the noise: "Thank you. Thank you. Thank you.", "Thanks for watching", "you".
/// (Javier 2026-12-12.) Two checks, the industry-standard pair:
///
/// 1. **Speech presence** (`SpeechPresence`): Apple's built-in sound classifier
///    (SoundAnalysis) scores each second of a clip for speech and typing. A clip with
///    no speech at all is dropped before transcription, and its audio deleted.
/// 2. **Hallucination filter** (`NonSpeechFilter`): a line that looks like a known
///    non-speech hallucination is kept only if the classifier heard speech at that time.
///    With no classifier result, only the unmistakable cases are dropped (loops of the
///    same stock phrase, "thanks for watching" style outros).
public enum NonSpeechFilter {
    /// Short phrases speech recognizers produce from noise or silence. Matched on the
    /// whole line (lowercased, punctuation removed), alone or repeated.
    public static let stockPhrases: Set<String> = [
        "thank you", "thank you so much", "thank you very much", "thanks", "thank you bye",
        "you", "bye", "bye bye", "okay", "oh", "uh", "um", "hmm", "mm", "so", "yeah", "the end",
        "music", "applause", "laughter", "silence", "typing", "keyboard clicking", "clicking",
        "to be continued",
    ]

    /// Video-caption outros Whisper learned from subtitles. Never real in a conversation
    /// captured by OpenMic, so lines containing them are always dropped.
    public static let outroFragments: [String] = [
        "thanks for watching", "thank you for watching", "please subscribe", "like and subscribe",
        "subscribe to my channel", "subtitles by", "amara org", "transcribed by", "captioned by",
        "see you in the next video",
        // The same subtitle credits in other languages. Whisper writes them when it guesses
        // the wrong language on silence (Javier 2026-12-14: "Продолжение следует..." between
        // English lines). Kept to full credit phrases, so normal talk in those languages
        // ("los subtítulos", "gracias") is not touched.
        "продолжение следует", "субтитры сделал", "субтитры создавал", "редактор субтитров",
        "спасибо за просмотр", "subtítulos realizados por", "subtítulos por la comunidad",
        "gracias por ver el video", "legendas pela comunidade", "obrigado por assistir",
        "sous titres réalisés", "sous titrage st", "merci d avoir regardé cette vidéo",
        "untertitel im auftrag", "untertitelung des zdf", "danke fürs zuschauen",
        "sottotitoli creati dalla comunità", "ご視聴ありがとうございました", "字幕由",
    ]

    /// Stock phrases that are dropped as loops even with no audio to check. Words people
    /// really say back to back ("yeah", "okay") are left out on purpose.
    public static let loopPhrases: Set<String> = [
        "thank you", "thank you so much", "thank you very much", "thanks", "thank you bye",
        "you", "bye", "bye bye", "the end", "music", "applause", "to be continued",
    ]

    /// How many repeats of one stock phrase make a loop (e.g. "Thank you. Thank you. Thank you.").
    public static let loopRepeats = 3

    /// Lowercased words only: "Thank you, thank you!" → "thank you thank you".
    public static func normalized(_ text: String) -> String {
        let wordish = CharacterSet.letters.union(.decimalDigits)
        let characters = text.lowercased().unicodeScalars.map { wordish.contains($0) ? Character($0) : " " }
        return String(characters).split(separator: " ").joined(separator: " ")
    }

    /// The stock phrase the whole line is made of, and how many times it repeats; nil if
    /// the line has anything else in it.
    public static func stockPhrase(in text: String) -> (phrase: String, repeats: Int)? {
        let words = normalized(text).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return nil }
        for size in 1...min(4, words.count) where words.count % size == 0 {
            let unit = words[0..<size].joined(separator: " ")
            guard stockPhrases.contains(unit) else { continue }
            let repeats = words.count / size
            let allSame = (0..<repeats).allSatisfy { words[($0 * size)..<($0 * size + size)].joined(separator: " ") == unit }
            if allSame { return (unit, repeats) }
        }
        return nil
    }

    public static func isOutro(_ text: String) -> Bool {
        let words = normalized(text)
        return outroFragments.contains { words.contains($0) }
    }

    /// Whether a line could be a non-speech hallucination (needs heard speech to survive).
    public static func isSuspect(_ text: String) -> Bool {
        isOutro(text) || stockPhrase(in: text) != nil
    }

    /// A line to keep or drop. `start`/`end` are on the same clock as `speech`.
    public struct Line: Sendable, Equatable {
        public let start: Double
        public let end: Double
        public let text: String
        public init(start: Double, end: Double, text: String) {
            self.start = start
            self.end = end
            self.text = text
        }
    }

    /// Indexes of the lines to keep, in order.
    /// - Parameter speech: when the classifier heard speech; nil = no classifier result,
    ///   so only certain hallucinations are dropped.
    public static func keep(_ lines: [Line], speech: SpeechPresence?) -> [Int] {
        let loops = loopIndexes(lines)
        return lines.indices.filter { index in
            let line = lines[index]
            if isOutro(line.text) { return false }
            guard isSuspect(line.text) else { return true }
            if let speech { return speech.hasSpeech(from: line.start, to: line.end) }
            return !loops.contains(index)
        }
    }

    /// Longest pause between two stock lines that still joins them into one loop. A real
    /// "Thank you." a few seconds before a loop stays.
    public static let loopGap: Double = 2

    /// Lines that are part of a stock-phrase loop: one line repeating it `loopRepeats`+
    /// times, or a run of back-to-back stock lines (≤ `loopGap` apart) adding up to that many.
    /// Used for transcripts with no audio left to check (older conversations).
    public static func loopIndexes(_ lines: [Line]) -> Set<Int> {
        var result = Set<Int>()
        var run: [Int] = []
        var runPhrase: String?
        var runRepeats = 0
        func closeRun() {
            if runRepeats >= loopRepeats { result.formUnion(run) }
            run = []; runPhrase = nil; runRepeats = 0
        }
        for (index, line) in lines.enumerated() {
            guard let found = stockPhrase(in: line.text), loopPhrases.contains(found.phrase) else { closeRun(); continue }
            if found.phrase != runPhrase || (run.last.map { line.start - lines[$0].end > loopGap } ?? false) {
                closeRun()
                runPhrase = found.phrase
            }
            run.append(index)
            runRepeats += found.repeats
        }
        closeRun()
        return result
    }
}

/// When a clip (or a window of clips) contains speech, from a sound classifier.
/// Times are seconds on the caller's clock (offset into the clip or joined window).
public struct SpeechPresence: Sendable, Equatable {
    /// One classifier window.
    public struct Window: Sendable, Equatable {
        public let start: Double
        public let end: Double
        /// 0...1 confidence that someone is speaking.
        public let speech: Double
        /// 0...1 confidence of keyboard typing.
        public let typing: Double
        public init(start: Double, end: Double, speech: Double, typing: Double) {
            self.start = start
            self.end = end
            self.speech = speech
            self.typing = typing
        }
    }

    /// Speech confidence that counts as someone talking. Kept low on purpose: losing a real
    /// sentence is worse than letting a little noise through to the hallucination filter.
    public static let speechThreshold = 0.3

    public let windows: [Window]
    public init(windows: [Window]) { self.windows = windows }

    /// True when no window heard speech: the clip is typing or other noise and is skipped.
    /// An empty result (classifier gave nothing) is not proof of silence, so it is kept.
    public var isNonSpeech: Bool {
        !windows.isEmpty && !windows.contains { $0.speech >= Self.speechThreshold }
    }

    /// True when the clip is safe to skip and delete: no speech heard AND typing was the
    /// main sound. A clip with no clear speech but no typing either (quiet or far-away talk,
    /// phone in a pocket) is kept and transcribed (2026-12-14: losing real talk is
    /// worse than a little noise; the line filter still drops made-up stock phrases).
    public var isTypingNoise: Bool { isNonSpeech && isMostlyTyping }

    /// True when typing was the main sound in most of the clip (for logs and counts).
    public var isMostlyTyping: Bool {
        guard !windows.isEmpty else { return false }
        return windows.filter { $0.typing > $0.speech && $0.typing >= 0.3 }.count * 2 >= windows.count
    }

    /// Whether speech was heard anywhere in `start...end` (with a little slack for
    /// recognizer timestamps).
    public func hasSpeech(from start: Double, to end: Double, slack: Double = 0.5) -> Bool {
        windows.contains { $0.speech >= Self.speechThreshold && $0.end >= start - slack && $0.start <= max(start, end) + slack }
    }

    /// Shifts every window by `offset` seconds (a clip's place in a joined window).
    public func shifted(by offset: Double) -> SpeechPresence {
        SpeechPresence(windows: windows.map { .init(start: $0.start + offset, end: $0.end + offset, speech: $0.speech, typing: $0.typing) })
    }

    /// Joins several clips' results.
    public static func merged(_ parts: [SpeechPresence]) -> SpeechPresence {
        SpeechPresence(windows: parts.flatMap(\.windows).sorted { $0.start < $1.start })
    }
}
