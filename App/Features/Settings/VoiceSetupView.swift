import OpenMicCore
import SwiftUI

/// "Your voice": a 30-second reading so OpenMic can label you as "Me".
struct VoiceSetupView: View {
    @Environment(RecordingCoordinator.self) private var coordinator
    @Environment(\.dismiss) private var dismiss
    @State private var recorder = VoiceSampleRecorder()
    @State private var phase: Phase = .ready

    enum Phase: Equatable { case ready, recording, saving, done, failed(String) }

    static let passage = """
        Hi, this is my voice. I'm setting up OpenMic so it can tell when I'm the one talking. \
        Today I might call a friend, plan a trip, or make a list for the store: milk, eggs, coffee and bread. \
        Some days are busy with meetings, and some are quiet. Either way, I want to remember what was said \
        and what I promised to do. The quick brown fox jumps over the lazy dog, and that's the end of my sample.
        """

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    header
                    Text(Self.passage)
                        .font(.title3)
                        .lineSpacing(4)
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.fill.quaternary, in: .rect(cornerRadius: 16))
                        .opacity(phase == .recording || phase == .ready ? 1 : 0.5)
                    status
                }
                .padding()
                .frame(maxWidth: 600)
                .frame(maxWidth: .infinity)
            }
            .safeAreaInset(edge: .bottom) { actionButton.padding() }
            .navigationTitle("Your Voice")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        recorder.stop()
                        dismiss()
                    }
                    .disabled(phase == .saving)
                }
            }
            .interactiveDismissDisabled(phase == .recording || phase == .saving)
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .stroke(.quaternary, lineWidth: 6)
                Circle()
                    .trim(from: 0, to: recorder.progress)
                    .stroke(.tint, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.1), value: recorder.progress)
                Image(systemName: phase == .done ? "checkmark" : "waveform")
                    .font(.system(size: 34, weight: .semibold))
                    .symbolEffect(.variableColor.iterative, isActive: phase == .recording)
                    .scaleEffect(1 + CGFloat(recorder.level) * 0.25)
            }
            .frame(width: 96, height: 96)
            .accessibilityHidden(true)
            Text(title).font(.headline)
            Text("Read the text below in your normal voice, in a quiet place.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private var title: String {
        switch phase {
        case .ready: "About 30 seconds"
        case .recording: "\(max(0, Int(VoiceSampleRecorder.duration * (1 - recorder.progress)))) s left"
        case .saving: "Learning your voice…"
        case .done: "All set"
        case .failed: "Let's try that again"
        }
    }

    @ViewBuilder private var status: some View {
        switch phase {
        case .done:
            Text("New conversations will label you as \"Me\". When you tap a speaker and choose \"This is me\", OpenMic keeps learning.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        case .failed(let message):
            Text(message).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
        default:
            Text("Your voice profile stays on this iPhone. OpenMic never stores other people's voices.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }

    @ViewBuilder private var actionButton: some View {
        switch phase {
        case .ready, .failed:
            Button { start() } label: {
                Label("Start Reading", systemImage: "mic.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
        case .recording:
            Button { recorder.stop() } label: {
                Text("Done").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .disabled(recorder.progress < 0.5)          // at least ~15 s of speech
        case .saving:
            ProgressView().controlSize(.large)
        case .done:
            Button { dismiss() } label: {
                Text("Done").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
        }
    }

    private func start() {
        phase = .recording
        coordinator.listening.suspendForDictation()     // the setup reading isn't a conversation
        Task {
            do {
                let samples: [Float]
                do {
                    samples = try await recorder.record()
                    coordinator.listening.resumeAfterDictation()
                } catch {
                    coordinator.listening.resumeAfterDictation()
                    throw error
                }
                guard samples.count >= Int(AudioFormat.sampleRate * 10) else {
                    phase = .failed("That was too short. Read for at least 15 seconds.")
                    return
                }
                phase = .saving
                try await coordinator.enrollVoice(samples: samples)
                phase = .done
            } catch OpenMicError.voiceNotHeard {
                phase = .failed("OpenMic couldn't hear your voice clearly. Try a quieter spot, a little closer to your iPhone.")
            } catch {
                phase = .failed("Couldn't record. Check that no other app is using the microphone, then try again.")
            }
        }
    }
}
