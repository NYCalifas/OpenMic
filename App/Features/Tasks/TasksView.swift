import OpenMicCore
import SwiftData
import SwiftUI

/// Every to-do from every conversation, in three tabs (Mine, Others, Done) grouped by date,
/// person, conversation or place. To-dos nobody owns yet get a "need an owner" card.
struct TasksView: View {
    @Environment(RecordingCoordinator.self) private var coordinator
    @Query(sort: \Conversation.startedAt, order: .reverse) private var storedConversations: [Conversation]
    /// Skips conversations deleted while on screen (reading one crashes SwiftData).
    private var conversations: [Conversation] { storedConversations.live }
    @AppStorage(SettingsKey.tasksList) private var list: TaskBoard.List = .mine
    @AppStorage(SettingsKey.tasksGrouping) private var grouping: TaskBoard.Grouping = .date
    @State private var tag: TaskTag?
    @State private var completion = CompletionController()
    /// Every to-do, read from the conversations once and kept until one of them changes.
    /// (Reading them on every update decoded every conversation's to-dos about 7 times per
    /// checkmark, toast or background save, which made the list lag.)
    @State private var entryCache = DerivedCache<[PersistentIdentifier], [TaskEntry]>()
    /// Groups, review list and tab counts, worked out once per change instead of 2-5 times
    /// per redraw.
    @State private var boardCache = DerivedCache<TaskBoardSnapshot.Key, TaskBoardSnapshot>()
    /// Owner choices for every row's Reassign menu. Each row's menu is built as the row
    /// scrolls in, and working this out read every conversation's transcript lines (to find
    /// its speakers): the stutter Javier still felt scrolling To-dos on 202612130653.
    @State private var ownerCache = DerivedCache<[PersistentIdentifier], [String]>()
    @State private var route: TaskRoute?
    @State private var editing: TaskEntry?
    @State private var reassigning: TaskEntry?
    @State private var showingNeedsOwner = false
    /// Add Person, then give them this to-do (nil = just add).
    @State private var addingPerson: AddPersonRequest?

    struct AddPersonRequest: Identifiable {
        let id = UUID()
        var entry: TaskEntry?
    }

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
                    if list != .done, !needingReview.isEmpty { needsOwnerCard }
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
                TaskEditSheet(task: entry.item, owners: owners, namedIn: namedIn) { updated in
                    update(entry) { $0 = updated }
                }
            }
            .sheet(isPresented: $showingNeedsOwner) {
                ReviewTodosSheet(entries: needingReview, owners: owners, namedIn: namedIn,
                                 onAssign: { entry, owner in assign(entry, to: owner) },
                                 onNotATodo: notATodo, onUndo: undoNotATodo)
            }
            .sheet(item: $addingPerson) { request in
                AddPersonSheet(namedIn: namedIn) { person in
                    let saved = coordinator.people.save(person)
                    if let entry = request.entry, let saved { assign(entry, to: saved.name) }
                }
            }
            .confirmationDialog("Who owns this?", isPresented: Binding(get: { reassigning != nil },
                                                                        set: { if !$0 { reassigning = nil } }),
                                titleVisibility: .visible, presenting: reassigning) { entry in
                Button(TaskOwner.me) { assign(entry, to: TaskOwner.me) }
                ForEach(owners, id: \.self) { name in
                    Button(coordinator.people.book.label(for: name)) { assign(entry, to: name) }
                }
                Button("Add Person…") { addingPerson = AddPersonRequest(entry: entry) }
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
            Button("Not a to-do", systemImage: "xmark") {
                notATodo(entry)
                completion.showUndo(message: "Removed “\(item.task)”", symbol: "xmark") { withAnimation { undoNotATodo(entry) } }
            }
            .tint(.gray)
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
                OwnerMenuItems(choices: owners, selected: item.owner,
                               onPick: { assign(entry, to: $0) },
                               onAddPerson: { addingPerson = AddPersonRequest(entry: entry) })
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
            Button("Not a To-do", systemImage: "xmark") {
                notATodo(entry)
                completion.showUndo(message: "Removed “\(item.task)”", symbol: "xmark") { withAnimation { undoNotATodo(entry) } }
            }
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
            case .others:
                ContentUnavailableView("Nothing from others", systemImage: "person.2",
                                       description: Text("When someone you've named promises something, it shows up here."))
            case .done:
                ContentUnavailableView("No completed to-dos", systemImage: "checkmark.circle.fill")
            }
        }
    }

    // MARK: Data

    private var entries: [TaskEntry] {
        let conversations = conversations
        return entryCache.value(for: conversations.modelIDs) { TaskEntry.all(in: conversations) }
    }

    private var board: TaskBoardSnapshot {
        let key = TaskBoardSnapshot.Key(ids: conversations.modelIDs, list: list, tag: tag, grouping: grouping,
                                        minute: Int(Date.now.timeIntervalSince1970 / 60))
        return boardCache.value(for: key) { TaskBoardSnapshot(entries: entries, list: list, tag: tag, grouping: grouping) }
    }

    // Checked rows stay put (pending isn't saved yet) until they slide away.
    private var groups: [TaskBoard.Group] { board.groups }

    /// People for the owner picker (Me and Unassigned are added by the menus).
    private var owners: [String] {
        let conversations = conversations
        return ownerCache.value(for: conversations.modelIDs) { coordinator.people.ownerChoices(for: conversations) }
    }

    /// No owner yet, or sounds like an idea rather than a task.
    private var needingReview: [TaskEntry] { board.needingReview }

    private var needsOwnerCard: some View {
        let count = needingReview.count
        return Button {
            showingNeedsOwner = true
        } label: {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(count == 1 ? "1 to-do to review" : "\(count) to-dos to review")
                        .font(.subheadline.weight(.semibold))
                    Text("Assign them, or remove ones that aren't to-dos")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("Review").font(.subheadline.weight(.semibold))
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
            }
            .foregroundStyle(.yellow)
            .padding(12)
            .background(.yellow.opacity(0.12), in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.yellow.opacity(0.35)))
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 0, trailing: 0))
        .accessibilityHint("Shows to-dos with no owner or that sound like ideas")
    }

    private func shortTitle(_ list: TaskBoard.List) -> String {
        let count = list == .done ? 0 : board.counts[list, default: 0]
        return count > 0 ? "\(list.title) \(count)" : list.title
    }

    private func ownerLabel(_ item: TaskItem) -> String {
        item.isMine ? TaskOwner.me : coordinator.people.book.label(for: item.owner)
    }

    private func detail(for entry: TaskEntry) -> String {
        switch grouping {
        case .conversation: ownerLabel(entry.item)
        case .person: entry.conversationTitle
        case .date, .place: ownerLabel(entry.item) + " · " + entry.conversationTitle
        }
    }

    /// Conversations where a speaker already has this name.
    private func namedIn(_ name: String) -> [String] {
        conversations.filter { conversation in
            conversation.speakerNames.values.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
        }.map(\.title)
    }

    /// Removes it and remembers it, so summaries skip similar ones.
    private func notATodo(_ entry: TaskEntry) {
        withAnimation { update(entry) { $0.isDeleted = true } }
        coordinator.learnNotATodo(entry.item.task)
    }

    private func undoNotATodo(_ entry: TaskEntry) {
        update(entry) { $0.isDeleted = false }
        coordinator.forgetNotATodo(entry.item.task)
    }

    private func assign(_ entry: TaskEntry, to owner: String) {
        withAnimation { update(entry) { $0.owner = owner; $0.isUserEdited = true; $0.needsReview = false } }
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

/// Review To-dos: each to-do with no owner (or that sounds like an idea) gets three one-tap
/// choices: It's mine, Assign…, or Not a to-do (removed, with Undo, and similar ones are skipped later).
struct ReviewTodosSheet: View {
    let entries: [TaskEntry]
    let owners: [String]
    let namedIn: (String) -> [String]
    let onAssign: (TaskEntry, String) -> Void
    let onNotATodo: (TaskEntry) -> Void
    let onUndo: (TaskEntry) -> Void
    @Environment(RecordingCoordinator.self) private var coordinator
    @Environment(\.dismiss) private var dismiss
    @State private var addingFor: TaskEntry?
    @State private var completion = CompletionController()

    var body: some View {
        NavigationStack {
            List {
                if entries.isEmpty {
                    ContentUnavailableView("All reviewed", systemImage: "checkmark.circle",
                                           description: Text("Every open to-do has an owner and looks real."))
                }
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.item.task)
                            Text(entry.conversationTitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        }
                        if TaskQuality.isVague(entry.item.task) {
                            Label("Sounds like an idea, not a task", systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(.yellow)
                        } else if entry.item.needsReview {
                            Label("Not sure this was a commitment", systemImage: "questionmark.circle.fill")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }
                        HStack(spacing: 8) {
                            if entry.item.needsReview, !entry.item.isUnassigned, !entry.item.isMine {
                                Button("Keep") { withAnimation { onAssign(entry, entry.item.owner) } }
                                    .buttonStyle(.borderedProminent)
                            } else {
                                Button("It's mine") { withAnimation { onAssign(entry, TaskOwner.me) } }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(entry.item.isMine && !entry.item.needsReview)
                            }
                            Menu("Assign…") {
                                OwnerMenuItems(choices: owners, selected: entry.item.owner,
                                               onPick: { owner in withAnimation { onAssign(entry, owner) } },
                                               onAddPerson: { addingFor = entry })
                            }
                            .buttonStyle(.bordered)
                            Button("Not a to-do", role: .destructive) { notATodo(entry) }
                                .buttonStyle(.bordered)
                        }
                        .font(.subheadline.weight(.semibold))
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button("Not a to-do", systemImage: "xmark", role: .destructive) { notATodo(entry) }
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if let undo = completion.undo {
                    UndoToast(item: undo) { completion.performUndo() }
                        .padding(.bottom, 8)
                }
            }
            .sheet(item: $addingFor) { entry in
                AddPersonSheet(namedIn: namedIn) { person in
                    if let saved = coordinator.people.save(person) { onAssign(entry, saved.name) }
                }
            }
            .navigationTitle(entries.isEmpty ? "Review To-dos" : "Review To-dos · \(entries.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func notATodo(_ entry: TaskEntry) {
        withAnimation { onNotATodo(entry) }
        completion.showUndo(message: "Removed “\(entry.item.task)”", symbol: "xmark") {
            withAnimation { onUndo(entry) }
        }
    }
}

extension TaskEntry {
    /// Every visible to-do in these conversations (decodes each conversation's to-dos once).
    @MainActor
    static func all(in conversations: [Conversation]) -> [TaskEntry] {
        conversations.flatMap { conversation in
            conversation.visibleTasks.map {
                TaskEntry(item: $0, conversationID: conversation.id, conversationTitle: conversation.title,
                          conversationDate: conversation.startedAt, placeName: conversation.placeName)
            }
        }
    }
}

/// What the To-dos tab shows for one list, tag and grouping.
struct TaskBoardSnapshot {
    struct Key: Equatable {
        var ids: [PersistentIdentifier]
        var list: TaskBoard.List
        var tag: TaskTag?
        var grouping: TaskBoard.Grouping
        /// Rebuilt at least once a minute, so Overdue, Today and snoozes move on time.
        var minute: Int
    }

    var groups: [TaskBoard.Group]
    var needingReview: [TaskEntry]
    var counts: [TaskBoard.List: Int]

    init(entries: [TaskEntry], list: TaskBoard.List, tag: TaskTag?, grouping: TaskBoard.Grouping, now: Date = .now) {
        groups = TaskBoard.groups(TaskBoard.filter(entries, list: list, tag: tag, now: now), by: grouping, list: list, now: now)
        needingReview = TaskBoard.needingReview(entries, tag: tag)
        counts = Dictionary(uniqueKeysWithValues: TaskBoard.List.allCases.map {
            ($0, TaskBoard.count(entries, list: $0, tag: tag, now: now))
        })
    }
}
