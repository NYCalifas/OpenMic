import Foundation
import OpenMicCore
import UserNotifications

/// Settings › Testing: one notification when a processing run ends, like
/// "Processing finished · 44 of 44 conversations have completed processing."
/// Tap = "What's this?"; press and hold = What's this? / Open Setting.
/// Each job has its own id, so a newer run replaces the older banner of the same kind.
struct ProcessingNotifier: ProcessingNotifying {
    nonisolated static func category() -> UNNotificationCategory {
        UNNotificationCategory(identifier: ProcessingNoticeAction.category, actions: [
            UNNotificationAction(identifier: ProcessingNoticeAction.whatsThis, title: "What’s this?", options: [.foreground],
                                 icon: UNNotificationActionIcon(systemImageName: "info.circle")),
            UNNotificationAction(identifier: ProcessingNoticeAction.openSetting, title: "Open Setting", options: [.foreground],
                                 icon: UNNotificationActionIcon(systemImageName: "gearshape")),
        ], intentIdentifiers: [])
    }

    func processingFinished(_ notice: ProcessingNotice) {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.threadIdentifier = "processing"
        content.categoryIdentifier = ProcessingNoticeAction.category
        content.userInfo = [ProcessingNoticeAction.jobKey: notice.job.rawValue,
                            ProcessingNoticeAction.summaryKey: notice.summary]
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "processing-\(notice.job.rawValue)", content: content, trigger: nil))
    }
}

/// Opened from a "processing finished" notification.
struct ProcessingInfoRequest: Identifiable, Equatable {
    let job: ProcessingNotice.Job
    /// "30 of 31 conversations checked · 1 couldn’t be processed" (nil if unknown).
    let summary: String?
    /// Open Setting: go straight to the setting instead of the explanation.
    let openSetting: Bool
    var id: String { job.rawValue }
}
