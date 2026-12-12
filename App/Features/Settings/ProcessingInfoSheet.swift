import OpenMicCore
import SwiftUI

/// Settings sections a "processing finished" notification can open.
enum SettingsAnchor: String, Hashable {
    case battery, retranscribe, transcripts, summaries, testing

    init(_ job: ProcessingNotice.Job) {
        switch job {
        case .newConversations: self = .battery
        case .retranscribe: self = .retranscribe
        case .redoAccuracy: self = .transcripts
        case .olderSummaries, .meetingCheck: self = .summaries
        }
    }
}

/// Opened from a "processing finished" notification (mockup 5, 2026-12-12):
/// what that processing is, how the run went, and a way to its setting.
struct ProcessingInfoSheet: View {
    let request: ProcessingInfoRequest
    @State private var destination: SettingsAnchor?
    @State private var showsSetting: Bool
    @Environment(\.dismiss) private var dismiss

    init(request: ProcessingInfoRequest) {
        self.request = request
        _showsSetting = State(initialValue: request.openSetting)
        _destination = State(initialValue: request.openSetting ? SettingsAnchor(request.job) : nil)
    }

    var body: some View {
        if showsSetting {
            if request.job == .meetingCheck, destination != .testing {
                // Check older conversations lives one level down, in Settings › Meetings.
                NavigationStack {
                    MeetingSettingsView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done", systemImage: "checkmark") { dismiss() }
                            }
                        }
                }
            } else {
                SettingsView(scrollTo: destination ?? SettingsAnchor(request.job))
            }
        } else {
            explanation
        }
    }

    private var explanation: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let summary = request.summary {
                        Label(summary, systemImage: "checkmark.circle")
                            .font(.subheadline)
                            .foregroundStyle(.green)
                    }
                    Text(request.job.definition)
                    if let keeps = request.job.keeps { Text(keeps) }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Where it lives").font(.footnote).textCase(.uppercase).foregroundStyle(.secondary)
                        Text(request.job.settingPath)
                    }
                    .padding(.top, 8)
                    Button {
                        open(SettingsAnchor(request.job))
                    } label: {
                        Text("Open Setting").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .padding(.top, 8)
                    Button("Notification settings") { open(.testing) }
                        .frame(maxWidth: .infinity)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .navigationTitle(request.job.name)
            .navigationBarTitleDisplayMode(.large)
        }
        .presentationDetents([.medium, .large])
    }

    private func open(_ anchor: SettingsAnchor) {
        withAnimation(.smooth) {
            destination = anchor
            showsSetting = true
        }
    }
}

/// Settings › Testing (2026-12-12): "44 of 44 conversations have completed processing."
/// A testing aid while OpenMic is in TestFlight.
struct TestingSettingsSection: View {
    @AppStorage(SettingsKey.processingNotice) private var isOn = true
    @AppStorage(SettingsKey.processingNoticeLevel) private var level: ProcessingNoticeLevel = .default

    var body: some View {
        Section {
            Toggle("Notify when processing finishes", isOn: Binding(
                get: { isOn },
                set: { wanted in
                    isOn = wanted
                    if wanted { Task { _ = await SystemPermissions.requestNotificationAccess() } }
                }))
            if isOn {
                NavigationLink {
                    ProcessingNoticeLevelView()
                } label: {
                    LabeledContent("Notify for", value: level.title)
                }
            }
        } header: {
            Text("Testing")
        } footer: {
            Text("""
                Sends one notification when transcripts, summaries, Re-transcribe or the meeting check finish, \
                like “44 of 44 conversations have completed processing.” Tap it to see what ran. \
                Runs you start yourself always notify.
                """)
        }
    }
}

/// Settings › Testing › Notify for.
struct ProcessingNoticeLevelView: View {
    @AppStorage(SettingsKey.processingNoticeLevel) private var level: ProcessingNoticeLevel = .default

    var body: some View {
        Form {
            Section {
                Picker("Notify for", selection: $level) {
                    ForEach(ProcessingNoticeLevel.allCases) { option in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option == .default ? "\(option.title) (default)" : option.title)
                            Text(option.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(option)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } footer: {
                Text("Runs you start from Settings or a conversation always notify, whatever you pick.")
            }
        }
        .navigationTitle("Notify for")
        .navigationBarTitleDisplayMode(.inline)
    }
}
