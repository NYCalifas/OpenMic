import BackgroundTasks
import SwiftData
import SwiftUI

@main
struct OpenMicApp: App {
    private let container: ModelContainer
    @State private var coordinator: RecordingCoordinator
    @AppStorage(SettingsKey.hasCompletedOnboarding) private var hasCompletedOnboarding = false
    @AppStorage(SettingsKey.retentionDays) private var retentionDays = 30
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let container: ModelContainer
        do {
            container = try ModelContainer(for: Conversation.self, TranscriptSegment.self,
                                           MemoryChunk.self, PendingAudio.self,
                                           BatteryTest.self, BatterySample.self, InterruptionEvent.self)
        } catch {
            fatalError("Could not create the data store: \(error)")
        }
        self.container = container
        let coordinator = RecordingCoordinator(container: container)
        _coordinator = State(initialValue: coordinator)

        // Must be registered before launch finishes.
        BGTaskScheduler.shared.register(forTaskWithIdentifier: RecordingCoordinator.processingTaskID,
                                        using: nil) { task in
            guard let task = task as? BGProcessingTask else { return }
            Task { @MainActor in coordinator.handleBackgroundTask(task) }
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(coordinator)
                .fullScreenCover(isPresented: .constant(!hasCompletedOnboarding)) {
                    OnboardingView()
                        .environment(coordinator)
                }
        }
        .modelContainer(container)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                coordinator.purge(olderThanDays: retentionDays)
                Task { await coordinator.processIfAllowed() }
            }
        }
    }
}
