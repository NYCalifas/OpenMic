import BackgroundTasks
import OpenMicCore
import SwiftData
import SwiftUI
import UserNotifications

/// The database, settings and coordinator. Built only once the device has been
/// unlocked since its last restart, because iOS keeps app files locked until then.
@MainActor
final class AppSession {
    let container: ModelContainer
    let coordinator: RecordingCoordinator
    let needsConsent: Bool
    /// Apple's MetricKit reports (why iOS stopped the app, CPU, memory, hangs). Started here,
    /// after the first unlock, because it saves to app files.
    let health = MetricKitCollector()
    /// Notices when the last run disappeared while on screen (memory or freeze, no report).
    let runMonitor: RunMonitor

    /// `isActive`: the app is already on screen (it was opened before the first unlock was noticed).
    init(isActive: Bool) {
        runMonitor = RunMonitor(isActive: isActive)
        container = Persistence.makeContainer()
        let settings = SettingsStore()
        #if DEBUG
        PerfLibrary.seedIfRequested(into: container.mainContext)   // Instruments runs: launch with -perfLibrary
        #endif
        coordinator = RecordingCoordinator(services: .live(settings: settings), context: container.mainContext)
        needsConsent = settings.needsConsent
        AppDelegate.coordinator = coordinator
        health.start()
        runMonitor.start { [health] in health.recordFound($0) }
    }
}

@main
struct OpenMicApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var session: AppSession?
    @State private var needsConsent = false
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // After a restart, Places can wake the app before the first unlock. Then the
        // database and settings are still locked: opening them would look like a new
        // install (setup shown again) or a broken database. Wait for the unlock instead.
        if ProtectedData.isAvailable {
            let session = AppSession(isActive: false)      // launching: not on screen yet
            _session = State(initialValue: session)
            _needsConsent = State(initialValue: session.needsConsent)
        }

        // Must be registered before launch finishes.
        // `using: .main` delivers the launch handler on the main queue, matching the
        // main-actor isolation the closure inherits here.
        BGTaskScheduler.shared.register(forTaskWithIdentifier: RecordingCoordinator.processingTaskID,
                                        using: .main) { task in
            guard let task = task as? BGProcessingTask else { return }
            MainActor.assumeIsolated {
                if let coordinator = AppDelegate.coordinator {
                    coordinator.handleBackgroundTask(task)
                } else {
                    task.setTaskCompleted(success: false)      // still locked; iOS will try again
                }
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            if let session {
                RootView()
                    .environment(session.coordinator)
                    .environment(session.health)
                    .modelContainer(session.container)
                    .fullScreenCover(isPresented: $needsConsent) {
                        OnboardingView { needsConsent = false }
                            .environment(session.coordinator)
                    }
                    .onReceive(NotificationCenter.default.publisher(
                        for: UIDevice.batteryStateDidChangeNotification)) { _ in
                        session.coordinator.chargerChanged()      // waiting Re-transcribes start on the charger
                    }
                    .task {
                        // Resume if iOS closed the app mid-listening (never before consent).
                        await session.coordinator.recoverSetAsideStores()
                        if !needsConsent {
                            await session.coordinator.appLaunched { UIApplication.shared.applicationState != .background }
                        }
                    }
            } else {
                Color(.systemBackground)
                    .ignoresSafeArea()
                    .task { openSessionIfUnlocked() }
                    .onReceive(NotificationCenter.default.publisher(
                        for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                        openSessionIfUnlocked()
                    }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                session?.coordinator.sceneMovedToBackground()
                return
            }
            guard phase == .active else { return }
            if let session {
                if !needsConsent { session.coordinator.sceneBecameActive() }
            } else {
                openSessionIfUnlocked()
            }
        }
    }

    private func openSessionIfUnlocked() {
        guard session == nil, ProtectedData.isAvailable else { return }
        let session = AppSession(isActive: UIApplication.shared.applicationState == .active)
        needsConsent = session.needsConsent
        self.session = session
    }
}

/// Handles the "Resume Listening" notification action.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    @MainActor static weak var coordinator: RecordingCoordinator?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    // UIKit requires a notification's completion handler to run on the main thread.
    // The `async` versions of these methods let Swift call it from a background thread,
    // which crashed build 202612092221 (SIGABRT after tapping a notification).
    // These completion-handler versions always call it on the main thread.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let content = response.notification.request.content
        let category = content.categoryIdentifier
        let action = response.actionIdentifier
        let conversationID = (content.userInfo[MinutesNotifier.conversationKey] as? String).flatMap(UUID.init(uuidString:))
        let job = (content.userInfo[ProcessingNoticeAction.jobKey] as? String).flatMap(ProcessingNotice.Job.init(rawValue:))
        let summary = content.userInfo[ProcessingNoticeAction.summaryKey] as? String
        let done = MainThreadCompletion(completionHandler)
        Task { @MainActor in
            if category == ProcessingNoticeAction.category {
                Self.handleProcessing(job: job, summary: summary, action: action)
                done.call()
                return
            }
            Self.handleResponse(category: category, action: action, conversationID: conversationID)
            done.call()
        }
    }

    /// Tap or What's this? shows the explanation; Open Setting goes to the setting.
    @MainActor private static func handleProcessing(job: ProcessingNotice.Job?, summary: String?, action: String) {
        guard let job, action != UNNotificationDismissActionIdentifier else { return }
        coordinator?.processingInfoRequest = ProcessingInfoRequest(
            job: job, summary: summary, openSetting: action == ProcessingNoticeAction.openSetting)
    }

    @MainActor private static func handleResponse(category: String, action: String, conversationID: UUID?) {
        if category == MinutesNotifier.categoryID {
            guard action != MinutesNotifier.notNowAction, action != UNNotificationDismissActionIdentifier,
                  let id = conversationID else { return }
            coordinator?.minutesRequest = MinutesRequest(conversationID: id,
                                                         sendNow: action == MinutesNotifier.sendAction)
            return
        }
        guard category == NotificationService.category, let coordinator else { return }
        Task { await coordinator.startRecording() }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler:
                                                @escaping (UNNotificationPresentationOptions) -> Void) {
        // iOS calls this on the main thread; answer right away on the same thread.
        completionHandler([.banner, .sound])
    }
}

/// Carries UIKit's completion handler into a main-actor task. It is only ever called on the main actor.
private struct MainThreadCompletion: @unchecked Sendable {
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @MainActor func call() { handler() }
}
