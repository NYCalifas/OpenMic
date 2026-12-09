import OpenMicCore
import SwiftUI

/// Fix one transcript line. Shows what speech recognition heard, with Revert.
struct SegmentEditSheet: View {
    let segment: TranscriptSegment
    let speaker: String?
    let onSave: (String) -> Void
    let onRevert: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What was said", text: $draft, axis: .vertical)
                        .lineLimit(3...10)
                        .focused($focused)
                } header: {
                    Text(speaker ?? "Transcript line")
                } footer: {
                    Text("Ask uses your fix right away. Names you correct twice are learned for future transcripts, on this iPhone only.")
                }
                if let original = segment.originalText {
                    Section("Originally heard") {
                        Text(original).foregroundStyle(.secondary)
                        Button("Revert to original", systemImage: "arrow.uturn.backward") {
                            onRevert()
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle("Edit line")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark") {
                        onSave(draft)
                        dismiss()
                    }
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft == segment.text)
                }
            }
            .onAppear {
                draft = segment.text
                focused = true
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Edit a single line of generated text (a key point).
struct TextEditSheet: View {
    let title: String
    let text: String
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(title, text: $draft, axis: .vertical).lineLimit(2...6)
                } footer: {
                    Text("Edited text is kept when the summary is updated.")
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark") {
                        onSave(draft.trimmingCharacters(in: .whitespacesAndNewlines))
                        dismiss()
                    }
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear { draft = text }
        }
        .presentationDetents([.medium])
    }
}

/// Edit or pin summary sentences. Pinned and edited sentences survive "Update summary".
struct SummaryEditSheet: View {
    let items: [SourcedText]
    let onSave: ([SourcedText]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var drafts: [SourcedText] = []

    private var sections: [SummarySection?] {
        var result: [SummarySection?] = []
        for item in drafts where !result.contains(item.section) { result.append(item.section) }
        func order(_ section: SummarySection?) -> Int { section.flatMap { SummarySection.allCases.firstIndex(of: $0) } ?? -1 }
        return result.sorted { order($0) < order($1) }
    }

    private func row(_ item: Binding<SourcedText>) -> some View {
        HStack(alignment: .firstTextBaseline) {
            TextField("Sentence", text: item.text, axis: .vertical)
            Button {
                item.wrappedValue.isPinned.toggle()
            } label: {
                Image(systemName: item.wrappedValue.isPinned ? "pin.fill" : "pin")
                    .foregroundStyle(item.wrappedValue.isPinned ? Color.accentColor : .secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(item.wrappedValue.isPinned ? "Unpin" : "Pin")
        }
        .swipeActions {
            Button("Delete", systemImage: "trash", role: .destructive) {
                drafts.removeAll { $0.id == item.wrappedValue.id }
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                // Summary sentences first, then minutes / Gist sections (Decisions, Worth remembering…).
                ForEach(sections, id: \.self) { section in
                    Section {
                        ForEach($drafts) { $item in
                            if item.section == section { row($item) }
                        }
                    } header: {
                        Text(section?.title ?? "Summary")
                    } footer: {
                        if section == sections.last {
                            Text("Pinned and edited lines are kept when the summary is updated. Swipe left to delete.")
                        }
                    }
                }
            }
            .navigationTitle("Edit summary")
            .animation(.default, value: drafts.map(\.id))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark") {
                        onSave(drafts.compactMap { draft in
                            var item = draft
                            item.text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !item.text.isEmpty else { return nil }
                            if items.first(where: { $0.id == item.id })?.text != item.text { item.isUserEdited = true }
                            return item
                        })
                        dismiss()
                    }
                }
            }
            .onAppear { drafts = items }
        }
    }
}

/// Edit a to-do: wording, who owns it, due date, or delete it.
struct TaskEditSheet: View {
    let task: TaskItem
    /// People for the owner menu (Me and Unassigned are always offered).
    let owners: [String]
    var namedIn: (String) -> [String] = { _ in [] }
    let onSave: (TaskItem) -> Void
    @Environment(RecordingCoordinator.self) private var coordinator
    @Environment(\.dismiss) private var dismiss
    @State private var addingPerson = false
    @State private var draft = TaskItem(task: "", owner: "Me")
    @State private var hasDueDate = false

    var body: some View {
        NavigationStack {
            Form {
                Section("To-do") {
                    TextField("Task", text: $draft.task, axis: .vertical).lineLimit(1...4)
                    LabeledContent("Owner") {
                        Menu {
                            OwnerMenuItems(choices: owners, selected: draft.owner,
                                           onPick: { draft.owner = $0 },
                                           onAddPerson: { addingPerson = true })
                        } label: {
                            HStack(spacing: 4) {
                                Text(ownerLabel)
                                Image(systemName: "chevron.up.chevron.down").font(.caption)
                            }
                        }
                    }
                }
                Section("Tags") {
                    ForEach(TaskTag.allCases) { tag in
                        Button {
                            if draft.tags.contains(tag) { draft.tags.removeAll { $0 == tag } } else { draft.tags.append(tag) }
                        } label: {
                            HStack {
                                Label(tag.rawValue, systemImage: tag.symbol).foregroundStyle(tag.color)
                                Spacer()
                                if draft.tags.contains(tag) { Image(systemName: "checkmark").foregroundStyle(.tint) }
                            }
                        }
                    }
                }
                Section {
                    Toggle("Due date", isOn: $hasDueDate.animation())
                    if hasDueDate {
                        DatePicker("Due", selection: Binding(get: { draft.dueDate ?? .now }, set: { draft.dueDate = $0 }),
                                   displayedComponents: .date)
                            .datePickerStyle(.graphical)
                    }
                }
                Section {
                    Button("Delete To-do", systemImage: "trash", role: .destructive) {
                        var deleted = task
                        deleted.isDeleted = true
                        onSave(deleted)
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $addingPerson) {
                AddPersonSheet(namedIn: namedIn) { person in
                    if let saved = coordinator.people.save(person) { draft.owner = saved.name }
                }
            }
            .navigationTitle("Edit To-do")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark") {
                        var updated = draft
                        updated.task = updated.task.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !hasDueDate { updated.dueDate = nil } else if updated.dueDate == nil { updated.dueDate = .now }
                        // Picking the same owner keeps the raw label ("Speaker 2"), so naming that speaker still moves it.
                        if TaskOwner.normalize(updated.owner) == TaskOwner.normalize(task.owner) { updated.owner = task.owner }
                        if updated.task != task.task || updated.owner != task.owner || updated.tags != task.tags
                            || updated.dueDate != task.dueDate { updated.isUserEdited = true }
                        onSave(updated)
                        dismiss()
                    }
                    .disabled(draft.task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                draft = task
                hasDueDate = task.dueDate != nil
            }
        }
    }

    private var ownerLabel: String {
        TaskOwner.isMe(draft.owner) ? TaskOwner.me : coordinator.people.book.label(for: draft.owner)
    }
}

// MARK: - Speaker name

/// "Who is this?": name a speaker, confirm a "Maya?" suggestion, or remember a voice.
/// Remembering someone needs the user to confirm that person agreed (biometric consent).
struct SpeakerNameSheet: View {
    let initialName: String
    /// What OpenMic thinks ("Maya"), when it's fairly but not fully sure.
    let suggestion: String?
    /// "Recognize people I name" is on in Settings.
    let canRemember: Bool
    /// Voices can only be learned while the conversation's audio exists ("Keep audio recordings").
    let hasAudio: Bool
    /// Names already remembered (consent on file).
    let remembered: [String]
    /// Of those, people whose voice isn't learned yet: the section is hidden for them.
    var consentOnly: [String] = []
    /// People you added: quick picks, and "Offer to recognize their voice" turns Remember voice on.
    var people: [Person] = []
    /// Opened because you tagged lines with this name: offer Remember voice for it.
    var offerRemember = false
    let onSave: (_ name: String, _ remember: Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var remember = false
    @State private var confirmed = false
    @FocusState private var nameFocused: Bool

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isMe: Bool { trimmed.caseInsensitiveCompare("Me") == .orderedSame }
    private var isRemembered: Bool { remembered.contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame } }
    /// Consent on file but no voice learned yet.
    private var isConsentOnly: Bool {
        consentOnly.contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
    }
    private var canSave: Bool { !remember || confirmed }

    var body: some View {
        NavigationStack {
            Form {
                if let suggestion {
                    Section {
                        Button {
                            finish(suggestion, remember: false)
                        } label: {
                            Label("Yes, it's \(suggestion)", systemImage: "checkmark.circle")
                        }
                    } footer: {
                        Text("OpenMic thinks this sounds like \(suggestion), but isn't sure.")
                    }
                }
                Section {
                    TextField("Name", text: $name)
                        .focused($nameFocused)
                        .textContentType(.name)
                        .submitLabel(.done)
                        .onSubmit { if canSave { finish(name, remember: remember) } }
                    Button("This is me", systemImage: "person.crop.circle") { finish("Me", remember: false) }
                } footer: {
                    Text("Names stay in this conversation unless you remember the voice.")
                }
                let picks = people.filter { $0.name.caseInsensitiveCompare(trimmed) != .orderedSame }
                if !picks.isEmpty {
                    Section("Your People") {
                        ForEach(picks) { person in
                            Button(person.displayName, systemImage: "person.crop.circle") { name = person.name }
                        }
                    }
                }
                // Consent is asked once per person; after that the voice is learned quietly, nothing to show.
                if canRemember, !trimmed.isEmpty, !isMe, !isConsentOnly {
                    Section {
                        if !hasAudio, !isRemembered {
                            Label("Remember \(trimmed)'s voice", systemImage: "waveform.slash")
                                .foregroundStyle(.secondary)
                        } else if isRemembered {
                            Label("OpenMic already recognizes \(trimmed)", systemImage: "waveform.badge.checkmark")
                                .foregroundStyle(.secondary)
                        } else {
                            Toggle("Remember \(trimmed)'s voice", isOn: $remember.animation())
                            if remember {
                                Button {
                                    confirmed.toggle()
                                } label: {
                                    Label {
                                        Text("I confirm \(trimmed) agreed to be recognized")
                                            .foregroundStyle(.primary)
                                    } icon: {
                                        Image(systemName: confirmed ? "checkmark.square.fill" : "square")
                                            .foregroundStyle(confirmed ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                    }
                                }
                                .accessibilityAddTraits(confirmed ? .isSelected : [])
                                .sensoryFeedback(.selection, trigger: confirmed)
                            }
                        }
                    } footer: {
                        if !hasAudio, !isRemembered {
                            Text("This conversation's audio is already deleted. Turn on \"Use voice to learn who's speaking\" in Settings to remember voices.")
                        } else if remember, !isRemembered {
                            Text("""
                                Their voice profile stays on this iPhone and labels them in future conversations. \
                                Remove it anytime in Settings › Remembered Voices.
                                """)
                        }
                    }
                }
            }
            .navigationTitle("Who Is This?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark") { finish(name, remember: remember) }
                        .disabled(!canSave)
                }
            }
            .onAppear {
                name = initialName
                if suggestion == nil { nameFocused = true }
            }
            .onChange(of: trimmed) {
                // A person added with "Offer to recognize their voice" pre-turns on Remember voice.
                // The consent checkbox is still required before anything is saved.
                let tagged = offerRemember && !trimmed.isEmpty
                    && trimmed.caseInsensitiveCompare(initialName.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
                remember = canRemember && hasAudio && !isRemembered && !isMe
                    && (tagged || people.contains { $0.wantsVoice && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame })
                confirmed = false
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func finish(_ value: String, remember: Bool) {
        onSave(value, remember && confirmed)
        dismiss()
    }
}
