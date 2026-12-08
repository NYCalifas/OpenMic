import OpenMicCore
import SwiftUI
import WatchKit

/// W8: "iPhone stopped listening" with Record on Watch. watchOS only starts the
/// mic from a tap, so this is a button, never automatic.
struct BackupPromptCard: View {
    @Environment(BackupMic.self) private var backup
    let prompt: BackupPrompt

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "iphone")
                .font(.title3)
                .foregroundStyle(.orange)
                .frame(width: 36, height: 36)
                .background(.orange.opacity(0.25), in: Circle())
                .accessibilityHidden(true)
            Text(prompt.title).font(.headline)
            Text(prompt.detail).font(.footnote).foregroundStyle(.secondary)
            Button {
                backup.start()
            } label: {
                Label("Record on Watch", systemImage: "mic.fill")
                    .frame(maxWidth: .infinity)
            }
            .tint(.red)
            .buttonStyle(.borderedProminent)
            Button("Not now") { backup.notNow(prompt) }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        }
        .padding(.bottom, 6)
        .onAppear { WKInterfaceDevice.current().play(.notification) }
    }
}

/// W9: recording on the Watch. Timer, live level, clips waiting to sync, Stop.
struct WatchRecordingView: View {
    @Environment(BackupMic.self) private var backup
    @Environment(WatchLink.self) private var link

    private var recorder: WatchRecorder { backup.recorder }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Circle()
                    .fill(recorder.isRecording ? .red : .orange)
                    .frame(width: 10, height: 10)
                    .shadow(color: .red.opacity(recorder.isRecording ? 0.8 : 0), radius: 4)
                Text(recorder.isRecording ? "Recording" : "Paused").font(.title3.weight(.semibold))
            }
            if let since = recorder.startedAt {
                Text(since, style: .timer)
                    .font(.system(size: 34, weight: .light, design: .rounded))
                    .monospacedDigit()
            }
            LevelBars(levels: recorder.levels)
                .frame(height: 22)
                .accessibilityHidden(true)
            Text(syncLine).font(.footnote).foregroundStyle(.secondary)
            if backup.storage == .nearlyFull {
                Text("Watch storage almost full").font(.footnote).foregroundStyle(.orange)
            }
            if recorder.state == .interrupted {
                Text("A call or Siri used the mic.").font(.footnote).foregroundStyle(.orange)
                Button {
                    backup.start()
                } label: {
                    Label("Continue Recording", systemImage: "mic.fill").frame(maxWidth: .infinity)
                }
                .tint(.red)
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var syncLine: String {
        switch backup.waitingClips {
        case 0: link.isReachable ? "Synced to iPhone" : "Syncs when iPhone is in range"
        case 1: "1 clip waiting to sync"
        case let count: "\(count) clips waiting to sync"
        }
    }
}

/// Simple live waveform: one capsule per recent level.
private struct LevelBars: View {
    let levels: [Float]

    var body: some View {
        GeometryReader { proxy in
            HStack(alignment: .center, spacing: 2) {
                ForEach(levels.indices, id: \.self) { index in
                    Capsule()
                        .fill(.red)
                        .frame(height: max(4, proxy.size.height * CGFloat(levels[index])))
                }
            }
            .frame(maxHeight: .infinity)
        }
    }
}
