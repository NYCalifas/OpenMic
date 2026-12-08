import Foundation
import UserNotifications

/// Notification actions on the Watch.
/// - iPhone "Listening paused / stopped" alerts are mirrored to the Watch when the
///   iPhone is locked. Registering the same category here replaces their buttons on
///   the Watch with "Record on Watch" (mockup W8). The action opens the app, and the
///   tap counts as the user starting the mic, which watchOS requires.
/// - The Watch's own "Recording paused" alert after a call or Siri offers "Continue".
enum WatchNotifications {
    /// Same identifier as the iPhone's `NotificationService.category`.
    static let iPhoneStoppedCategory = "LISTENING_PAUSED"
    static let recordingPausedCategory = "WATCH_RECORDING_PAUSED"
    static let recordAction = "RECORD_ON_WATCH"

    static func register(delegate: UNUserNotificationCenterDelegate) {
        let center = UNUserNotificationCenter.current()
        center.delegate = delegate
        let record = UNNotificationAction(identifier: recordAction, title: "Record on Watch", options: [.foreground])
        let resume = UNNotificationAction(identifier: recordAction, title: "Continue Recording", options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: iPhoneStoppedCategory, actions: [record], intentIdentifiers: []),
            UNNotificationCategory(identifier: recordingPausedCategory, actions: [resume], intentIdentifiers: [])
        ])
    }

    /// Asked the first time the user records on the Watch.
    static func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// A call or Siri stopped the Watch mic.
    static func recordingInterrupted() {
        let content = UNMutableNotificationContent()
        content.title = "Watch recording paused"
        content.body = "A call or Siri used the mic. Tap Continue to keep recording."
        content.categoryIdentifier = recordingPausedCategory
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "watch-recording-paused", content: content, trigger: nil))
    }

    static func clearRecordingInterrupted() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["watch-recording-paused"])
    }
}
