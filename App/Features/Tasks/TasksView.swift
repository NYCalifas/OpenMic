import OpenMicCore
import SwiftData
import SwiftUI

/// Every to-do from every conversation, in smart lists (Mine, Waiting on Others,
/// Upcoming, Done), grouped by date, person, conversation or place.
struct TasksView: View {
    @Environment(RecordingCoordinator.self) private var coordinator
    @Query(sort: \Conversation.startedAt, order: .reverse) private var storedConversations: [Conversation]
    /// Skips conversations deleted while on screen (reading one crashes SwiftData).
    private var conversations: [Conversation] { storedConversations.live }
    @AppStorage(SettingsKey.tasksList) private var list: TaskBoard.List = .mine
    @AppStorage(SettingsKey.tasksGrouping) private var grouping: TaskBoard.Grouping = .date
    @State private var tag: TaskTag?
    @State private var completion = CompletionController()
    @State private var route: TaskRoute?
    @State private var editing: TaskEntry?
    @State private var reassigning: TaskEntry?

    struct TaskRoute: Hashable {
        let conversation: Conversation
        let taskID: UUID
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("List", selection: $list.animation()) {
                        ForEach(TaskBoard.List.allCases) { Text(shortTitle($0)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                ForEach(groups) { group in
                    Section {
                        ForEach(group.entries) { entry in
                            row(entry)
                        }
                    } header: {
                        Text(group.title)
                    }
                }
            }
            .overlay { emptyState }
            .overlay(alignment: .bottom) {
                if let undo = completion.undo {
                    UndoToast(item: undo) { completion.performUndo() }
                        .padding(.bottom, 8)
                }
            }
            .navigationTitle(list == .mine ? "My To-dos" : list.title)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { optionsMenu }
            }
            .settingsButton()
            .navigationDestination(item: $route) { route in
                ConversationDetailView(conversation: route.conversation, focusTaskID: route.taskID)
            }
            .sheet(item: $editing) { entry in
                TaskEditSheet(task: entry.item, owners: owners) { updated in
                    update(entry) { $0 = updated }
                }
            }
            .confirmationDialog("Who owns this?", isPresented: Binding(get: { reassigning != nil },
                                                                        set: { if !$0 { reassigning = nil } }),
                                titleVisibility: .visible, presenting: reassigning) { entry in
                ForEach(owners, id: \.self) { name in
                    Button(name) { update(entry) { $0.owner = name; $0.isUserEdited = true } }
                }
            }
        }
    }

    // MARK: Rows

    private func row(_ entry: TaskEntry) -> some View {
        let item = entry.item
        return TaskRowView(item: item, isChecked: completion.isChecked(item), detail: detail(for: entry)) {
            completion.toggle(item) { done in update(entry) { $0.isDone = done } }
        } onOpen: {
            if let conversation = conversation(for: entry) { route = TaskRoute(conversation: conversation, taskID: item.id) }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button(item.isDone ? "Reopen" : "Complete", systemImage: item.isDone ? "arrow.uturn.backward" : "checkmark") {
                let done = !item.isDone
                withAnimation { update(entry) { $0.isDone = done } }
                if done {
                    completion.showUndo(message: "Completed “\(item.task)”") { withAnimation { update(entry) { $0.isDone = false } } }
                }
            }
            .tint(.green)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button("Delete", systemImage: "trash", role: .destructive) { delete(entry) }
            Button("Snooze", systemImage: "moon.zzz") { snooze(entry, .tomorrow) }
                .tint(.indigo)
            Button("Reassign", systemImage: "person.crop.circle.badge.questionmark") { reassigning = entry }
                .tint(.orange)
        }
        .contextMenu {
            Button("Show in Conversation", systemImage: "text.line.first.and.arrowtriangle.forward") {
                if let conversation = conversation(for: entry) { route = TaskRoute(conversation: conversation, taskID: item.id) }
            }
            Button("Edit", systemImage: "pencil") { editing = entry }
            Menu("Snooze", systemImage: "moon.zzz") {
                ForEach(SnoozeOption.allCases) { option in
                    Button(option.title) { snooze(entry, option) }
                }
                if item.snoozedUntil != nil {
                    Button("Unsnooze") { update(entry) { $0.snoozedUntil = nil } }
                }
            }
            Menu("Reassign", systemImage: "person.crop.circle") {
                ForEach(owners, id: \.self) { name in
                    Button(name) { update(entry) { $0.owner = name; $0.isUserEdited = true } }
                }
            }
            Menu("Tags", systemImage: "tag") {
                ForEach(TaskTag.allCases) { tag in
                    Toggle(tag.rawValue, isOn: Binding(
                        get: { item.tags.contains(tag) },
                        set: { on in
                            update(entry) {
                                if on { $0.tags.append(tag) } else { $0.tags.removeAll { $0 == tag } }
                                $0.isUserEdited = true
                            }
                        }))
                }
            }
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) { delete(entry) }
        }
    }

    private var optionsMenu: some View {
        Menu {
            Picker("Group By", selection: $grouping.animation()) {
                ForEach(TaskBoard.Grouping.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            Picker("Tag", selection: $tag.animation()) {
                Text("All Tags").tag(TaskTag?.none)
                ForEach(TaskTag.allCases) { Label($0.rawValue, systemImage: $0.symbol).tag(TaskTag?.some($0)) }
            }
            .pickerStyle(.menu)
        } label: {
            Label("View Options", systemImage: tag == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
        }
    }

    @ViewBuilder private var emptyState: some View {
        if groups.isEmpty {
            switch list {
            case .mine:
                ContentUnavailableView("Nothing on your plate", systemImage: "checkmark.circle",
                                       description: Text("Things you commit to in conversations show up here."))
            case .waiting:
                ContentUnavailableView("Not waiting on anyone", systemImage: "person.2",
                                       description: Text("When someone promises you something, it shows up here."))
            case .upcoming:
                ContentUnavailableView("Nothing scheduled", systemImage: "calendar",
                                       description: Text("To-dos with a due date or snooze show up here."))
            case .done:
                ContentUnavailableView("No completed to-dos", systemImage: "checkmark.circle.fill")
            }
        }
    }

    // MARK: Data

    private var entries: [TaskEntry] {
        conversations.flatMap { conversation in
            conversation.visibleTasks.map {
                TaskEntry(item: $0, conversationID: conversation.id, conversationTitle: conversation.title,
                          conversationDate: conversation.startedAt, placeName: conversation.placeName)
            }
        }
    }

    private var groups: [TaskBoard.Group] {
        // Checked rows stay put (pending isn't saved yet) until they slide away.
        TaskBoard.groups(TaskBoard.filter(entries, list: list, tag: tag), by: grouping, list: list)
    }

    private var owners: [String] {
        var names = ["Me"]
        for conversation in conversations {
            for key in conversation.speakerKeys {
                let name = conversation.speakerName(for: key)
                if !name.hasPrefix("Speaker "), !names.contains(name) { names.append(name) }
            }
            for task in conversation.visibleTasks where !names.contains(task.owner) { names.append(task.owner) }
        }
        return names
    }

    private func shortTitle(_ list: TaskBoard.List) -> String {
        let count = list == .done ? 0 : TaskBoard.count(entries, list: list)
        let title = list == .waiting ? "Waiting" : list.title
        return count > 0 ? "\(title) \(count)" : title
    }

    private func detail(for entry: TaskEntry) -> String {
        switch grouping {
        case .conversation: entry.item.isMine ? "Me" : entry.item.owner
        case .person: entry.conversationTitle
        case .date, .place: (entry.item.isMine ? "Me" : entry.item.owner) + " · " + entry.conversationTitle
        }
    }

    private func conversation(for entry: TaskEntry) -> Conversation? {
        conversations.first { $0.id == entry.conversationID }
    }

    private func update(_ entry: TaskEntry, _ change: (inout TaskItem) -> Void) {
        guard let conversation = conversation(for: entry) else { return }
        coordinator.updateTask(entry.id, in: conversation, change)
    }

    private func delete(_ entry: TaskEntry) {
        withAnimation { update(entry) { $0.isDeleted = true } }
        completion.showUndo(message: "Deleted “\(entry.item.task)”", symbol: "trash") {
            withAnimation { update(entry) { $0.isDeleted = false } }
        }
    }

    private func snooze(_ entry: TaskEntry, _ option: SnoozeOption) {
        let until = option.date()
        withAnimation { update(entry) { $0.snoozedUntil = until } }
        completion.showUndo(message: "Snoozed until \(until.formatted(.relative(presentation: .named)))", symbol: "moon.zzz") {
            withAnimation { update(entry) { $0.snoozedUntil = nil } }
        }
    }
}
