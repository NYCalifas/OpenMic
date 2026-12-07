import BackgroundTasks
import OpenMicCore
import SwiftData
import SwiftUI
import UserNotifications

@main
struct OpenMicApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var coordinator: RecordingCoordinator
    @State private var needsConsent: Bool
    @Environment(\.scenePhase) private var scenePhase
    private let container: ModelContainer

    init() {
        let container = Persistence.makeContainer()
        self.container = container
        let settings = SettingsStore()
        let coordinator = RecordingCoordinator(services: .live(settings: settings), context: container.mainContext)
        _coordinator = State(initialValue: coordinator)
        _needsConsent = State(initialValue: settings.needsConsent)
        AppDelegate.coordinator = coordinator

        // Must be registered before launch finishes.
        // `using: .main` delivers the launch handler on the main queue, matching the
        // main-actor isolation the closure inherits here.
        BGTaskScheduler.shared.register(forTaskWithIdentifier: RecordingCoordinator.processingTaskID,
                                        using: .main) { task in
            guard let task = task as? BGProcessingTask else { return }
            MainActor.assumeIsolated { coordinator.handleBackgroundTask(task) }
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(coordinator)
                .fullScreenCover(isPresented: $needsConsent) {
                    OnboardingView { needsConsent = false }
                        .environment(coordinator)
                }
                .task {
                    // Resume if iOS closed the app mid-listening (never before consent).
                    if !needsConsent {
                        coordinator.appLaunched(isForeground: UIApplication.shared.applicationState != .background)
                    }
                }
        }
        .modelContainer(container)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, !needsConsent { coordinator.sceneBecameActive() }
        }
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
