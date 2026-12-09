import Foundation
import Observation
import OpenMicCore
import SwiftUI

/// The user's people (Add Person): names and relationships, saved on device in UserDefaults.
/// No voice data lives here; voices stay in Remembered Voices, with consent.
@MainActor
@Observable
final class PeopleStore {
    private(set) var book: PeopleBook
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: SettingsKey.peopleBook),
           let book = try? JSONDecoder().decode(PeopleBook.self, from: data) {
            self.book = book
        } else {
            self.book = PeopleBook()
        }
    }

    var people: [Person] { book.people.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending } }

    @discardableResult
    func save(_ person: Person) -> Person? {
        let saved = book.upsert(person)
        persist()
        return saved
    }

    func remove(_ id: UUID) {
        book.remove(id)
        persist()
    }

    /// Consent to recognize their voice, kept on their profile (asked once).
    @discardableResult
    func recordVoiceConsent(name: String, at date: Date = .now) -> Person? {
        let person = book.recordVoiceConsent(name: name, at: date)
        persist()
        return person
    }

    func clearVoiceConsent(_ id: UUID) {
        book.clearVoiceConsent(id)
        persist()
    }

    func removeAll() {
        book = PeopleBook()
        defaults.removeObject(forKey: SettingsKey.peopleBook)
    }

    /// Owner choices for the picker: people A–Z plus names used in conversations (never raw labels).
    func ownerChoices(for conversations: [Conversation]) -> [String] {
        var speakers: [String] = []
        var owners: [String] = []
        for conversation in conversations {
            speakers += conversation.speakerKeys.compactMap { conversation.speakerNames[$0] }
            owners += conversation.visibleTasks.map(\.owner)
        }
        return book.ownerChoices(namedSpeakers: speakers, taskOwners: owners)
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(book), forKey: SettingsKey.peopleBook)
    }
}

// MARK: - Owner menu

/// Me, People, Unassigned, Add Person…: the owner choices used by Edit To-do and Reassign.
struct OwnerMenuItems: View {
    let choices: [String]
    let selected: String?
    let onPick: (String) -> Void
    let onAddPerson: () -> Void
    @Environment(RecordingCoordinator.self) private var coordinator
    @AppStorage(SettingsKey.ownerName) private var ownerName = ""

    var body: some View {
        item(TaskOwner.me, title: ownerTitle, symbol: "person.crop.circle.fill")
        if !choices.isEmpty {
            Section("People") {
                ForEach(choices, id: \.self) { name in
                    item(name, title: coordinator.people.book.label(for: name), symbol: "person.crop.circle")
                }
            }
        }
        Section {
            item(TaskOwner.unassigned, title: TaskOwner.unassigned, symbol: "questionmark.circle")
            Button("Add Person…", systemImage: "person.crop.circle.badge.plus", action: onAddPerson)
        }
    }

    private var ownerTitle: String {
        let name = ownerName.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Me" : "Me (\(name))"
    }

    @ViewBuilder
    private func item(_ value: String, title: String, symbol: String) -> some View {
        Button {
            onPick(value)
        } label: {
            if let selected, TaskOwner.normalize(selected).caseInsensitiveCompare(value) == .orderedSame {
                Label(title, systemImage: "checkmark")
            } else {
                Label(title, systemImage: symbol)
            }
        }
    }
}

// MARK: - Add Person

/// Name, relationship and an optional "recognize their voice" wish. The voice itself is only
/// remembered later, from "Who Is This?", after the consent checkbox.
struct AddPersonSheet: View {
    var person: Person?
    var initialName = ""
    /// Conversation titles where a speaker already has this name.
    var namedIn: (String) -> [String] = { _ in [] }
    let onSave: (Person) -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKey.recognizeOthers) private var recognizeOthers = false
    @State private var name = ""
    @State private var relationship: Relationship = .other
    @State private var label = ""
    @State private var wantsVoice = false

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isValid: Bool {
        let normalized = TaskOwner.normalize(trimmed)
        return !trimmed.isEmpty && normalized != TaskOwner.me && normalized != TaskOwner.unassigned
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .textContentType(.name)
                    Picker("Relationship", selection: $relationship) {
                        ForEach(Relationship.allCases) { Text($0.title).tag($0) }
                    }
                    TextField("Shown as (optional, e.g. Wife)", text: $label)
                } footer: {
                    Text("Used next to their name, like \"Lana · Wife\". Coworkers' to-dos are tagged Work.")
                }
                Section {
                    Toggle("Offer to recognize their voice", isOn: $wantsVoice)
                } header: {
                    Text("Voice (optional)")
                } footer: {
                    if recognizeOthers {
                        Text("""
                            Next time you name them in "Who Is This?", Remember voice is turned on for you. \
                            You still confirm they agreed. Voices stay on this iPhone.
                            """)
                    } else {
                        Text("Turn on Settings › Other People › Recognize people I name to remember voices.")
                    }
                }
                let titles = isValid ? namedIn(trimmed) : []
                if !titles.isEmpty {
                    Section {
                        ForEach(titles, id: \.self) { Text($0) }
                    } header: {
                        Text("Already named in")
                    } footer: {
                        Text("Their to-dos in these conversations are already theirs.")
                    }
                }
            }
            .navigationTitle(person == nil ? "Add Person" : "Edit Person")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark") {
                        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
                        var saved = person ?? Person(name: trimmed)
                        saved.name = trimmed
                        saved.relationship = relationship
                        saved.label = label.isEmpty ? nil : label
                        saved.wantsVoice = wantsVoice
                        onSave(saved)
                        dismiss()
                    }
                    .disabled(!isValid)
                }
            }
            .onAppear {
                name = person?.name ?? initialName
                relationship = person?.relationship ?? .other
                label = person?.label ?? ""
                wantsVoice = person?.wantsVoice ?? false
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Settings › People

/// Everyone you can assign to-dos to. Removing a person keeps their to-dos (and their name on them).
struct PeopleListView: View {
    @Environment(RecordingCoordinator.self) private var coordinator
    @State private var editing: Person?
    @State private var adding = false

    var body: some View {
        List {
            if coordinator.people.people.isEmpty {
                ContentUnavailableView("No People Yet", systemImage: "person.2",
                                       description: Text("Add your partner, family, friends or coworkers to assign them to-dos."))
            }
            ForEach(coordinator.people.people) { person in
                Button {
                    editing = person
                } label: {
                    LabeledContent(person.name, value: person.relationshipTitle ?? "")
                }
                .foregroundStyle(.primary)
                .swipeActions {
                    Button("Remove", systemImage: "trash", role: .destructive) { coordinator.removePerson(person) }
                }
            }
        }
        .navigationTitle("People")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add Person", systemImage: "plus") { adding = true }
            }
        }
        .sheet(item: $editing) { person in
            AddPersonSheet(person: person) { coordinator.people.save($0) }
        }
        .sheet(isPresented: $adding) {
            AddPersonSheet { coordinator.people.save($0) }
        }
    }
}
