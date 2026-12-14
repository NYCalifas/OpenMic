import Foundation
import Testing
@testable import OpenMicCore

@Suite("RetryPolicy")
struct RetryPolicyTests {
    @Test func exponentialWithCap() {
        let policy = RetryPolicy(maxAttempts: 6, baseDelay: 1, maxDelay: 5)
        #expect((1...6).map { policy.delay(beforeAttempt: $0) } == [0, 1, 2, 4, 5, 5])
        #expect(policy.delay(beforeAttempt: 7) == nil)
        #expect(policy.delay(beforeAttempt: 0) == nil)
    }

    @Test func jitterStaysInBounds() {
        let policy = RetryPolicy(maxAttempts: 3, baseDelay: 10, maxDelay: 100, jitter: 0.2)
        #expect(policy.delay(beforeAttempt: 2, random: { 0 }) == 8)
        #expect(policy.delay(beforeAttempt: 2, random: { 1 }) == 12)
    }

    @Test func shouldRetry() {
        #expect(RetryPolicy.microphoneRestart.shouldRetry(afterAttempt: 2))
        #expect(!RetryPolicy.microphoneRestart.shouldRetry(afterAttempt: 3))
    }
}

@Suite("ListeningSupervisor")
struct ListeningSupervisorTests {
    @Test func startAndStop() {
        var s = ListeningSupervisor()
        #expect(s.handle(.userStarted) == [.persistWantsListening(true), .clearPausedNotification, .startEngine])
        _ = s.handle(.engineStarted)
        #expect(s.isListening)
        #expect(s.handle(.userStopped).contains(.stopEngine))
        #expect(s.state == .idle && !s.wantsListening)
    }

    @Test func phoneCallResumes() {
        var s = listening()
        #expect(s.handle(.interruptionBegan) == [.scheduleRetry(after: 5)])
        #expect(s.state == .interrupted)
        #expect(s.handle(.interruptionEnded(shouldResume: true)) == [.startEngine])
        _ = s.handle(.engineStarted)
        #expect(s.isListening)
    }

    @Test func nonResumableInterruptionKeepsCheckingThenResumesWithoutATap() {
        var s = listening()
        _ = s.handle(.interruptionBegan)
        #expect(s.handle(.interruptionEnded(shouldResume: false)) == [.startEngine])
        #expect(s.handle(.engineFailed(isPermissionError: false)) == [.scheduleRetry(after: 5)])   // mic still busy
        #expect(s.state == .interrupted && s.wantsListening)
        #expect(s.handle(.retryTimerFired) == [.startEngine])
        _ = s.handle(.engineStarted)
        #expect(s.isListening)
    }

    @Test func voiceAppThatNeverSendsEndedIsStillRecovered() {
        var s = listening()
        _ = s.handle(.interruptionBegan)
        #expect(s.handle(.retryTimerFired) == [.startEngine])
        _ = s.handle(.engineStarted)
        #expect(s.isListening)
    }

    @Test func micChecksGiveUpAfterTheLimit() {
        var s = ListeningSupervisor(micCheckInterval: 5, micCheckLimit: 3)
        _ = s.handle(.userStarted); _ = s.handle(.engineStarted)
        _ = s.handle(.interruptionBegan)
        _ = s.handle(.engineFailed(isPermissionError: false))
        _ = s.handle(.engineFailed(isPermissionError: false))
        #expect(s.handle(.engineFailed(isPermissionError: false)) == [.notifyPaused(.interruptionNotResumable)])
        #expect(s.handle(.appBecameActive) == [.startEngine])          // foreground still recovers
    }

    @Test func restartFailuresBackOffThenKeepChecking() {
        var s = ListeningSupervisor(policy: RetryPolicy(maxAttempts: 3, baseDelay: 0.5, maxDelay: 2))
        _ = s.handle(.userStarted)
        #expect(s.handle(.engineFailed(isPermissionError: false)) == [.scheduleRetry(after: 0.5)])
        #expect(s.handle(.retryTimerFired) == [.startEngine])
        #expect(s.handle(.engineFailed(isPermissionError: false)) == [.scheduleRetry(after: 1)])
        _ = s.handle(.retryTimerFired)
        // Quick retries are used up: keep checking every 5 s instead of pausing.
        #expect(s.handle(.engineFailed(isPermissionError: false)) == [.scheduleRetry(after: 5)])
        #expect(s.wantsListening && s.state != .paused(.restartFailed))
        #expect(s.handle(.retryTimerFired) == [.startEngine])
        _ = s.handle(.engineStarted)
        #expect(s.isListening)
    }

    @Test func restartChecksPauseAfterTheLimit() {
        var s = ListeningSupervisor(policy: RetryPolicy(maxAttempts: 1), micCheckInterval: 5, micCheckLimit: 2)
        _ = s.handle(.userStarted); _ = s.handle(.engineStarted)
        _ = s.handle(.routeChanged)
        #expect(s.handle(.engineFailed(isPermissionError: false)) == [.scheduleRetry(after: 5)])
        _ = s.handle(.retryTimerFired)
        #expect(s.handle(.engineFailed(isPermissionError: false)) == [.notifyPaused(.restartFailed)])
        #expect(s.state == .paused(.restartFailed))
        #expect(s.handle(.appBecameActive) == [.startEngine])          // foreground still recovers
    }

    @Test func openingTheAppRetriesAtOnceWhileRecovering() {
        var s = listening()
        _ = s.handle(.routeChanged)
        _ = s.handle(.engineFailed(isPermissionError: false))
        #expect(s.handle(.appBecameActive) == [.startEngine])
    }

    @Test func permissionDeniedNeedsUser() {
        var s = ListeningSupervisor()
        _ = s.handle(.userStarted)
        #expect(s.handle(.engineFailed(isPermissionError: true)) == [.notifyPaused(.permissionDenied)])
        #expect(s.handle(.appBecameActive).isEmpty)
    }

    @Test func mediaResetRebuilds() {
        var s = listening()
        #expect(s.handle(.mediaServicesReset) == [.rebuildEngine, .startEngine])
    }

    @Test func routeChangeRestarts() {
        var s = listening()
        #expect(s.handle(.routeChanged) == [.startEngine])
    }

    @Test func relaunchAfterTermination() {
        var fg = ListeningSupervisor()
        #expect(fg.handle(.appLaunched(wantedListening: true, isForeground: true)) == [.startEngine])
        var bg = ListeningSupervisor()
        #expect(bg.handle(.appLaunched(wantedListening: true, isForeground: false)) == [.notifyPaused(.appWasTerminated)])
        #expect(bg.handle(.appBecameActive) == [.startEngine])
        var off = ListeningSupervisor()
        #expect(off.handle(.appLaunched(wantedListening: false, isForeground: true)).isEmpty)
        #expect(off.state == .idle)
    }

    @Test func idleIgnoresSystemEvents() {
        var s = ListeningSupervisor()
        #expect(s.handle(.interruptionBegan).isEmpty)
        #expect(s.handle(.routeChanged).isEmpty)
        #expect(s.handle(.mediaServicesReset).isEmpty)
    }

    private func listening() -> ListeningSupervisor {
        var s = ListeningSupervisor()
        _ = s.handle(.userStarted)
        _ = s.handle(.engineStarted)
        return s
    }
}

@Suite("OpenMicError")
struct OpenMicErrorTests {
    @Test func everyErrorHasAMessage() {
        let all: [OpenMicError] = [.microphonePermissionDenied, .speechPermissionDenied, .microphoneUnavailable,
            .micBlockedInBackground, .audioEngineFailed("x"), .speechModelUnavailable(locale: "en-US"), .transcriptionFailed("x"),
            .diarizationUnavailable, .intelligenceUnavailable("x"), .intelligenceContextTooLong,
            .storageFull, .persistenceFailed("x")]
        for error in all { #expect(error.errorDescription?.isEmpty == false) }
        #expect(OpenMicError.microphonePermissionDenied.recovery == .openSettings)
        #expect(!OpenMicError.microphonePermissionDenied.isTransient)
        #expect(OpenMicError.transcriptionFailed("x").isTransient)
        #expect(OpenMicError.micBlockedInBackground.isTransient)
        #expect(OpenMicError.micBlockedInBackground.errorDescription?.contains("another app") == false)
        #expect(OpenMicError.audioEngineFailed("secret detail").errorDescription?.contains("secret") == false)
    }
}

@Suite("withTimeout")
struct TimeoutTests {
    @Test func returnsValueWhenFast() async {
        let value = await withTimeout(seconds: 2) { 42 }
        #expect(value == 42)
    }

    @Test func returnsNilWhenOperationNeverFinishes() async {
        let start = Date()
        let value: Int? = await withTimeout(seconds: 0.2) {
            // Simulates a system callback that never fires and ignores cancellation.
            await withCheckedContinuation { (_: CheckedContinuation<Int, Never>) in }
        }
        #expect(value == nil)
        #expect(Date().timeIntervalSince(start) < 2)
    }
}

@Suite("Listening gaps")
struct ListeningGapTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func recordsGapsWithTheirFirstCause() {
        var tracker = GapTracker()
        tracker.stopped(at: t0, cause: .call)
        tracker.stopped(at: t0.addingTimeInterval(3), cause: .otherApp)      // same gap
        let gap = tracker.resumed(at: t0.addingTimeInterval(17))
        #expect(gap == ListeningGapRecord(start: t0, end: t0.addingTimeInterval(17), cause: .call))
        #expect(!tracker.isOpen)
    }

    @Test func skipsBlipsAndUserStops() {
        var tracker = GapTracker()
        tracker.stopped(at: t0, cause: .headphones)
        #expect(tracker.resumed(at: t0.addingTimeInterval(1)) == nil)
        tracker.stopped(at: t0, cause: .call)
        tracker.cancel()
        #expect(tracker.resumed(at: t0.addingTimeInterval(60)) == nil)
    }

    @Test func labelsTheGap() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let gap = ListeningGapRecord(start: t0, end: t0.addingTimeInterval(17 * 60), cause: .call)
        let label = gap.label(calendar: calendar, locale: Locale(identifier: "en_US"))
        #expect(label.hasPrefix("Paused ") && label.hasSuffix("(Phone call)") && label.contains("–"))
    }
}
