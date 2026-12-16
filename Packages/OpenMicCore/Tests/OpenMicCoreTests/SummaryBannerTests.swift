import Foundation
import Testing
@testable import OpenMicCore

/// Bug 2026-12-16 (Javier): "Summaries are unavailable right now" said nothing about why,
/// and Try Again showed nothing for minutes. Mockups A–D approved the same day.
@Suite("Summaries waiting banner")
struct SummaryBannerTests {
    let id = UUID()

    @Test func waitingSaysHowManyAndWhy() {
        let a = SummaryBanner.waiting(count: 2, reason: .timedOut, retried: false)
        #expect(a.title == "2 long conversations are waiting for a summary.")
        #expect(a.subtitle == "Apple Intelligence ran out of time. OpenMic finishes them while charging.")
        #expect(a.actionTitle == "Summarize Now")
        let one = SummaryBanner.waiting(count: 1, reason: .busy, retried: false)
        #expect(one.title == "1 conversation is waiting for a summary.")
        #expect(one.subtitle.hasSuffix("finishes it while charging."))
    }

    @Test func afterAFailedRetryItSaysStillAndOffersTryAgain() {
        let c = SummaryBanner.waiting(count: 1, reason: .timedOut, retried: true)
        #expect(c.title == "1 conversation still has no summary.")
        #expect(c.subtitle == "Apple Intelligence stopped answering twice. Next try: when charging.")
        #expect(c.actionTitle == "Try Again")
        #expect(SummaryBanner.waiting(count: 3, reason: .noAnswer, retried: true).title == "3 conversations still have no summary.")
    }

    @Test func runningShowsWhichConversationAndPart() {
        let run = SummaryRunProgress(id: id, number: 1, total: 2, title: "Get out of the car. Get",
                                     step: .reading(part: 3, of: 9))
        let b = SummaryBanner.summarizing(run)
        #expect(b.title == "Summarizing 1 of 2…")
        #expect(b.subtitle == "“Get out of the car…”  ·  part 3 of 9")
        #expect(b.actionTitle == nil)
    }

    @Test func doneNote() {
        #expect(SummaryBanner.done(count: 2).title == "Summaries ready for 2 conversations.")
        #expect(SummaryBanner.done(count: 1).title == "Summary ready for 1 conversation.")
        #expect(SummaryBanner.done(count: 1).actionTitle == nil)
    }

    @Test func onlySummaryAvailabilityProblemsGetThisBanner() {
        #expect(SummaryBanner.reason(for: .summaryTimedOut) == .timedOut)
        #expect(SummaryBanner.reason(for: .summaryBusy) == .busy)
        #expect(SummaryBanner.reason(for: .intelligenceUnavailable("x")) == .noAnswer)
        // These keep their own banner, which says what to change in Settings.
        #expect(SummaryBanner.reason(for: .appleIntelligenceOff) == nil)
        #expect(SummaryBanner.reason(for: .appleIntelligenceDownloading) == nil)
        #expect(SummaryBanner.reason(for: .summaryBlocked) == nil)
        #expect(SummaryBanner.reason(for: nil) == nil)
    }

    @Test func runningWinsThenReadyThenWaiting() {
        let run = SummaryRunProgress(id: id, number: 1, total: 1, title: "Hi")
        #expect(SummaryBanner.current(waiting: 1, lastError: .summaryTimedOut, retried: false, run: run, justFinished: 0)
                == .summarizing(run))
        #expect(SummaryBanner.current(waiting: 0, lastError: nil, retried: false, run: nil, justFinished: 2) == .done(count: 2))
        #expect(SummaryBanner.current(waiting: 2, lastError: .summaryTimedOut, retried: false, run: nil, justFinished: 0)
                == .waiting(count: 2, reason: .timedOut, retried: false))
        #expect(SummaryBanner.current(waiting: 0, lastError: .summaryTimedOut, retried: false, run: nil, justFinished: 0) == nil)
        #expect(SummaryBanner.current(waiting: 2, lastError: nil, retried: false, run: nil, justFinished: 0) == nil)
    }

    @Test func progressMovesForwardAndNeverReachesDone() {
        let steps: [SummaryRunProgress.Step] = [.starting, .reading(part: 1, of: 3), .reading(part: 2, of: 3),
                                                .reading(part: 3, of: 3), .writing, .checking]
        var last = -1.0
        for step in steps {
            let fraction = SummaryRunProgress(id: id, number: 1, total: 1, title: "x", step: step).fraction
            #expect(fraction > last)
            #expect(fraction < 1)
            last = fraction
        }
        // A part split in two after a timeout can make the count grow; it still stays in range.
        #expect(SummaryRunProgress(id: id, number: 1, total: 1, title: "x", step: .reading(part: 12, of: 10)).fraction < 0.8)
    }

    @Test func shortTitlesCutAtAWord() {
        #expect(SummaryRunProgress.short("Get out of the car. Get") == "Get out of the car…")
        #expect(SummaryRunProgress.short("Lunch") == "Lunch")
        #expect(SummaryRunProgress.short("Supercalifragilisticexpialidocious") == "Supercalifragilistic…")
    }

    @Test func timeoutsAndBusyAreRetriedAutomatically() {
        #expect(OpenMicError.summaryTimedOut.isTransient)
        #expect(OpenMicError.summaryBusy.isTransient)
        #expect(OpenMicError.summaryTimedOut.recovery == .retry)
    }
}
