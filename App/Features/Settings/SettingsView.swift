import OpenMicCore
import SwiftUI

struct SettingsView: View {
    @Environment(RecordingCoordinator.self) private var coordinator
    @AppStorage(SettingsKey.processingMode) private var mode: ProcessingMode = .live
    @AppStorage(SettingsKey.keepAudio) private var keepAudio = false
    @AppStorage(SettingsKey.retentionDays) private var retentionDays = 30
    @AppStorage(SettingsKey.conversationGapSeconds) private var gap = 120.0
    @AppStorage(SettingsKey.vadSensitivity) private var sensitivity = 0.5
    @AppStorage(SettingsKey.intelligenceProvider) private var provider: IntelligenceProvider = .onDevice
    @AppStorage(SettingsKey.locationTagging) private var locationOn = false
    @State private var confirmDeleteAll = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Processing", selection: $mode) {
                        ForEach(ProcessingMode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowSeparator(.hidden)
                    Text(mode.detail).font(.footnote).foregroundStyle(.secondary)
                    NavigationLink {
                        BatteryTestView()
                    } label: {
                        LabeledContent("Battery test results",
                                       value: coordinator.batteryLogger.isRunning ? "Running" : "")
                    }
                } header: {
                    Text("Battery")
                }

                Section("Listening") {
                    VStack(alignment: .leading) {
                        Text("Voice sensitivity")
                        Slider(value: $sensitivity, in: 0...1) {
                            Text("Voice sensitivity")
                        } minimumValueLabel: {
                            Image(systemName: "speaker.wave.1")
                        } maximumValueLabel: {
                            Image(systemName: "speaker.wave.3")
                        }
                    }
                    Picker("New conversation after", selection: $gap) {
                        Text("1 min of silence").tag(60.0)
                        Text("2 min of silence").tag(120.0)
                        Text("5 min of silence").tag(300.0)
                    }
                }

                Section {
                    Toggle("Tag conversations with location", isOn: Binding(
                        get: { locationOn },
                        set: { $0 ? coordinator.location.enable() : coordinator.location.disable() }))
                    if locationOn {
                        LabeledContent("Permission", value: coordinator.location.canTagInBackground ? "Always" : "While Using")
                    }
                } header: {
                    Text("Location")
                } footer: {
                    Text("Uses low-power place detection, not continuous GPS. Choose \"Always\" so places are noted while your iPhone is locked. Locations never leave this iPhone.")
                }

                Section {
                    Toggle("Keep audio recordings", isOn: $keepAudio)
                    Picker("Delete conversations after", selection: $retentionDays) {
                        Text("7 days").tag(7)
                        Text("30 days").tag(30)
                        Text("1 year").tag(365)
                        Text("Never").tag(0)
                    }
                    Button("Delete everything", role: .destructive) { confirmDeleteAll = true }
                } header: {
                    Text("Privacy")
                } footer: {
                    Text("By default only text is kept: audio is deleted right after it's transcribed. Everything stays on this iPhone.")
                }

                Section {
                    Picker("Summaries & answers", selection: $provider) {
                        ForEach(IntelligenceProvider.allCases) { Text($0.title).tag($0) }
                    }
                    LabeledContent("Transcription", value: "On device")
                    LabeledContent("Speaker labels", value: "On device")
                    LabeledContent("In use now", value: ModelFactory.isAvailable ? ModelFactory.effective.title : "Unavailable")
                    if let reason = ModelFactory.unavailableReason {
                        Text(reason).font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Intelligence")
                } footer: {
                    Text(provider == .privateCloud
                         ? "Transcript text is processed by Apple Private Cloud Compute for richer summaries. Audio never leaves this iPhone. Apple can't see or keep your data."
                         : "Everything is processed on this iPhone. Works offline.")
                }

                Section {
                    Text("""
                        Recording laws differ by place. Some US states and many countries require everyone's \
                        consent. Let people know when OpenMic is listening, and pause it where recording isn't appropriate.
                        """)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Your responsibility")
                }
            }
            .navigationTitle("Settings")
            .confirmationDialog("Delete all conversations?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
                Button("Delete Everything", role: .destructive) { coordinator.deleteEverything() }
            } message: {
                Text("This permanently removes every transcript, summary and audio file. This can't be undone.")
            }
        }
    }
}
