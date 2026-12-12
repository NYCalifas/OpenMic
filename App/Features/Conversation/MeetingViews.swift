import OpenMicCore
import SwiftUI

// Unscheduled meetings on the conversation screen (mockups 1 and 3, approved 2026-12-12):
// a row with the meeting's times and why OpenMic thinks so, and a sheet to split it
// out or say it wasn't a meeting.

/// "Meeting 2:05–2:41 PM · detected". A band = only part of this conversation.
struct MeetingTimesRow: View {
    let span: MeetingSpan
    let isBand: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: isBand ? "rectangle.split.3x1" : "waveform.path.ecg")
                    .foregroundStyle(.blue)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isBand ? "Meeting inside · \(span.timeRange)" : "Meeting · \(span.timeRange)")
                        .font(.subheadline.weight(.semibold))
                    Text(isBand ? "OpenMic isn't sure where it ends. Tap to split it out." : "Started: \(span.startReason)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows why OpenMic found a meeting here")
    }
}

/// Why OpenMic found a meeting, and the two fixes: split it out, or not a meeting.
struct MeetingDetailsSheet: View {
    let span: MeetingSpan
    let canSplit: Bool
    let onSplit: () -> Void
    let onNotMeeting: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent {
                        Text(span.start.formatted(date: .omitted, time: .shortened))
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Started")
                            Text(span.startReason).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    LabeledContent {
                        Text(span.end.formatted(date: .omitted, time: .shortened))
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Ended")
                            Text(span.endReason).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    LabeledContent("How sure", value: span.confidence == .high ? "Clear start and end" : "Clear start, unclear end")
                } footer: {
                    Text("Found from the transcript on this iPhone: start and closing words, people taking turns, and pauses.")
                }
                if !span.cues.isEmpty {
                    Section("Cues heard") {
                        ForEach(Array(span.cues.enumerated()), id: \.offset) { _, cue in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Circle().fill(cue.kind.color).frame(width: 9, height: 9).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("“\(cue.phrase)”")
                                    Text(cue.kind.title + (cue.fromModel ? " · by meaning" : ""))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 4)
                                Text(cue.time.formatted(date: .omitted, time: .shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section {
                    if canSplit {
                        Button("Split Into Its Own Conversation", systemImage: "rectangle.split.3x1") {
                            onSplit()
                            dismiss()
                        }
                    }
                    Button("Not a Meeting", systemImage: "cup.and.saucer") {
                        onNotMeeting()
                        dismiss()
                    }
                } footer: {
                    Text("You can tune how OpenMic finds meetings in Settings › Meetings.")
                }
            }
            .navigationTitle("Meeting Found")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

extension MeetingSpan {
    var timeRange: String {
        start.formatted(date: .omitted, time: .shortened) + "–" + end.formatted(date: .omitted, time: .shortened)
    }
}

extension MeetingCueKind {
    var color: Color {
        switch self {
        case .start: .green
        case .late: .teal
        case .nearEnd: .yellow
        case .end: .red
        }
    }
}

/// Small uppercase title with a symbol, for the Outcomes card's parts.
struct OutcomesPartTitle: View {
    let title: String
    let symbol: String

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .accessibilityAddTraits(.isHeader)
    }
}
