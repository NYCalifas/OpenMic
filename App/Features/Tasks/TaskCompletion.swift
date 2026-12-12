import OpenMicCore
import SwiftUI

/// Reminders-style completion: tap the circle, it fills with a check and a light
/// haptic, then after a moment the row slides away into Done, with an Undo toast.
@MainActor
@Observable
final class CompletionController {
    struct UndoItem: Identifiable {
        let id = UUID()
        let message: String
        var symbol = "checkmark.circle.fill"
        let revert: @MainActor () -> Void
    }

    static let delay: Duration = .milliseconds(1_200)
    static let undoDuration: Duration = .seconds(4)

    private(set) var pending: Set<UUID> = []
    private(set) var undo: UndoItem?
    private var timers: [UUID: Task<Void, Never>] = [:]
    private var undoTimer: Task<Void, Never>?

    func isChecked(_ item: TaskItem) -> Bool { item.isDone || pending.contains(item.id) }

    /// `commit(true)` completes, `commit(false)` reopens.
    func toggle(_ item: TaskItem, commit: @escaping @MainActor (Bool) -> Void) {
        let id = item.id
        if pending.contains(id) {                    // tapped again before it slid away
            timers[id]?.cancel()
            timers[id] = nil
            withAnimation(.snappy) { _ = pending.remove(id) }
            return
        }
        if item.isDone {                             // reopening from Done is immediate
            withAnimation { commit(false) }
            return
        }
        withAnimation(.snappy) { _ = pending.insert(id) }
        timers[id] = Task { [weak self] in
            try? await Task.sleep(for: Self.delay)
            guard let self, !Task.isCancelled else { return }
            withAnimation(.smooth) {
                commit(true)
                _ = self.pending.remove(id)
            }
            self.timers[id] = nil
            self.showUndo(message: "Completed “\(item.task)”") { withAnimation { commit(false) } }
        }
    }

    /// For one-step actions (swipe to complete, delete) that still deserve an Undo.
    func showUndo(message: String, symbol: String = "checkmark.circle.fill", revert: @escaping @MainActor () -> Void) {
        undoTimer?.cancel()
        withAnimation(.snappy) { undo = UndoItem(message: message, symbol: symbol, revert: revert) }
        undoTimer = Task { [weak self] in
            try? await Task.sleep(for: Self.undoDuration)
            guard let self, !Task.isCancelled else { return }
            withAnimation(.snappy) { self.undo = nil }
        }
    }

    func performUndo() {
        undo?.revert()
        undoTimer?.cancel()
        withAnimation(.snappy) { undo = nil }
    }
}

/// The round checkbox used everywhere a to-do appears.
struct CompletionCircle: View {
    let isChecked: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                .font(.title2)
                .foregroundStyle(isChecked ? Color.accentColor : .secondary)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: isChecked)
                .frame(minWidth: 44, minHeight: 44)          // HIG hit target
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .sensoryFeedback(trigger: isChecked) { _, checked in checked ? .impact(weight: .light) : nil }
        .accessibilityLabel(isChecked ? "Mark as not done" : "Mark as done")
    }
}

/// "Completed · Undo" capsule shown at the bottom after a to-do slides away.
struct UndoToast: View {
    let item: CompletionController.UndoItem
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.symbol).foregroundStyle(.tint)
            Text(item.message)
                .font(.subheadline)
                .lineLimit(1)
            Button("Undo", action: onUndo)
                .font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// One to-do row, shared by a conversation and the To-dos tab.
struct TaskRowView: View {
    let item: TaskItem
    let isChecked: Bool
    /// Shown under the task (e.g. owner, or "Maya · Coffee with Maya").
    var detail: String?
    var showsSourceHint = true
    let onToggle: () -> Void
    let onOpen: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            CompletionCircle(isChecked: isChecked, action: onToggle)
            Button(action: onOpen) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.task)
                            .strikethrough(isChecked)
                            .foregroundStyle(isChecked ? .secondary : .primary)
                        metadata
                    }
                    Spacer(minLength: 4)
                    if showsSourceHint, !item.sourceIDs.isEmpty {
                        Image(systemName: "text.line.first.and.arrowtriangle.forward")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .accessibilityLabel("Show in transcript")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var metadata: some View {
        HStack(spacing: 6) {
            Text(detail ?? TaskOwner.normalize(item.owner))
                .fontWeight(.semibold)
                .foregroundStyle(item.isMine && detail == nil ? Color.accentColor : .secondary)
                .lineLimit(1)
            if item.needsReview, !item.isDone {
                Label("Check", systemImage: "questionmark.circle")
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Waiting for your review")
            }
            if let due = item.dueDate {
                Label(due.formatted(.dateTime.month(.abbreviated).day()), systemImage: "calendar")
                    .foregroundStyle(due < .now && !item.isDone ? .red : .secondary)
            }
            if let snoozed = item.snoozedUntil, snoozed > .now {
                Label(snoozed.formatted(.relative(presentation: .named)), systemImage: "moon.zzz")
                    .foregroundStyle(.secondary)
            }
            ForEach(item.tags) { tag in
                Text(tag.rawValue)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(tag.color.opacity(0.15), in: .capsule)
                    .foregroundStyle(tag.color)
            }
        }
        .font(.caption)
        .labelStyle(.titleAndIcon)
    }
}

extension TaskTag {
    var color: Color {
        switch self {
        case .work: .blue
        case .personal: .purple
        case .followUp: .orange
        case .errand: .green
        }
    }

    var symbol: String {
        switch self {
        case .work: "briefcase"
        case .personal: "person"
        case .followUp: "arrowshape.turn.up.right"
        case .errand: "bag"
        }
    }
}

/// Snooze presets, like Mail and Reminders.
enum SnoozeOption: CaseIterable, Identifiable {
    case laterToday, tomorrow, nextWeek
    var id: Self { self }
    var title: String {
        switch self {
        case .laterToday: "Later Today"
        case .tomorrow: "Tomorrow"
        case .nextWeek: "Next Week"
        }
    }
    func date(from now: Date = .now, calendar: Calendar = .current) -> Date {
        switch self {
        case .laterToday:
            return now.addingTimeInterval(3 * 3_600)
        case .tomorrow:
            let day = calendar.date(byAdding: .day, value: 1, to: now) ?? now
            return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
        case .nextWeek:
            let day = calendar.date(byAdding: .day, value: 7, to: now) ?? now
            return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
        }
    }
}

/// Gear button that opens Settings as a sheet (Settings left the tab bar for To-dos).
struct SettingsButtonModifier: ViewModifier {
    @State private var showSettings = false

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { showSettings = true }
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
    }
}

extension View {
    func settingsButton() -> some View { modifier(SettingsButtonModifier()) }
}
