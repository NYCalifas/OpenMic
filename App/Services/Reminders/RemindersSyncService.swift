import EventKit
import Foundation
import OpenMicCore

/// Apple Reminders sync through EventKit. Opt-in from Settings. Only the user's own
/// to-dos ("Me") go to an "OpenMic" list; checking one off in either app syncs back.
/// Reminders stores data in the user's own account (iCloud when enabled), not ours.
@MainActor
final class RemindersSyncService: RemindersSyncing {
    private let store = EKEventStore()
    private let settings: SettingsStore

    init(settings: SettingsStore) { self.settings = settings }

    var isEnabled: Bool {
        settings.defaults.bool(forKey: SettingsKey.remindersSync)
            && EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
    }

    static var isDenied: Bool {
        let status = EKEventStore.authorizationStatus(for: .reminder)
        return status == .denied || status == .restricted
    }

    /// Asks for Reminders access (iOS shows the permission prompt once).
    func requestAccess() async -> Bool {
        (try? await store.requestFullAccessToReminders()) ?? false
    }

    func push(_ item: TaskItem, notes: String) -> String? {
        let existing = item.reminderID.flatMap { store.calendarItem(withIdentifier: $0) as? EKReminder }
        // Not ours anymore (deleted, or reassigned to someone else), or still waiting for review: remove it.
        guard item.isMine, !item.isDeleted, !item.needsReview else {
            if let existing { try? store.remove(existing, commit: true) }
            return nil
        }
        guard let reminder = existing ?? makeReminder(notes: notes) else { return nil }
        var dirty = existing == nil
        if reminder.title != item.task { reminder.title = item.task; dirty = true }
        if reminder.isCompleted != item.isDone { reminder.isCompleted = item.isDone; dirty = true }
        let due = (item.dueDate ?? item.snoozedUntil).map {
            Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: $0)
        }
        if reminder.dueDateComponents != due {
            reminder.dueDateComponents = due
            dirty = true
        }
        if dirty {
            do {
                try store.save(reminder, commit: true)
            } catch {
                return item.reminderID
            }
        }
        return reminder.calendarItemIdentifier
    }

    func isCompleted(reminderID: String) -> Bool? {
        (store.calendarItem(withIdentifier: reminderID) as? EKReminder)?.isCompleted
    }

    // MARK: List

    private func makeReminder(notes: String) -> EKReminder? {
        guard let list = openMicList() else { return nil }
        let reminder = EKReminder(eventStore: store)
        reminder.calendar = list
        reminder.notes = notes
        return reminder
    }

    /// The "OpenMic" list, created on first use in the user's default Reminders account.
    private func openMicList() -> EKCalendar? {
        if let id = settings.defaults.string(forKey: SettingsKey.remindersListID),
           let list = store.calendar(withIdentifier: id) {
            return list
        }
        if let named = store.calendars(for: .reminder).first(where: { $0.title == "OpenMic" && $0.allowsContentModifications }) {
            settings.defaults.set(named.calendarIdentifier, forKey: SettingsKey.remindersListID)
            return named
        }
        guard let source = store.defaultCalendarForNewReminders()?.source else { return nil }
        let list = EKCalendar(for: .reminder, eventStore: store)
        list.title = "OpenMic"
        list.source = source
        do {
            try store.saveCalendar(list, commit: true)
        } catch {
            return nil
        }
        settings.defaults.set(list.calendarIdentifier, forKey: SettingsKey.remindersListID)
        return list
    }
}
