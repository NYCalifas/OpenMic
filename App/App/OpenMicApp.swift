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

    init() {
        container = Persistence.makeContainer()
        let settings = SettingsStore()
        coordinator = RecordingCoordinator(services: .live(settings: settings), context: container.mainContext)
        needsConsent = settings.needsConsent
        AppDelegate.coordinator = coordinator
        health.start()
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
            let session = AppSession()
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
                            session.coordinator.appLaunched(isForeground: UIApplication.shared.applicationState != .background)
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
        let session = AppSession()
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

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let content = response.notification.request.content
        if content.categoryIdentifier == MinutesNotifier.categoryID {
            let action = response.actionIdentifier
            guard action != MinutesNotifier.notNowAction, action != UNNotificationDismissActionIdentifier,
                  let raw = content.userInfo[MinutesNotifier.conversationKey] as? String,
                  let id = UUID(uuidString: raw) else { return }
            await MainActor.run {
                Self.coordinator?.minutesRequest = MinutesRequest(conversationID: id,
                                                                  sendNow: action == MinutesNotifier.sendAction)
            }
            return
        }
        guard content.categoryIdentifier == NotificationService.category else { return }
        await MainActor.run {
            guard let coordinator = Self.coordinator else { return }
            Task { await coordinator.startRecording() }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
