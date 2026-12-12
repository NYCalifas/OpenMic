import AVFoundation
import BackgroundTasks
import Foundation
import OpenMicCore
import Speech
import UIKit
import UserNotifications
import os

struct SystemDeviceConditions: DeviceConditionsProviding {
    init() { UIDevice.current.isBatteryMonitoringEnabled = true }

    var isCharging: Bool {
        let state = UIDevice.current.batteryState
        return state == .charging || state == .full
    }

    var thermalIsSerious: Bool {
        ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
    }
}

struct SystemPermissions: PermissionsProviding {
    var microphone: PermissionStatus {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: .granted
        case .denied: .denied
        default: .notDetermined
        }
    }

    var speech: PermissionStatus {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: .granted
        case .denied, .restricted: .denied
        default: .notDetermined
        }
    }

    func requestMicrophone() async -> Bool { await Self.requestMicrophoneAccess() }

    nonisolated static func requestMicrophoneAccess() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func requestSpeech() async -> Bool { await Self.requestSpeechAuthorization() }

    /// `requestAuthorization` calls back on a background queue. Keeping this
    /// nonisolated (and the callback @Sendable) avoids inheriting main-actor
    /// isolation, which can stall or trap under Swift 6 runtime checks.
    nonisolated static func requestSpeechAuthorization() async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { @Sendable status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    func requestNotifications() async -> Bool { await Self.requestNotificationAccess() }

    /// Current notification permission, so a step can show "Allowed" without asking again.
    nonisolated static func notificationStatus() async -> PermissionStatus {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral: .granted
        case .denied: .denied
        default: .notDetermined
        }
    }

    nonisolated static func requestNotificationAccess() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }
}

/// "Listening paused" alerts with a Resume button. The action launches the app
/// in the foreground, which is when iOS allows the microphone to start again.
struct NotificationService: NotificationScheduling {
    nonisolated static let pausedID = "listening-paused"
    nonisolated static let category = "LISTENING_PAUSED"
    nonisolated static let resumeAction = "RESUME_LISTENING"

    func registerCategories() {
        let resume = UNNotificationAction(identifier: Self.resumeAction, title: "Resume Listening",
                                          options: [.foreground])
        let category = UNNotificationCategory(identifier: Self.category, actions: [resume], intentIdentifiers: [])
        UNUserNotificationCenter.current().setNotificationCategories([category, MinutesNotifier.category(), ProcessingNotifier.category()])
    }

    func notifyPaused(_ reason: ListeningSupervisor.PauseReason) {
        let content = UNMutableNotificationContent()
        content.title = "Listening paused"
        content.body = switch reason {
        case .interruptionNotResumable: "A call or another app used the microphone. Tap to resume."
        case .restartFailed: "OpenMic couldn't restart the microphone. Tap to resume."
        case .permissionDenied: "Microphone access is off. Turn it on in Settings to keep listening."
        case .appWasTerminated: "iOS closed OpenMic. Tap to resume listening."
        }
        content.categoryIdentifier = Self.category
        content.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: Self.pausedID, content: content, trigger: nil))
    }

    nonisolated static let stoppedID = "listening-stopped"

    func armStoppedAlert(after seconds: TimeInterval) {
        let content = UNMutableNotificationContent()
        content.title = "Listening stopped"
        content.body = "OpenMic is no longer listening. Tap to resume."
        content.categoryIdentifier = Self.category
        content.interruptionLevel = .timeSensitive
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(60, seconds), repeats: false)
        UNUserNotificationCenter.current().add(   // same id replaces the pending one
            UNNotificationRequest(identifier: Self.stoppedID, content: content, trigger: trigger))
    }

    func disarmStoppedAlert() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.stoppedID])
        center.removeDeliveredNotifications(withIdentifiers: [Self.stoppedID])
    }

    func clearPaused() {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [Self.pausedID])
        center.removePendingNotificationRequests(withIdentifiers: [Self.pausedID])
    }
}

/// Battery saver: transcribe later, only on external power.
struct BackgroundTaskScheduler: BackgroundProcessingScheduling {
    let identifier: String
    private let log = Logger(subsystem: "app.openmic", category: "background")

    func scheduleProcessing() {
        let request = BGProcessingTaskRequest(identifier: identifier)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = false   // everything is on device
        do { try BGTaskScheduler.shared.submit(request) } catch {
            log.debug("BG submit skipped: \(error.localizedDescription)")
        }
    }
}
