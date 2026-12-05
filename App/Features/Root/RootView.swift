import SwiftUI

enum AppTab: Hashable { case today, library, places, settings, ask }

/// iOS 26/27 navigation: a floating Liquid Glass tab bar that minimises on scroll,
/// a dedicated Search-role tab for "Ask", and a bottom accessory (like Music's
/// mini player) that always shows listening status and a pause control.
struct RootView: View {
    @State private var selection: AppTab = .today

    var body: some View {
        TabView(selection: $selection) {
            Tab("Today", systemImage: "waveform", value: AppTab.today) {
                TodayView()
            }
            Tab("Library", systemImage: "text.bubble", value: AppTab.library) {
                LibraryView()
            }
            Tab("Places", systemImage: "map", value: AppTab.places) {
                PlacesView()
            }
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                SettingsView()
            }
            Tab("Ask", systemImage: "sparkle.magnifyingglass", value: AppTab.ask, role: .search) {
                AskView()
            }
        }
        // Tab bar on iPhone; becomes a sidebar on wide layouts (iPhone Duo inner display, iPad).
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            ListeningAccessory()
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
            Button {
                Task { await coordinator.toggleRecording() }
            } label: {
                Image(systemName: coordinator.isRecording ? "pause.fill" : "mic.fill")
                    .contentTransition(.symbolEffect(.replace))
            }
            .accessibilityLabel(coordinator.isRecording ? "Pause listening" : "Start listening")
        }
        .padding(.horizontal)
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
