import Foundation

/// Settings › Transcripts › Transcription engine. One choice covers new conversations and
/// Re-transcribe (Harvey 2026-12-09), so the two engines can be compared on the same audio.
public enum TranscriptionEngine: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Apple's SpeechAnalyzer + SpeechTranscriber. Fast, no download (the OS manages the model).
    case apple
    /// OpenAI Whisper large-v3 turbo through WhisperKit, fully on device. One-time download.
    case whisper

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .apple: "Apple (built-in)"
        case .whisper: "Whisper large-v3 turbo"
        }
    }
    /// Short name for the tag on a conversation ("Apple", "Whisper").
    public var shortName: String {
        switch self {
        case .apple: "Apple"
        case .whisper: "Whisper"
        }
    }
    public var detail: String {
        switch self {
        case .apple: "Fast · no download"
        case .whisper: "Better with accents, noise, names · slower"
        }
    }
    public static let `default`: TranscriptionEngine = .apple

    /// The stored setting, or Apple when unset or unknown.
    public static func stored(_ raw: String?) -> TranscriptionEngine {
        raw.flatMap(TranscriptionEngine.init(rawValue:)) ?? .default
    }

    /// The engine that actually runs: Whisper only once its model is on the iPhone.
    /// Until then (or if it fails to load) Apple keeps transcribing, so nothing waits.
    public static func resolve(chosen: TranscriptionEngine, whisperReady: Bool) -> TranscriptionEngine {
        chosen == .whisper && whisperReady ? .whisper : .apple
    }
}

/// The Whisper model OpenMic downloads. WhisperKit lists it as supported on A17 Pro
/// (iPhone 15 Pro) and newer: 4-bit compressed large-v3 turbo (Sept 2024 release).
public enum WhisperModelInfo {
    public static let variant = "openai_whisper-large-v3-v20240930_turbo_632MB"
    public static let repo = "argmaxinc/whisperkit-coreml"
    /// Download size shown in Settings.
    public static let approximateMegabytes = 632
    /// Whisper reads at most 224 prompt tokens; keep hints well under that.
    public static let maxPromptCharacters = 600
}

/// Text helpers for Whisper output and prompts (pure, so they're tested on any platform).
public enum WhisperText {
    /// Builds Whisper's prompt from names and words the user keeps correcting. Whisper
    /// copies the prompt's spelling, so a plain comma list works best. Empty → nil.
    public static func prompt(from vocabulary: [String], maxCharacters: Int = WhisperModelInfo.maxPromptCharacters) -> String? {
        var seen = Set<String>()
        var text = ""
        for raw in vocabulary {
            let word = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty, seen.insert(word.lowercased()).inserted else { continue }
            let next = text.isEmpty ? word : text + ", " + word
            guard next.count <= maxCharacters else { break }
            text = next
        }
        return text.isEmpty ? nil : text
    }

    /// Languages Whisper large-v3 can be told to transcribe in (its language tokens).
    public static let supportedLanguages: Set<String> = [
        "en", "zh", "de", "es", "ru", "ko", "fr", "ja", "pt", "tr", "pl", "ca", "nl", "ar", "sv", "it",
        "id", "hi", "fi", "vi", "he", "uk", "el", "ms", "cs", "ro", "da", "hu", "ta", "no", "th", "ur",
        "hr", "bg", "lt", "la", "mi", "ml", "cy", "sk", "te", "fa", "lv", "bn", "sr", "az", "sl", "kn",
        "et", "mk", "br", "eu", "is", "hy", "ne", "mn", "bs", "kk", "sq", "sw", "gl", "mr", "pa", "si",
        "km", "sn", "yo", "so", "af", "oc", "ka", "be", "tg", "sd", "gu", "am", "yi", "lo", "uz", "fo",
        "ht", "ps", "tk", "nn", "mt", "sa", "lb", "my", "bo", "tl", "mg", "as", "tt", "haw", "ln", "ha",
        "ba", "jw", "su", "yue",
    ]

    /// The language Whisper transcribes in: the iPhone's first language Whisper knows
    /// ("en-US" → "en"), else English. Whisper is never left to guess: on silence or
    /// noise its guess is often wrong, and it then makes up subtitle lines in that
    /// language, like "Продолжение следует..." (Russian for "To be continued...";
    /// Javier 2026-12-14). Apple's engine already uses the iPhone's language.
    public static func language(preferred: [String]) -> String {
        for identifier in preferred {
            let code = identifier.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { String($0).lowercased() } ?? ""
            if code == "nb" { return "no" }       // Norwegian Bokmål
            if code == "fil" { return "tl" }      // Filipino → Tagalog
            if supportedLanguages.contains(code) { return code }
        }
        return "en"
    }

    /// OpenAI's reference rule for a segment with no speech: high no-speech probability
    /// and low confidence in the words (typing and clicks), or a very high no-speech
    /// probability on its own.
    public static func isLikelyNoise(noSpeechProb: Float, avgLogprob: Float) -> Bool {
        noSpeechProb >= 0.8 || (noSpeechProb > 0.6 && avgLogprob < -1)
    }

    /// Removes Whisper's special tokens (`<|en|>`, `<|0.00|>`) and markers like
    /// "[BLANK_AUDIO]", "(music)", "*pain*" or "♪". Returns nil when nothing spoken is left.
    public static func clean(_ text: String) -> String? {
        var out = text.replacingOccurrences(of: #"<\|[^|]*\|>"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\[[A-Z _]+\]"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"^\s*\((?:[a-z ]+)\)\s*$"#, with: "", options: .regularExpression)
        // Sound-effect captions Whisper copies from subtitles: "*pain*", "*laughs*", "♪".
        out = out.replacingOccurrences(of: #"\*[^*\n]{1,30}\*"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"[♪♫]+"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !out.isEmpty, out.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        return out
    }
}
