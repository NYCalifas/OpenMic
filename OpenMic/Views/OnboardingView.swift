import AVFoundation
import SwiftUI
import UserNotifications

/// Explicit, informed consent before any recording (App Store Guideline 2.5.14,
/// and good practice under GDPR / US state recording laws).
struct OnboardingView: View {
    @AppStorage(SettingsKey.hasCompletedOnboarding) private var hasCompletedOnboarding = false
    @State private var acknowledged = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 72))
                    .foregroundStyle(.tint)
                    .symbolEffect(.breathe)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)

                Text("Remember every conversation")
                    .font(.largeTitle.bold())
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 20) {
                    Feature(symbol: "mic.badge.plus", title: "Listens only when you choose",
                            text: "You start and pause listening. The orange dot shows whenever the mic is on.")
                    Feature(symbol: "lock.iphone", title: "Private by design",
                            text: "Speech is transcribed and summarized on this iPhone. Audio is deleted after transcription.")
                    Feature(symbol: "sparkle.magnifyingglass", title: "Ask your day",
                            text: "Find what was said, decided or promised, with links to the moment.")
                    Feature(symbol: "person.2.wave.2", title: "Respect others",
                            text: "Some places require everyone's consent to record. Tell people when OpenMic is listening.")
                }

                Toggle(isOn: $acknowledged) {
                    Text("I understand I'm responsible for following recording laws where I use OpenMic.")
                        .font(.subheadline)
                }
                .toggleStyle(.switch)

                Button {
                    Task {
                        _ = await AVAudioApplication.requestRecordPermission()
                        _ = try? await UNUserNotificationCenter.current()
                            .requestAuthorization(options: [.alert, .sound])
                        hasCompletedOnboarding = true
                    }
                } label: {
                    Text("Continue").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(!acknowledged)
            }
            .padding(24)
        }
        .interactiveDismissDisabled()
    }
}

private struct Feature: View {
    let symbol: String
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}
