import Foundation
import Observation
import OpenMicCore
import UserNotifications
import WatchKit

/// Option B glue: when to offer "Record on Watch" (W8), the recorder (W9), clip
/// sync through `WatchLink`, the storage cap, and stopping when the iPhone is
/// listening again.
@MainActor
@Observable
final class BackupMic: NSObject {
    let recorder = WatchRecorder()
    private let link: WatchLink
    /// "Not now" hides this prompt until the situation changes.
    private var dismissed: BackupPrompt?
    /// A "Record on Watch" notification button was tapped; MainView starts the mic.
    var startRequested = false

    init(link: WatchLink) {
        self.link = link
        super.init()
        recorder.onClip = { [weak self] clip, file in self?.clipFinished(clip, file: file) }
        link.onPhoneListeningAgain = { [weak self] in self?.phoneIsListeningAgain() }
        WatchNotifications.register(delegate: self)
    }

    /// The prompt to show now, if any.
    func prompt(now: Date = .now) -> BackupPrompt? {
        guard recorder.state == .idle else { return nil }
        let prompt = BackupPrompt.evaluate(snapshot: link.snapshot, hasHeardFromPhone: link.hasHeardFromPhone,
                                           unreachableSince: link.unreachableSince, now: now)
        return prompt == dismissed ? nil : prompt
    }

    func notNow(_ prompt: BackupPrompt) { dismissed = prompt }

    var waitingClips: Int { link.unsentClips.count }

    var storage: WatchRecording.Storage { WatchRecording.storage(unsent: link.unsentSeconds) }

    /// From a tap only (watchOS rule).
    func start() {
        guard storage != .full else {
            link.notice = "Watch storage is full. Bring your iPhone in range to sync."
            return
        }
        do {
            WatchNotifications.requestAuthorization()
            WatchNotifications.clearRecordingInterrupted()
            try recorder.start()
            link.resendUnsentClips()
        } catch {
            link.notice = "The Watch mic couldn't start."
        }
    }

    func stop() { recorder.stop() }

    private func clipFinished(_ clip: WatchClip, file: URL) {
        link.sendClip(clip, file: file)
        if storage == .full, recorder.isRecording {
            recorder.stop()
            WKInterfaceDevice.current().play(.failure)
            link.notice = "Watch storage is full. Recording stopped until your iPhone syncs."
        }
    }

    /// One source per moment: once the iPhone listens again, the Watch steps back.
    private func phoneIsListeningAgain() {
        dismissed = nil
        guard recorder.state != .idle else { return }
        recorder.stop()
        WKInterfaceDevice.current().play(.success)
        link.notice = "iPhone is listening again"
    }
}

extension BackupMic: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == WatchNotifications.recordAction else { return }
        await MainActor.run { self.startRequested = true }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
