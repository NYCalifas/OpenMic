import OpenMicCore
import SwiftUI

/// Main screen (mockup W2): status, time, the mic in plain grey text and a big
/// Pause; To-dos and Ask flank it in the bottom toolbar. Press and hold opens
/// Pause and the mic choice (W3). Where the flag goes follows Settings ›
/// Apple Watch on iPhone (`WatchFlagStyle`); Double Tap flags in every style.
struct MainView: View {
    @Environment(WatchLink.self) private var link
    @Environment(BackupMic.self) private var backup
    @State private var showMicMenu = false
    @State private var flaggedAt: Date?

    private var snapshot: WatchSnapshot { link.snapshot }

    var body: some View {
        ScrollView {
            if backup.recorder.state != .idle {
                WatchRecordingView()
                doubleTapHint.frame(maxWidth: .infinity, alignment: .leading)
                notice
            } else {
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    if let prompt = backup.prompt(now: context.date) {
                        BackupPromptCard(prompt: prompt)
                    }
                }
                phoneStatus
            }
        }
        .navigationTitle(backup.recorder.state != .idle ? "Watch mic" : "OpenMic")
        .overlay(alignment: .center) { flagConfirmation }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                switch link.flagStyle {
                case .topButton: flagButton
                case .bigButton:
                    if backup.recorder.state != .idle { stopButton } else { pauseButton }
                case .doubleTapOnly: EmptyView()
                }
            }
            ToolbarItemGroup(placement: .bottomBar) {
                NavigationLink { TodosView() } label: { Image(systemName: "list.bullet") }
                    .accessibilityLabel("To-dos")
                if link.flagStyle == .bigButton {
                    flagButton.controlSize(.large)
                } else if backup.recorder.state != .idle {
                    stopButton.controlSize(.large)
                } else {
                    pauseButton.controlSize(.large)
                }
                NavigationLink { AskView() } label: { Image(systemName: "sparkles") }
                    .accessibilityLabel("Ask")
            }
        }
        .sheet(isPresented: $showMicMenu) { MicMenuView() }
        .onChange(of: backup.startRequested, initial: true) { _, requested in
            // "Record on Watch" on a notification: that tap opened the app.
            guard requested else { return }
            backup.startRequested = false
            backup.start()
        }
    }

    /// The iPhone's listening status (W2).
    private var phoneStatus: some View {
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
            doubleTapHint
            if let detail = snapshot.detail {
                Text(detail).font(.footnote).foregroundStyle(.orange)
            }
            if !link.hasHeardFromPhone {
                Text("Open OpenMic on your iPhone to connect.")
                    .font(.footnote).foregroundStyle(.secondary).padding(.top, 6)
            }
            notice
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onLongPressGesture { showMicMenu = true }
        .accessibilityAction(named: "Microphone options") { showMicMenu = true }
    }

    /// Double Tap flags in every style; with "Double Tap only" this hint carries the gesture.
    @ViewBuilder private var doubleTapHint: some View {
        if link.flagStyle == .doubleTapOnly {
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
    }

    @ViewBuilder private var notice: some View {
        if let notice = link.notice {
            Text(notice).font(.footnote).foregroundStyle(.orange).padding(.top, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .task(id: notice) { try? await Task.sleep(for: .seconds(3)); link.notice = nil }
        }
    }

    /// Stops the Watch backup mic (W9).
    private var stopButton: some View {
        Button {
            backup.stop()
        } label: {
            Image(systemName: "stop.fill")
        }
        .tint(.red)
        .accessibilityLabel("Stop recording on Watch")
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
    @Environment(BackupMic.self) private var backup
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
            watchRow(snapshot: snapshot)
        }
        .navigationTitle(snapshot.statusTitle)
    }

    /// Third row: the Watch's own mic as a backup while the iPhone isn't listening.
    private func watchRow(snapshot: WatchSnapshot) -> some View {
        let recording = backup.recorder.state != .idle
        return Button {
            if recording { backup.stop() } else { backup.start() }
            dismiss()
        } label: {
            HStack {
                Image(systemName: "applewatch")
                VStack(alignment: .leading) {
                    Text(recording ? "Stop Watch Mic" : "Record on Watch")
                    Text(recording || !snapshot.isListening ? "Backup when iPhone can't listen" : "iPhone is listening")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                if recording { Image(systemName: "record.circle").foregroundStyle(.red) }
            }
        }
        .disabled(!recording && snapshot.isListening)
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
