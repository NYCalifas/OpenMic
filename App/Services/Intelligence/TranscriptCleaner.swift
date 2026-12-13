import Foundation
import FoundationModels
import OpenMicCore

/// Cleans transcript lines with the on-device model, a few hundred words at a time,
/// with the lines before them as context. Every result still goes through
/// `TranscriptCleanup.accept`, which rejects anything that strays from what was heard.
struct FoundationModelsTranscriptCleaner: TranscriptCleaning {
    @Generable
    struct CleanedLine {
        @Guide(description: "The bracketed number of the line.")
        var number: Int
        @Guide(description: "The cleaned line, without the number or speaker name.")
        var text: String
    }

    @Generable
    struct CleanedLines {
        @Guide(description: "One entry per line to clean, in order.")
        var lines: [CleanedLine]
    }

    private static let common = """
    You tidy speech-recognition transcripts of real conversations. Each line is one sentence or phrase \
    from one speaker. Keep the speaker's meaning, words and voice. Never add facts, names, numbers or \
    dates that weren't said, never merge or split lines, and never summarize. If a line is fine, return it unchanged.
    """

    private static let lightRules = """
    Only: fix punctuation and capitals, and remove filler words (um, uh, like, you know) and accidental \
    repeated words ("we need we need" → "we need"). Don't change any other word.
    """

    private static let smartRules = """
    Fix punctuation and capitals, remove filler words and accidental repeats, and fix words that were clearly \
    misheard when the surrounding lines or the hints make the right word obvious (for example "service" → "survey" \
    when everyone is talking about a survey, or a name from the hints). Spoken numbers may become digits \
    ("cue three" → "Q3"). When you aren't sure, keep the word as heard.
    """

    func clean(_ window: TranscriptCleanup.Window, mode: TranscriptCleanupMode, hints: [String]) async throws -> [Int: String] {
        guard mode != .asHeard, !window.lines.isEmpty else { return [:] }
        let rules = mode == .light ? Self.lightRules : Self.smartRules
        var prompt = ""
        if !hints.isEmpty { prompt += "Names and words likely in this conversation: \(hints.prefix(40).joined(separator: ", "))\n\n" }
        prompt += TranscriptCleanup.prompt(for: window)

        try await ModelFactory.beginRequest(.background)
        defer { ModelFactory.endRequest() }
        do {
            let instructions = Self.common + "\n" + rules, request = prompt
            let response = try await ModelGate.withDeadline(seconds: ModelFactory.backgroundTimeout) {
                try await ModelFactory.session(instructions: instructions).respond(to: request, generating: CleanedLines.self).content
            }
            let wanted = Set(window.lines.map(\.number))
            var out: [Int: String] = [:]
            for line in response.lines where wanted.contains(line.number) { out[line.number] = line.text }
            return out
        } catch let error as LanguageModelSession.GenerationError {
            throw ModelFactory.userFacing(error)
        }
    }
}
