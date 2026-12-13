import Foundation
import Testing
@testable import OpenMicCore

/// Bug 2026-12-13 (Javier): Settings said "Re-transcribing… 100%" next to "29 waiting" while
/// cleanup and the summary still had a long way to go.
@Suite("Re-transcribe progress")
struct ReprocessProgressTests {
    let id = UUID()

    @Test func neverSaysDoneBeforeTheLastStep() {
        let listened = ReprocessProgress(id: id, number: 1, total: 30, step: .transcribing, part: 12, parts: 12)
        #expect(listened.fraction < 0.5)
        let summarizing = ReprocessProgress(id: id, number: 1, total: 30, step: .summary, part: 0, parts: 0)
        #expect(summarizing.fraction < 1)
        #expect(Int(summarizing.fraction * 100) < 100)
    }

    @Test func movesForwardThroughTheSteps() {
        var last = -1.0
        for step in ReprocessProgress.Step.allCases {
            for part in 0...4 {
                let fraction = ReprocessProgress(id: id, number: 1, total: 1, step: step, part: part, parts: 4).fraction
                #expect(fraction >= last)
                last = fraction
            }
        }
    }

    @Test func wordsNameTheStepAndTheQueue() {
        let progress = ReprocessProgress(id: id, number: 1, total: 30, step: .cleanup, part: 11, parts: 32)
        #expect(progress.headline == "Conversation 1 of 30")
        #expect(progress.detail == "Cleaning up the transcript · part 12 of 32")
        #expect(progress.waitingAfter == 29)
        #expect(ReprocessProgress(id: id, number: 1, total: 1, step: .summary).detail == "Rewriting the summary")
    }

    @Test func totalIsNeverBelowTheCurrentNumber() {
        #expect(ReprocessProgress(id: id, number: 3, total: 1).total == 3)
    }
}
