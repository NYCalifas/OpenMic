import Foundation
import OpenMicCore
import Testing
@testable import OpenMic

@MainActor
@Suite("ListeningController")
struct ListeningControllerTests {
    let capture = FakeCapture()
    let permissions = FakePermissions()
    let notifications = FakeNotifications()
    let settings = isolatedSettings()

    func makeController() -> ListeningController {
        ListeningController(capture: capture, permissions: permissions, notifications: notifications,
                            settings: settings, policy: RetryPolicy(maxAttempts: 3, baseDelay: 0, maxDelay: 0),
                            sleep: { _ in })
    }

    @Test func startPersistsIntentAndListens() async {
        let controller = makeController()
        await controller.start()
        #expect(controller.isListening)
        #expect(capture.isRunning)
        #expect(settings.wantsListening)
        controller.stop()
        #expect(!capture.isRunning)
        #expect(!settings.wantsListening)
    }

    @Test func deniedMicrophoneShowsError() async {
        permissions.microphone = .notDetermined
        permissions.grantOnRequest = false
        let controller = makeController()
        await controller.start()
        #expect(!controller.wantsListening)
        #expect(controller.lastError == .microphonePermissionDenied)
        #expect(capture.startCalls == 0)
    }

    @Test func phoneCallPausesThenResumes() async {
        let controller = makeController()
        await controller.start()
        capture.emit(.interruptionBegan)
        #expect(controller.state == .interrupted)
        capture.emit(.interruptionEnded(shouldResume: true))
        #expect(controller.isListening)
        #expect(capture.startCalls == 2)
    }

    @Test func appThatKeepsTheMicIsCheckedUntilFreeAndLeavesAGapMarker() async {
        let clock = Box(Date(timeIntervalSince1970: 1_800_000_000))
        let gaps = Box<[ListeningGapRecord]>([])
        let controller = ListeningController(capture: capture, permissions: permissions, notifications: notifications,
                                             settings: settings, isOnCall: { true }, now: { clock.value }, sleep: { _ in })
        controller.onGap = { gaps.value.append($0) }
        await controller.start()
        #expect(notifications.stoppedAlertArmed)              // "Listening stopped" safety net armed
        capture.failuresBeforeSuccess = 2                       // mic still busy for two checks
        capture.emit(.interruptionBegan)                        // no "ended" ever arrives
        clock.value = clock.value.addingTimeInterval(17)
        for _ in 0..<500 where !controller.isListening { await Task.yield() }
        #expect(controller.isListening)                         // resumed without a tap
        #expect(notifications.paused.isEmpty)
        #expect(gaps.value.count == 1 && gaps.value.first?.cause == .call && gaps.value.first?.duration == 17)
    }

    @Test func micChoiceIsRememberedAndFallsBackWithoutAirPods() async {
        let controller = makeController()
        await controller.start()
        controller.switchMic(to: .airPods)
        #expect(capture.micChoice == .airPods)
        #expect(settings.micChoice == .airPods)
        #expect(controller.activeMic == .airPods)
        capture.airPodsConnected = false                 // AirPods taken out
        controller.refreshActiveMic()
        #expect(controller.activeMic == .iPhone)
        #expect(controller.micChoice == .airPods)        // comes back when they reconnect
        let relaunched = makeController()
        #expect(relaunched.micChoice == .airPods)
    }

    @Test func gapLabelsSayWhy() async {
        let clock = Box(Date(timeIntervalSince1970: 1_800_000_000))
        let gaps = Box<[ListeningGapRecord]>([])
        let controller = ListeningController(capture: capture, permissions: permissions, notifications: notifications,
                                             settings: settings, now: { clock.value }, sleep: { _ in })
        controller.onGap = { gaps.value.append($0) }
        await controller.start()
        capture.emit(.micMuted)
        capture.emit(.interruptionBegan)
        clock.value = clock.value.addingTimeInterval(30)
        capture.emit(.interruptionEnded(shouldResume: true))
        capture.emit(.interruptionBegan)                       // plain interruption, not on a call
        clock.value = clock.value.addingTimeInterval(30)
        capture.emit(.interruptionEnded(shouldResume: true))
        #expect(gaps.value.map(\.cause) == [.micMuted, .otherApp])
        #expect(gaps.value.first?.label().hasSuffix("(Mic muted)") == true)
    }

    @Test func userStopIsNotAGap() async {
        let gaps = Box<[ListeningGapRecord]>([])
        let controller = makeController()
        controller.onGap = { gaps.value.append($0) }
        await controller.start()
        controller.stop()
        await controller.start()
        #expect(gaps.value.isEmpty)
        controller.stop()
        #expect(!notifications.stoppedAlertArmed)
        #expect(settings.listeningHeartbeat == nil)
    }

    @Test func failedRestartKeepsCheckingAndResumesByItself() async throws {
        let controller = makeController()
        await controller.start()
        capture.failuresBeforeSuccess = 5          // e.g. AirPods switching while in the background
        capture.startError = .micBlockedInBackground
        capture.emit(.routeChanged)
        for _ in 0..<500 where !controller.isListening { await Task.yield() }
        #expect(controller.isListening)            // no tap needed
        #expect(notifications.paused.isEmpty)
    }

    @Test func failedRestartPausesOnlyAfterTheCheckLimit() async throws {
        let controller = ListeningController(capture: capture, permissions: permissions, notifications: notifications,
                                             settings: settings, policy: RetryPolicy(maxAttempts: 3, baseDelay: 0, maxDelay: 0),
                                             micCheckLimit: 2, sleep: { _ in })
        await controller.start()
        capture.failuresBeforeSuccess = 10
        capture.emit(.routeChanged)
        for _ in 0..<500 where notifications.paused.isEmpty { await Task.yield() }
        #expect(notifications.paused == [.restartFailed])
        #expect(controller.state == .paused(.restartFailed))
        #expect(controller.wantsListening)   // intent survives; Resume restarts
        capture.failuresBeforeSuccess = 0
        await controller.toggle()
        #expect(controller.isListening)
    }

    @Test func reportsListeningChangesOnce() async {
        let controller = makeController()
        let changes = Recorder<Bool>()
        controller.onListeningChanged = { listening, _ in changes.values.append(listening) }
        await controller.start()
        controller.stop()
        #expect(changes.values == [true, false])
    }

    @Test func relaunchResumesInForeground() {
        settings.wantsListening = true
        let controller = makeController()
        controller.restore(isForeground: true)
        #expect(controller.isListening)
    }

    @Test func relaunchInBackgroundNotifies() {
        settings.wantsListening = true
        let controller = makeController()
        controller.restore(isForeground: false)
        #expect(notifications.paused == [.appWasTerminated])
        controller.appBecameActive()
        #expect(controller.isListening)
    }

    /// Start tapped while launch still recovers clips: restore must not pause it or open a gap.
    @Test func restoreAfterTheUserStartedChangesNothing() async {
        settings.wantsListening = true
        settings.listeningHeartbeat = Date.now.addingTimeInterval(-3_600)
        let controller = makeController()
        let gaps = Recorder<ListeningGapRecord>()
        controller.onGap = { gaps.values.append($0) }
        await controller.start()
        controller.restore(isForeground: false)
        #expect(controller.isListening)
        #expect(notifications.paused.isEmpty)
        capture.emit(.interruptionBegan)
        capture.emit(.interruptionEnded(shouldResume: true))
        #expect(gaps.values.allSatisfy { $0.end.timeIntervalSince($0.start) < 60 })
    }

    @Test func segmentsAreForwarded() async {
        let controller = makeController()
        let received = Recorder<CapturedSegment>()
        controller.onSegment = { received.values.append($0) }
        let segment = CapturedSegment(fileName: "a.m4a", startedAt: .now, endedAt: .now)
        capture.emit(.segment(segment))
        #expect(received.values == [segment])
    }

    @Test func dictationPausesCaptureWithoutChangingIntent() async {
        let controller = makeController()
        await controller.start()
        controller.suspendForDictation()
        #expect(!capture.isRunning)
        #expect(capture.pauseCalls == 1)                 // session kept for the restart
        #expect(settings.wantsListening)
        capture.emit(.routeChanged)                      // session change from dictation is ignored
        #expect(!capture.isRunning)
        controller.resumeAfterDictation()
        #expect(capture.isRunning)
        #expect(controller.isListening)
    }

    @Test func dictationWhenNotListeningLeavesMicOff() async {
        let controller = makeController()
        controller.suspendForDictation()
        controller.resumeAfterDictation()
        #expect(!capture.isRunning)
    }
}
