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
    /// Bumped when returning from the Settings app, so statuses are read again.
    @State private var refreshID = 0
    @Environment(\.scenePhase) private var scenePhase
    /// Set when a permission prompt didn't answer in time.
    @State private var timedOut: OnboardingFlow.Step?

    /// Permission prompts normally answer in under a second once the user taps;
    /// past this, something is wrong (e.g. the Simulator's speech service).
    private static let permissionTimeout: Double = 20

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
        .task(id: refreshID) {
            // Show "Allowed" for permissions iOS already has (e.g. from an earlier install),
            // since iOS won't show its prompt again for those.
            switch await SystemPermissions.notificationStatus() {
            case .granted: notificationsGranted = true
            case .denied: notificationsGranted = false
            case .notDetermined: break
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // Back from the Settings app: the user may have turned something on or off.
            guard phase == .active else { return }
            syncPermissionAnswers()
            coordinator.location.refreshAuthorization()
            refreshID += 1
        }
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
                           status: permissions.microphone, isRequesting: isRequesting,
                           timedOut: timedOut == .microphone) {
                await request(.microphone) {
                    let granted = await withTimeout(seconds: Self.permissionTimeout) {
                        await SystemPermissions.requestMicrophoneAccess()
                    }
                    if let granted { flow.answers.microphoneGranted = granted }
                    return granted != nil
                }
            }
        case .speech:
            PermissionStep(symbol: "text.bubble.fill", title: "Speech recognition",
                           text: "Turns speech into text on this iPhone.",
                           status: flow.answers.speechSkipped ? .notDetermined : permissions.speech,
                           isRequesting: isRequesting,
                           timedOut: timedOut == .speech) {
                await request(.speech) {
                    let granted = await withTimeout(seconds: Self.permissionTimeout) {
                        await SystemPermissions.requestSpeechAuthorization()
                    }
                    if let granted { flow.answers.speechGranted = granted }
                    return granted != nil
                }
            }
            if !flow.answers.speechGranted {
                Button("Skip for Now") {
                    flow.answers.speechSkipped = true
                    flow.advance()
                }
                .buttonStyle(.borderless)
                .padding(.top, 8)
                Text("You can turn it on later in Settings. OpenMic will ask again before transcribing.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            #if targetEnvironment(simulator)
            Label("""
                In the Simulator, speech permission and on-device models can be unavailable. \
                Use Today › ••• › Load sample day to explore the app.
                """, systemImage: "info.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 8)
            #endif
        case .notifications:
            PermissionStep(symbol: "bell.badge.fill", title: "Notifications (optional)",
                           text: "So you know if a call or iOS pauses listening, with a button to resume.",
                           status: notificationsGranted.map { $0 ? .granted : .denied } ?? .notDetermined,
                           isRequesting: isRequesting,
                           timedOut: timedOut == .notifications) {
                await request(.notifications) {
                    let granted = await withTimeout(seconds: Self.permissionTimeout) {
                        await SystemPermissions.requestNotificationAccess()
                    }
                    if let granted { notificationsGranted = granted }
                    return granted != nil
                }
            }
        case .location:
            PermissionStep(symbol: "mappin.and.ellipse", title: "Places (optional)",
                           text: "Tag where each conversation happened, using low-power location. Places stay on this iPhone. You can turn this on later in Settings.",
                           status: locationStatus, isRequesting: false,
                           actionTitle: "Turn On Places",
                           grantedDetail: "Location: \(coordinator.location.permissionLabel)") {
                coordinator.location.enable()
            }
            if locationStatus == .granted, !coordinator.location.canTagInBackground {
                Text("iOS may later ask whether to allow \"Always\", so places are noted while your iPhone is locked.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 8)
            }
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

    /// Runs a permission request; `work` returns false if it timed out.
    private func request(_ step: OnboardingFlow.Step, _ work: () async -> Bool) async {
        isRequesting = true
        timedOut = nil
        if !(await work()) { timedOut = step }
        isRequesting = false
    }

    /// Places is "allowed" only when iOS permits location and the Places switch is on.
    /// If iOS already allowed it (earlier install), tapping Turn On Places shows no prompt.
    private var locationStatus: PermissionStatus {
        let location = coordinator.location
        if location.isDenied { return .denied }
        return location.isAuthorized && location.isEnabled ? .granted : .notDetermined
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
    var timedOut = false
    /// Button title when not asked yet; defaults to "Allow <title>".
    var actionTitle: String?
    /// Extra line under "Allowed", e.g. "Location: While Using".
    var grantedDetail: String?
    let request: () async -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        StepHeader(symbol: symbol, title: title, text: text)
        if timedOut, status == .notDetermined, !isRequesting {
            Label("iOS didn't respond. Try again, or skip and turn it on later in Settings.",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.orange)
                .multilineTextAlignment(.center)
                .padding(.bottom, 8)
        }
        switch status {
        case .granted:
            VStack(spacing: 4) {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.headline)
                if let grantedDetail {
                    Text(grantedDetail).font(.footnote).foregroundStyle(.secondary)
                }
            }
        case .denied:
            VStack(spacing: 12) {
                Label("Turned off", systemImage: "xmark.circle.fill")
                    .foregroundStyle(.orange)
                    .font(.headline)
                Text("iOS only asks once. To allow it, open Settings and turn it on for OpenMic.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.glass)
            }
        case .notDetermined:
            Button { Task { await request() } } label: {
                if isRequesting {
                    ProgressView()
                } else {
                    Text(timedOut ? "Try Again" : actionTitle ?? "Allow \(title.replacingOccurrences(of: " (optional)", with: ""))")
                }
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
