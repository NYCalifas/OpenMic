import OpenMicCore
import SwiftUI

/// Main screen (mockup W2): status, time, the mic in plain grey text and a big
/// Pause; To-dos and Ask flank it in the bottom toolbar. Press and hold opens
/// Pause and the mic choice (W3). Where the flag goes follows Settings ›
/// Apple Watch on iPhone (`WatchFlagStyle`); Double Tap flags in every style.
struct MainView: View {
    @Environment(WatchLink.self) private var link
    @State private var showMicMenu = false
    @State private var flaggedAt: Date?

    private var snapshot: WatchSnapshot { link.snapshot }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Circle().fill(statusColor).frame(width: 9, height: 9)
                    Text(snapshot.statusTitle).font(.title3.weight(.semibold))
                }
                if snapshot.isListening, let since = snapshot.since {
                    Text(since, style: .timer)
                        .font(.system(size: 34, weight: .light, design: .rounded))
                        .monospacedDigit()
                }
                Text(snapshot.mic).foregroundStyle(.secondary)
                if snapshot.flagStyle == .doubleTapOnly {
                    Button(action: flag) {
                        Label("Double Tap to flag", systemImage: "flag.fill")
                            .font(.footnote)
                            .foregroundStyle(.yellow)
                    }
                    .buttonStyle(.plain)
                    .handGestureShortcut(.primaryAction)
                    .accessibilityLabel("Flag this moment")
                    .padding(.top, 2)
                }
                if let detail = snapshot.detail {
                    Text(detail).font(.footnote).foregroundStyle(.orange)
                }
                if !link.hasHeardFromPhone {
                    Text("Open OpenMic on your iPhone to connect.")
                        .font(.footnote).foregroundStyle(.secondary).padding(.top, 6)
                }
                if let notice = link.notice {
                    Text(notice).font(.footnote).foregroundStyle(.orange).padding(.top, 6)
                        .task { try? await Task.sleep(for: .seconds(3)); link.notice = nil }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onLongPressGesture { showMicMenu = true }
            .accessibilityAction(named: "Microphone options") { showMicMenu = true }
        }
        .navigationTitle("OpenMic")
        .overlay(alignment: .center) { flagConfirmation }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                switch snapshot.flagStyle {
                case .topButton: flagButton
                case .bigButton: pauseButton
                case .doubleTapOnly: EmptyView()
                }
            }
            ToolbarItemGroup(placement: .bottomBar) {
                NavigationLink { TodosView() } label: { Image(systemName: "list.bullet") }
                    .accessibilityLabel("To-dos")
                if snapshot.flagStyle == .bigButton {
                    flagButton.controlSize(.large)
                } else {
                    pauseButton.controlSize(.large)
                }
                NavigationLink { AskView() } label: { Image(systemName: "sparkles") }
                    .accessibilityLabel("Ask")
            }
        }
        .sheet(isPresented: $showMicMenu) { MicMenuView() }
    }

    private var flagButton: some View {
        Button(action: flag) {
            Image(systemName: "flag.fill")
        }
        .tint(.yellow)
        .handGestureShortcut(.primaryAction)
        .accessibilityLabel("Flag this moment")
    }

    private var pauseButton: some View {
        Button {
            link.setListening(!snapshot.wantsListening)
        } label: {
            Image(systemName: snapshot.wantsListening ? "pause.fill" : "play.fill")
        }
        .tint(snapshot.wantsListening ? .orange : .green)
        .accessibilityLabel(snapshot.wantsListening ? "Pause listening" : "Resume listening")
    }

    private func flag() {
        link.flagMoment()
        withAnimation { flaggedAt = .now }
    }

    private var statusColor: Color {
        switch snapshot.status {
        case .listening: .green
        case .recovering: .yellow
        case .paused, .interrupted: .orange
        case .idle: .gray
        }
    }

    @ViewBuilder private var flagConfirmation: some View {
        if let flaggedAt {
            Label("Flagged", systemImage: "flag.fill")
                .font(.headline)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .glassEffect(.regular.tint(.yellow.opacity(0.35)), in: .capsule)
                .transition(.scale.combined(with: .opacity))
                .task(id: flaggedAt) {
                    try? await Task.sleep(for: .seconds(1.5))
                    withAnimation { self.flaggedAt = nil }
                }
        }
    }
}

/// Press and hold (mockup W3): Pause, then iPhone or AirPods.
struct MicMenuView: View {
    @Environment(WatchLink.self) private var link
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let snapshot = link.snapshot
        List {
            Button {
                link.setListening(!snapshot.wantsListening)
                dismiss()
            } label: {
                Label(snapshot.wantsListening ? "Pause" : "Resume",
                      systemImage: snapshot.wantsListening ? "pause.fill" : "play.fill")
            }
            .foregroundStyle(snapshot.wantsListening ? .orange : .green)
            micRow(MicChoice.iPhone, available: true, snapshot: snapshot)
            micRow(MicChoice.airPods, available: snapshot.airPodsAvailable, snapshot: snapshot)
        }
        .navigationTitle(snapshot.statusTitle)
    }

    private func micRow(_ mic: MicChoice, available: Bool, snapshot: WatchSnapshot) -> some View {
        Button {
            link.setMic(mic.title)
            dismiss()
        } label: {
            HStack {
                Image(systemName: mic.symbol)
                VStack(alignment: .leading) {
                    Text(mic.title)
                    Text(available ? mic.detail : "Not connected").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                if snapshot.micChoice == mic.title { Image(systemName: "checkmark").foregroundStyle(.green) }
            }
        }
        .disabled(!available)
        .accessibilityAddTraits(snapshot.micChoice == mic.title ? .isSelected : [])
    }
}
