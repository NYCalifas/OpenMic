import SwiftData
import SwiftUI

struct ConversationDetailView: View {
    @Bindable var conversation: Conversation
    @Environment(RecordingCoordinator.self) private var coordinator
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false
    @State private var renamingKey: String?
    @State private var nameDraft = ""
    @State private var namesChanged = false
    @State private var isUpdating = false

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(conversation.startedAt.formatted(date: .abbreviated, time: .shortened)
                         + " · " + conversation.duration.compactDuration)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if let place = conversation.placeName {
                        Label(place, systemImage: "mappin.and.ellipse")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if !conversation.summary.isEmpty {
                        Text(conversation.summary).font(.body)
                    }
                    if !conversation.topics.isEmpty {
                        HStack { ForEach(conversation.topics, id: \.self) { TopicChip(text: $0) } }
                    }
                }
                .padding(.vertical, 4)
            }

            if !conversation.speakerKeys.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(conversation.speakerKeys, id: \.self) { key in
                                Button {
                                    nameDraft = conversation.speakerNames[key] ?? ""
                                    renamingKey = key
                                } label: {
                                    Label(conversation.speakerName(for: key), systemImage: SpeakerStyle.symbol(for: conversation.speakerName(for: key)))
                                }
                                .buttonStyle(.glass)
                                .tint(SpeakerStyle.color(for: key))
                            }
                        }
                    }
                    if namesChanged {
                        Button {
                            isUpdating = true
                            Task {
                                await coordinator.resummarize(conversation)
                                isUpdating = false
                                namesChanged = false
                            }
                        } label: {
                            Label(isUpdating ? "Updating…" : "Update summary with these names", systemImage: "arrow.clockwise")
                        }
                        .disabled(isUpdating)
                    }
                } header: {
                    Text("People")
                } footer: {
                    Text("Tap a speaker to name them. Names stay in this conversation only; OpenMic doesn't store other people's voiceprints.")
                }
            }

            if !conversation.keyPoints.isEmpty {
                Section("Key points") {
                    ForEach(conversation.keyPoints, id: \.self) { point in
                        Label(point, systemImage: "sparkle")
                    }
                }
            }

            if !conversation.actionItems.isEmpty {
                Section("To-dos") {
                    ForEach(conversation.actionItems, id: \.self) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: "circle").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.task)
                                Text(item.owner)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(item.owner == "Me" ? Color.accentColor : .secondary)
                            }
                        }
                    }
                }
            }

            Section("Transcript") {
                if conversation.orderedSegments.isEmpty {
                    Text("Transcript is being prepared on device.")
                        .foregroundStyle(.secondary)
                }
                ForEach(conversation.orderedSegments) { segment in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            if let key = segment.speakerKey {
                                Text(conversation.speakerName(for: key))
                                    .fontWeight(.semibold)
                                    .foregroundStyle(SpeakerStyle.color(for: key))
                            }
                            Text(segment.startedAt, format: .dateTime.hour().minute().second())
                                .foregroundStyle(.secondary)
                        }
                        .font(.caption.monospacedDigit())
                        Text(segment.text)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .navigationTitle(conversation.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: shareText) { Image(systemName: "square.and.arrow.up") }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
            }
        }
        .alert("Who is this?", isPresented: Binding(get: { renamingKey != nil }, set: { if !$0 { renamingKey = nil } })) {
            TextField("Name", text: $nameDraft)
            Button("This is me") { saveName("Me") }
            Button("Save") { saveName(nameDraft) }
            Button("Cancel", role: .cancel) { renamingKey = nil }
        } message: {
            Text("Name this speaker for this conversation.")
        }
        .confirmationDialog("Delete this conversation?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                context.delete(conversation)
                dismiss()
            }
        } message: {
            Text("The transcript and summary will be permanently removed from this iPhone.")
        }
    }

    private func saveName(_ name: String) {
        guard let key = renamingKey else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        conversation.speakerNames[key] = trimmed.isEmpty ? nil : trimmed
        renamingKey = nil
        namesChanged = true
    }

    private var shareText: String {
        var text = "\(conversation.title)\n\(conversation.summary)\n"
        if !conversation.keyPoints.isEmpty { text += "\nKey points:\n" + conversation.keyPoints.map { "• \($0)" }.joined(separator: "\n") }
        if !conversation.actionItems.isEmpty { text += "\n\nTo-dos:\n" + conversation.actionItems.map { "• \($0.owner): \($0.task)" }.joined(separator: "\n") }
        return text
    }
}

/// Consistent per-speaker colors and symbols across the app.
enum SpeakerStyle {
    private static let palette: [Color] = [.blue, .orange, .green, .purple, .pink, .teal]

    static func color(for key: String) -> Color {
        palette[max(0, (Int(key) ?? 1) - 1) % palette.count]
    }

    static func symbol(for name: String) -> String {
        name == "Me" ? "person.crop.circle.fill" : "person.crop.circle"
    }
}
