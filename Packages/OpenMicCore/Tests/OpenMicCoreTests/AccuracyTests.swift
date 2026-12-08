import Foundation
import Testing
@testable import OpenMicCore

/// Harvey 2026-12-08: records weren't accurate. One stream per conversation, a guarded
/// cleanup pass, and summaries checked against the transcript.
@Suite("Accuracy")
struct AccuracyTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func clipTimelineMapsJoinedTimesToTheWallClock() {
        let timeline = ClipTimeline([
            .init(id: "b", offset: 60, startedAt: t0.addingTimeInterval(300)),   // after a 4-minute silence
            .init(id: "a", offset: 0, startedAt: t0)
        ])
        #expect(timeline.clip(at: 12)?.id == "a")
        #expect(timeline.clip(at: 59.9)?.id == "a")
        #expect(timeline.clip(at: 60)?.id == "b")
        #expect(timeline.date(at: 70) == t0.addingTimeInterval(310))
        #expect(ClipTimeline([]).date(at: 1) == nil)
    }

    @Test func lightCleanupOnlyRemovesWordsAndFixesPunctuation() {
        let heard = "so for the uh the report we need we need it by friday"
        #expect(TranscriptCleanup.accept(original: heard, cleaned: "So for the report, we need it by Friday.", mode: .light) != nil)
        // A swapped word isn't "light".
        #expect(TranscriptCleanup.accept(original: heard, cleaned: "So for the survey, we need it by Friday.", mode: .light) == nil)
        #expect(TranscriptCleanup.accept(original: heard, cleaned: "anything", mode: .asHeard) == nil)
    }

    @Test func smartCleanupFixesAFewWordsButNeverRewrites() {
        let heard = "So for the service we need the forms out by Friday"
        #expect(TranscriptCleanup.accept(original: heard, cleaned: "So for the survey, we need the forms out by Friday.", mode: .smart)
                == "So for the survey, we need the forms out by Friday.")
        // Rewritten meaning: too many changes.
        #expect(TranscriptCleanup.accept(original: heard, cleaned: "Dana will email the budget to everyone on Monday.", mode: .smart) == nil)
        // Number words may become digits.
        #expect(TranscriptCleanup.accept(original: "And the cue three numbers do we put those in", cleaned: "And the Q3 numbers, do we put those in?", mode: .smart) != nil)
        // New numbers out of nowhere aren't allowed.
        #expect(TranscriptCleanup.accept(original: "send it by the end of the week", cleaned: "Send it by the 15th of the week.", mode: .smart) == nil)
        // Unchanged or empty output keeps what was heard.
        #expect(TranscriptCleanup.accept(original: heard, cleaned: heard, mode: .smart) == nil)
        #expect(TranscriptCleanup.accept(original: heard, cleaned: "  ", mode: .smart) == nil)
    }

    @Test func cleanupWindowsCarryContext() {
        let lines = (1...10).map { TranscriptCleanup.Line(number: $0, speaker: "Me", text: String(repeating: "word ", count: 40)) }
        let windows = TranscriptCleanup.windows(lines, maxWords: 100, contextLines: 2)
        #expect(windows.map { $0.lines.map(\.number) } == [[1, 2], [3, 4], [5, 6], [7, 8], [9, 10]])
        #expect(windows[1].context.map(\.number) == [1, 2])
        #expect(windows[0].context.isEmpty)
        let prompt = TranscriptCleanup.prompt(for: windows[1])
        #expect(prompt.contains("context only"))
        #expect(prompt.contains("[3] Me:"))
        #expect(!prompt.contains("[1] Me:"))
    }

    @Test func summaryCheckCorrectsAndDropsButNotEverything() {
        let statements = ["Forms go out Friday.", "Maria will send the template.", "The team likes pizza.", "Report goes to Dana."]
        let outcome = SummaryCheck.apply(statements, results: [
            .init(index: 0, verdict: .supported),
            .init(index: 1, verdict: .corrected, corrected: "You will send the template tonight."),
            .init(index: 2, verdict: .unsupported)
        ])
        #expect(outcome.texts == ["Forms go out Friday.", "You will send the template tonight.", nil, "Report goes to Dana."])
        #expect(outcome.corrections == 1 && outcome.removed == 1)

        // A check that rejects most of the summary is ignored for drops.
        let suspicious = SummaryCheck.apply(["a", "b", "c"], results: (0..<3).map { .init(index: $0, verdict: .unsupported) })
        #expect(suspicious.texts == ["a", "b", "c"] && suspicious.removed == 0)
    }

    @Test func numberedLinesParseBack() {
        let texts = SummaryCheck.lineTexts("[1] Me: Hi.\n[2] Maria: The Q3 numbers?\nnoise")
        #expect(texts == [1: "Me: Hi.", 2: "Maria: The Q3 numbers?"])
    }

    @Test func lineSlicesKeepWholeLines() {
        let text = (1...6).map { "[\($0)] Me: one two three four" }.joined(separator: "\n")
        let slices = Chunker.lineSlices(of: text, maxWords: 12)
        #expect(slices.count == 3)
        #expect(slices[0] == "[1] Me: one two three four\n[2] Me: one two three four")
        #expect(slices.allSatisfy { $0.hasPrefix("[") })
    }
}
