import OpenMicCore
import SwiftUI

/// Settings › Meetings (mockup 4, approved 2026-12-12): finding meetings that aren't on
/// the calendar, and the numbers behind it. Defaults: Balanced, 45 s quiet after closing
/// words, 3 min without, typical lengths 30 and 60 min.
struct MeetingSettingsView: View {
    @Environment(RecordingCoordinator.self) private var coordinator
    @AppStorage(SettingsKey.meetingSettings) private var stored = Data()
    @State private var backfillCount = 0
    @State private var backfilling: (done: Int, total: Int)?

    private static let lengthChoices = [15, 20, 25, 30, 45, 50, 60, 90, 120]

    private var settings: MeetingSettings {
        (try? JSONDecoder().decode(MeetingSettings.self, from: stored)) ?? MeetingSettings()
    }

    private func update(_ change: (inout MeetingSettings) -> Void) {
        var value = settings
        change(&value)
        value.typicalLengths = MeetingSettings.cleanLengths(value.typicalLengths)
        stored = (try? JSONEncoder().encode(value)) ?? Data()
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<MeetingSettings, Value>) -> Binding<Value> {
        Binding(get: { settings[keyPath: keyPath] }, set: { value in update { $0[keyPath: keyPath] = value } })
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: binding(\.findMeetings)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Find unscheduled meetings")
                        Text("Uses voices, pauses and what's said, on this iPhone").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if settings.findMeetings {
                    Toggle(isOn: binding(\.splitBeforeAfter)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Split chat before and after")
                            Text("A clear meeting gets its own conversation").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: {
                Text("""
                    Calendar meetings are found from your calendar. For the rest, OpenMic listens for start words \
                    ("Can everyone hear me?", "Let's get started"), closing words ("Thanks, everyone", "I'll send the notes"), \
                    people trading turns, and pauses. A meeting it's less sure of stays in its conversation with a one-tap Split.
                    """)
            }

            if settings.findMeetings {
                Section {
                    Picker("How sure", selection: binding(\.sensitivity)) {
                        ForEach(MeetingSensitivity.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("How sure before calling it a meeting")
                } footer: {
                    Text(settings.sensitivity.detail)
                }

                Section {
                    Picker("After closing words", selection: binding(\.quietAfterClosing)) {
                        ForEach(MeetingSettings.quietAfterClosingChoices, id: \.self) { Text(Self.label($0)).tag($0) }
                    }
                    Picker("No closing words heard", selection: binding(\.quietWithoutClosing)) {
                        ForEach(MeetingSettings.quietWithoutClosingChoices, id: \.self) { Text(Self.label($0)).tag($0) }
                    }
                } header: {
                    Text("Quiet that ends a meeting")
                } footer: {
                    Text("Shorter pauses inside a meeting (a break, screen sharing) don't split it.")
                }

                Section {
                    ForEach(Self.lengthChoices, id: \.self) { minutes in
                        Button {
                            update { value in
                                if value.typicalLengths.contains(minutes) {
                                    value.typicalLengths.removeAll { $0 == minutes }
                                } else {
                                    value.typicalLengths.append(minutes)
                                }
                            }
                        } label: {
                            HStack {
                                Text("\(minutes) min").foregroundStyle(.primary)
                                Spacer()
                                if settings.typicalLengths.contains(minutes) {
                                    Image(systemName: "checkmark").foregroundStyle(.tint)
                                }
                            }
                        }
                        .accessibilityAddTraits(settings.typicalLengths.contains(minutes) ? .isSelected : [])
                    }
                } header: {
                    Text("Typical meeting lengths")
                } footer: {
                    Text("Closing words near these marks count more, which also helps split back-to-back meetings.")
                }

                Section {
                    if let backfilling {
                        HStack {
                            Text("Checking \(backfilling.done) of \(backfilling.total)…")
                            Spacer()
                            ProgressView()
                        }
                        .foregroundStyle(.secondary)
                    } else if backfillCount > 0 {
                        Button("Check \(backfillCount) Older \(backfillCount == 1 ? "Conversation" : "Conversations")") {
                            Task {
                                await coordinator.findMeetingsInOlderConversations { done, total in backfilling = (done, total) }
                                backfilling = nil
                                backfillCount = coordinator.meetingBackfillCount()
                            }
                        }
                    } else {
                        LabeledContent("Older conversations", value: "All checked")
                    }
                } header: {
                    Text("Older conversations")
                } footer: {
                    Text("""
                        OpenMic does this by itself after an update, a few at a time (all at once while charging). \
                        Finds meetings in conversations that still have a transcript, splits them out, and rewrites their \
                        Outcomes (decisions, action items, follow-ups). Your pins, edits and checked-off to-dos are kept. \
                        To also redo the words from kept audio, use Settings › Transcripts › Re-transcribe first.
                        """)
                }
                .task { backfillCount = coordinator.meetingBackfillCount() }
            }
        }
        .navigationTitle("Meetings")
    }

    private static func label(_ seconds: TimeInterval) -> String {
        seconds < 60 ? "\(Int(seconds)) sec" : seconds.truncatingRemainder(dividingBy: 60) == 0
            ? "\(Int(seconds / 60)) min" : "\(Int(seconds / 60)) min \(Int(seconds.truncatingRemainder(dividingBy: 60))) sec"
    }
}
