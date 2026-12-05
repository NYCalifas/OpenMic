import OpenMicCore
import SwiftUI

/// First-run flow: explain, get informed consent, then ask for each permission
/// in context (Apple HIG: request at the moment the benefit is clear).
///
/// Consent is recorded with its version and date (`SettingsStore.recordConsent`),
/// so a material change to the terms re-prompts users (App Store 5.1.1, 2.5.14;
/// GDPR Art. 7 "demonstrable consent").
struct OnboardingView: View {
    var onFinish: () -> Void

    @Environment(RecordingCoordinator.self) private var coordinator
    @AppStorage(SettingsKey.intelligenceProvider) private var provider: IntelligenceProvider = .onDevice
    @State private var flow = OnboardingFlow()
    @State private var isRequesting = false
    @State private var notificationsGranted: Bool?

    private let permissions = SystemPermissions()
    private let settings = SettingsStore()

    var body: some View {
        VStack(spacing: 0) {
            ProgressView(value: flow.progress)
                .padding(.horizontal, 24)
                .padding(.top, 12)
                .accessibilityLabel("Setup progress")

            ScrollView {
                content
                    .padding(24)
                    .frame(maxWidth: 560)          // readable width on iPhone Duo's inner display
                    .frame(maxWidth: .infinity)
                    .id(flow.step)
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                            removal: .opacity))
            }
            .scrollBounceBehavior(.basedOnSize)

            controls
                .padding(24)
                .frame(maxWidth: 560)
        }
        .animation(.smooth, value: flow.step)
        .interactiveDismissDisabled()
        .onAppear { syncPermissionAnswers() }
    }

    // MARK: Steps

    @ViewBuilder private var content: some View {
        switch flow.step {
        case .welcome:
            StepHeader(symbol: "waveform.circle.fill", title: "Remember every conversation",
                       text: "OpenMic listens when you choose, transcribes on this iPhone, and lets you ask what was said, decided or promised.")
        case .privacy:
            StepHeader(symbol: "lock.iphone", title: "Private by design", text: nil)
            VStack(alignment: .leading, spacing: 20) {
                Feature(symbol: "iphone", title: "Audio stays on your iPhone",
                        text: "Speech is transcribed on device. Audio is deleted after processing unless you choose to keep it.")
                Feature(symbol: "waveform.slash", title: "Silence is never saved",
                        text: "Only speech is captured. The orange dot shows whenever the microphone is on.")
                Feature(symbol: "person.2.wave.2", title: "Speakers stay anonymous",
                        text: "Other voices are labeled Speaker 2, Speaker 3. No voiceprints of other people are stored.")
                Feature(symbol: "cloud", title: "Cloud AI is optional",
                        text: "Summaries run on device by default. If you turn on Private Cloud Compute, only text is sent, never audio.")
            }
        case .consent:
            StepHeader(symbol: "hand.raised.fill", title: "Recording is your responsibility",
                       text: "Many places, including several US states and the EU, require everyone's permission before a conversation is recorded.")
            VStack(alignment: .leading, spacing: 16) {
                Toggle("I'll follow the recording laws where I use OpenMic, and get consent when required.",
                       isOn: $flow.answers.acknowledgedRecordingLaws)
                Toggle("I won't use OpenMic to record people secretly.",
                       isOn: $flow.answers.acknowledgedNoSecretRecording)
                Toggle("I'm 18 or older.", isOn: $flow.answers.isAdult)
            }
            .font(.subheadline)
            .padding()
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
        case .microphone:
            PermissionStep(symbol: "mic.fill", title: "Microphone",
                           text: "Needed to hear conversations. OpenMic only listens after you tap Start.",
                           status: permissions.microphone, isRequesting: isRequesting) {
                await request { flow.answers.microphoneGranted = await permissions.requestMicrophone() }
            }
        case .speech:
            PermissionStep(symbol: "text.bubble.fill", title: "Speech recognition",
                           text: "Turns speech into text on this iPhone.",
                           status: permissions.speech, isRequesting: isRequesting) {
                await request { flow.answers.speechGranted = await permissions.requestSpeech() }
            }
        case .notifications:
            PermissionStep(symbol: "bell.badge.fill", title: "Notifications (optional)",
                           text: "So you know if a call or iOS pauses listening, with a button to resume.",
                           status: notificationsGranted.map { $0 ? .granted : .denied } ?? .notDetermined,
                           isRequesting: isRequesting) {
                await request { notificationsGranted = await permissions.requestNotifications() }
            }
        case .location:
            StepHeader(symbol: "mappin.and.ellipse", title: "Places (optional)",
                       text: "Tag where each conversation happened, using low-power location. Places stay on this iPhone. You can turn this on later in Settings.")
            Button("Turn On Places") { coordinator.location.enable() }
                .buttonStyle(.glass)
                .disabled(coordinator.location.isEnabled)
        case .intelligence:
            StepHeader(symbol: "sparkles", title: "Summaries",
                       text: "Choose where summaries and answers are generated. Audio never leaves your iPhone either way.")
            Picker("AI provider", selection: $provider) {
                ForEach(IntelligenceProvider.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(provider == .onDevice
                 ? "Free and offline. Best for shorter conversations."
                 : "Larger model for long meetings. Text is processed by Apple and not stored.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .done:
            StepHeader(symbol: "checkmark.circle.fill", title: "You're all set",
                       text: "Tap Start Listening on the Today tab whenever you want OpenMic to listen.")
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            if flow.step != .welcome, flow.step != .done {
                Button("Back") { flow.back() }
                    .buttonStyle(.glass)
                    .controlSize(.large)
            }
            Button {
                if flow.step == .done { finish() } else { flow.advance() }
            } label: {
                Text(primaryTitle).frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(!flow.canContinue || isRequesting)
        }
    }

    private var primaryTitle: String {
        switch flow.step {
        case .welcome: "Get Started"
        case .consent: "I Agree"
        case .notifications, .location: "Continue"
        case .done: "Start Using OpenMic"
        default: "Continue"
        }
    }

    // MARK: Actions

    private func request(_ work: () async -> Void) async {
        isRequesting = true
        await work()
        isRequesting = false
    }

    private func syncPermissionAnswers() {
        flow.answers.microphoneGranted = permissions.microphone == .granted
        flow.answers.speechGranted = permissions.speech == .granted
    }

    private func finish() {
        settings.recordConsent()
        onFinish()
    }
}

// MARK: - Pieces

private struct StepHeader: View {
    let symbol: String
    let title: String
    let text: String?

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 64))
                .foregroundStyle(.tint)
                .symbolEffect(.breathe)
                .accessibilityHidden(true)
            Text(title)
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
            if let text {
                Text(text)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }
}

private struct PermissionStep: View {
    let symbol: String
    let title: String
    let text: String
    let status: PermissionStatus
    let isRequesting: Bool
    let request: () async -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        StepHeader(symbol: symbol, title: title, text: text)
        switch status {
        case .granted:
            Label("Allowed", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.headline)
        case .denied:
            VStack(spacing: 12) {
                Label("Turned off", systemImage: "xmark.circle.fill")
                    .foregroundStyle(.orange)
                    .font(.headline)
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.glass)
            }
        case .notDetermined:
            Button { Task { await request() } } label: {
                if isRequesting { ProgressView() } else { Text("Allow \(title.replacingOccurrences(of: " (optional)", with: ""))") }
            }
            .buttonStyle(.glass)
            .controlSize(.large)
        }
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
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    OnboardingView {}
        .environment(RecordingCoordinator.preview)
}
