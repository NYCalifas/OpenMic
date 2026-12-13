import OpenMicCore
import SwiftUI

/// Settings › Transcription engine and Re-transcribe (mockup 1, approved 2026-12-09).
/// One choice covers new conversations and Re-transcribe, so the engines can be compared.
struct TranscriptionEngineSection: View {
    @Environment(RecordingCoordinator.self) private var coordinator
    @AppStorage(SettingsKey.transcriptionEngine) private var engine: TranscriptionEngine = .default
    @State private var model = WhisperModelStore.shared
    @State private var candidates = 0
    @State private var queued = 0
    @State private var confirmDeleteModel = false
    /// Delete audio after (Settings › Privacy). Re-transcribe needs kept audio.
    let keepsAudio: Bool

    var body: some View {
        Section {
            Picker("Transcription engine", selection: $engine) {
                ForEach(TranscriptionEngine.allCases) { option in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(option.title)
                        Text(option.detail).font(.caption).foregroundStyle(.secondary)
                        if option == .whisper { modelStatus.font(.caption).foregroundStyle(.secondary) }
                    }
                    .tag(option)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .onChange(of: engine) { _, new in
                if new == .whisper, case .notDownloaded = model.state { model.download() }
            }
            whisperActions
        } header: {
            Text("Transcription engine")
        } footer: {
            Text(engineFooter)
        }
        .confirmationDialog("Delete the Whisper model?", isPresented: $confirmDeleteModel, titleVisibility: .visible) {
            Button("Delete Model", role: .destructive) {
                model.delete()
                engine = .apple
            }
        } message: {
            Text("Frees about \(WhisperModelInfo.approximateMegabytes) MB. New conversations use Apple until you download it again.")
        }

        Section {
            // Bug 2026-12-13: "Re-transcribing… 100%" next to "29 waiting" read as stuck. Now it names
            // the conversation, the step and its part, and the bar only fills when that one is done.
            if let running = coordinator.retranscribing {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(running.headline)
                        Spacer()
                        Text(running.fraction, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: running.fraction)
                    Text(running.detail).font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            if waiting > 0 {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(coordinator.retranscribing == nil ? "\(waiting) waiting" : "\(waiting) more after this one")
                        Text("Runs while charging").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Cancel", role: .cancel) {
                        coordinator.cancelAllRetranscribes()
                        refresh()
                    }
                }
            } else if coordinator.retranscribing == nil {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Re-transcribe kept audio")
                        Text(candidates == 0 ? "No conversations with audio" : "\(candidates) \(candidates == 1 ? "conversation" : "conversations") · runs while charging")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Start") {
                        coordinator.requestRetranscribeAll()
                        refresh()
                    }
                    .disabled(candidates == 0)
                }
            }
        } header: {
            Text("Re-transcribe")
        } footer: {
            Text(keepsAudio
                 ? "Keeps your edited lines, speaker names and pins. Redoes the summary, to-dos and search. Undo is on each conversation."
                 : "Needs audio. Set Privacy › Delete audio after to 7 days or longer, and conversations from then on can be re-transcribed.")
        }
        .id(SettingsAnchor.retranscribe)
        .task { refresh() }
        .onChange(of: coordinator.retranscribing?.id) { refresh() }
    }

    @ViewBuilder private var modelStatus: some View {
        switch model.state {
        case .notDownloaded: Text("Download · about \(WhisperModelInfo.approximateMegabytes) MB, Wi-Fi")
        case .downloading(let fraction): Text("Downloading… \(Int(fraction * 100))%")
        case .ready(let bytes): Text("Downloaded · \(bytes.formatted(.byteCount(style: .file)))")
        case .failed(let reason): Text(reason)
        }
    }

    @ViewBuilder private var whisperActions: some View {
        switch model.state {
        case .notDownloaded where engine == .whisper, .failed:
            Button("Download Whisper (\(WhisperModelInfo.approximateMegabytes) MB)") { model.download() }
        case .downloading(let fraction):
            HStack {
                ProgressView(value: fraction)
                Button("Cancel", role: .cancel) { model.cancel() }
            }
        case .ready:
            Button("Delete Whisper Model", role: .destructive) { confirmDeleteModel = true }
        default:
            EmptyView()
        }
    }

    private var engineFooter: String {
        var text = "Used for new conversations and for Re-transcribe. Whisper is slower and uses more battery; Re-transcribe waits for the charger. "
        if engine == .whisper, !model.isReady {
            text += "Until Whisper is downloaded, Apple keeps transcribing. "
        }
        return text + "Everything runs on this iPhone; only the model is downloaded, audio never leaves it."
    }

    /// Conversations still waiting, not counting the one in progress.
    private var waiting: Int { max(queued - (coordinator.retranscribing == nil ? 0 : 1), 0) }

    private func refresh() {
        candidates = coordinator.retranscribeCandidates().count
        queued = coordinator.retranscribeQueueCount()
        model.refresh()
    }
}
