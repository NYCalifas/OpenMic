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
        #expect(s.handle(.interruptionBegan).isEmpty)
        #expect(s.state == .interrupted)
        #expect(s.handle(.interruptionEnded(shouldResume: true)) == [.startEngine])
        _ = s.handle(.engineStarted)
        #expect(s.isListening)
    }

    @Test func nonResumableInterruptionPausesAndResumesOnForeground() {
        var s = listening()
        _ = s.handle(.interruptionBegan)
        #expect(s.handle(.interruptionEnded(shouldResume: false)) == [.notifyPaused(.interruptionNotResumable)])
        #expect(s.wantsListening)
        #expect(s.handle(.appBecameActive) == [.startEngine])
    }

    @Test func restartFailuresBackOffThenPause() {
        var s = ListeningSupervisor(policy: RetryPolicy(maxAttempts: 3, baseDelay: 0.5, maxDelay: 2))
        _ = s.handle(.userStarted)
        #expect(s.handle(.engineFailed(isPermissionError: false)) == [.scheduleRetry(after: 0.5)])
        #expect(s.handle(.retryTimerFired) == [.startEngine])
        #expect(s.handle(.engineFailed(isPermissionError: false)) == [.scheduleRetry(after: 1)])
        _ = s.handle(.retryTimerFired)
        #expect(s.handle(.engineFailed(isPermissionError: false)) == [.notifyPaused(.restartFailed)])
        #expect(s.state == .paused(.restartFailed))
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
            .audioEngineFailed("x"), .speechModelUnavailable(locale: "en-US"), .transcriptionFailed("x"),
            .diarizationUnavailable, .intelligenceUnavailable("x"), .intelligenceContextTooLong,
            .storageFull, .persistenceFailed("x")]
        for error in all { #expect(error.errorDescription?.isEmpty == false) }
        #expect(OpenMicError.microphonePermissionDenied.recovery == .openSettings)
        #expect(!OpenMicError.microphonePermissionDenied.isTransient)
        #expect(OpenMicError.transcriptionFailed("x").isTransient)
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
