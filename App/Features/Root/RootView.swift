import OpenMicCore
import SwiftUI

enum AppTab: Hashable { case today, library, places, tasks, ask }

/// Cross-tab navigation (e.g. Today's tiles open To-dos or Library).
@MainActor
@Observable
final class AppRouter {
    var tab: AppTab = .today
    /// Library shows only today's conversations until the filter is cleared.
    var libraryTodayOnly = false

    func openMyTodos() {
        UserDefaults.standard.set(TaskBoard.List.mine.rawValue, forKey: SettingsKey.tasksList)
        tab = .tasks
    }

    func openTodaysConversations() {
        libraryTodayOnly = true
        tab = .library
    }
}

/// iOS 26/27 navigation: a floating Liquid Glass tab bar that minimises on scroll,
/// an "Ask" tab with a chat-style composer, and a bottom accessory (like Music's
/// mini player) that always shows listening status and a pause control.
struct RootView: View {
    @State private var router = AppRouter()
    @Environment(RecordingCoordinator.self) private var coordinator

    var body: some View {
        TabView(selection: $router.tab) {
            Tab("Today", systemImage: "waveform", value: AppTab.today) {
                TodayView()
            }
            Tab("Library", systemImage: "text.bubble", value: AppTab.library) {
                LibraryView()
            }
            Tab("Places", systemImage: "map", value: AppTab.places) {
                PlacesView()
            }
            Tab("To-dos", systemImage: "checklist", value: AppTab.tasks) {
                TasksView()
            }
            Tab("Ask", systemImage: "sparkle.magnifyingglass", value: AppTab.ask) {
                AskView()
            }
        }
        // Tab bar on iPhone; becomes a sidebar on wide layouts (iPhone Duo inner display, iPad).
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            ListeningAccessory()
        }
        .environment(router)
        .sheet(item: Binding(get: { coordinator.minutesRequest }, set: { coordinator.minutesRequest = $0 })) { request in
            MinutesReviewSheet(request: request)
        }
        .sheet(item: Binding(get: { coordinator.processingInfoRequest },
                             set: { coordinator.processingInfoRequest = $0 })) { request in
            ProcessingInfoSheet(request: request)
        }
    }
}

/// Compact status + control that lives above the tab bar on every screen.
struct ListeningAccessory: View {
    @Environment(RecordingCoordinator.self) private var coordinator

    var body: some View {
        HStack(spacing: 12) {
            StatusDot(active: coordinator.isRecording, capturing: coordinator.status == .capturingSpeech)

            VStack(alignment: .leading, spacing: 0) {
                Text(statusTitle).font(.subheadline.weight(.semibold))
                if let since = coordinator.listeningSince {
                    Text(since, style: .timer)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if coordinator.isRecording {
                // Which mic is in use: plain secondary text, no chip (press and hold to change).
                Text(coordinator.activeMic.title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
                    .accessibilityLabel("Microphone: \(coordinator.activeMic.title)")
            }
            Button {
                Task { await coordinator.toggleRecording() }
            } label: {
                Image(systemName: coordinator.isRecording ? "pause.fill" : "mic.fill")
                    .contentTransition(.symbolEffect(.replace))
            }
            .accessibilityLabel(coordinator.isRecording ? "Pause listening" : "Start listening")
        }
        .padding(.horizontal)
        .contentShape(.contextMenuPreview, Capsule())
        .contextMenu { menu }
        .accessibilityHint("Press and hold for microphone options")
    }

    /// Press-and-hold menu: pause/resume, then the mic choice.
    @ViewBuilder private var menu: some View {
        Button(coordinator.isRecording ? "Pause Listening" : "Start Listening",
               systemImage: coordinator.isRecording ? "pause.fill" : "mic.fill") {
            Task { await coordinator.toggleRecording() }
        }
        Section("Microphone") {
            ForEach(MicChoice.allCases, id: \.self) { choice in
                Button {
                    coordinator.switchMic(to: choice)
                } label: {
                    Label {
                        Text(choice == .airPods ? (coordinator.route.headsetName ?? choice.title) : choice.title)
                        Text(choice == .airPods && !coordinator.route.headsetConnected ? "Not connected" : choice.detail)
                    } icon: {
                        Image(systemName: coordinator.micChoice == choice ? "checkmark" : choice.symbol)
                    }
                }
                .disabled(choice == .airPods && !coordinator.route.headsetConnected && coordinator.micChoice != .airPods)
            }
        }
    }

    private var statusTitle: String {
        switch coordinator.status {
        case .idle: "Not listening"
        case .listening: "Listening"
        case .capturingSpeech: "Capturing conversation"
        case .recovering: "Reconnecting…"
        case .interrupted: "Paused by a call or app"
        case .paused: "Paused. Tap to resume"
        }
    }
}

struct StatusDot: View {
    var active: Bool
    var capturing: Bool

    var body: some View {
        Image(systemName: "circle.fill")
            .font(.system(size: 10))
            .foregroundStyle(active ? (capturing ? Color.red : Color.orange) : Color.secondary)
            .symbolEffect(.pulse, isActive: capturing)
            .accessibilityHidden(true)
    }
}
