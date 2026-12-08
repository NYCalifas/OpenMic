import Foundation
import UserNotifications

/// "Minutes ready: Q1 budget review" with Send / Review First / Not Now.
/// Send and Review First open OpenMic: iOS only lets the user send mail from a compose sheet.
struct MinutesNotifier: MinutesNotifying {
    nonisolated static let categoryID = "MEETING_MINUTES"
    nonisolated static let sendAction = "MINUTES_SEND"
    nonisolated static let reviewAction = "MINUTES_REVIEW"
    nonisolated static let notNowAction = "MINUTES_NOT_NOW"
    nonisolated static let conversationKey = "conversationID"

    nonisolated static func category() -> UNNotificationCategory {
        UNNotificationCategory(identifier: categoryID, actions: [
            UNNotificationAction(identifier: sendAction, title: "Send", options: [.foreground]),
            UNNotificationAction(identifier: reviewAction, title: "Review First", options: [.foreground]),
            UNNotificationAction(identifier: notNowAction, title: "Not Now", options: []),
        ], intentIdentifiers: [])
    }

    func minutesReady(conversationID: UUID, title: String) {
        let content = UNMutableNotificationContent()
        content.title = "Minutes ready"
        content.body = "\(title): send them to your work email?"
        content.categoryIdentifier = Self.categoryID
        content.userInfo = [Self.conversationKey: conversationID.uuidString]
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "minutes-\(conversationID.uuidString)", content: content, trigger: nil))
    }
}
