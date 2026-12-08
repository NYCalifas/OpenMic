import EventKit
import Foundation
import OpenMicCore

/// Reads (never writes) the user's calendar on device, so a conversation during a
/// scheduled event is summarized as meeting minutes with its title and attendees.
/// Opt-in from Settings › Summaries.
@MainActor
final class CalendarService: CalendarProviding {
    private let store = EKEventStore()
    private let settings: SettingsStore

    init(settings: SettingsStore) { self.settings = settings }

    var isEnabled: Bool {
        settings.defaults.bool(forKey: SettingsKey.calendarMeetings)
            && EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    static var isDenied: Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        return status == .denied || status == .restricted
    }

    func requestAccess() async -> Bool {
        (try? await store.requestFullAccessToEvents()) ?? false
    }

    func event(overlapping start: Date, _ end: Date) -> CalendarMatch? {
        guard isEnabled else { return nil }
        let predicate = store.predicateForEvents(withStart: start.addingTimeInterval(-3600),
                                                 end: end.addingTimeInterval(3600), calendars: nil)
        let candidates = store.events(matching: predicate).filter { !$0.isAllDay && $0.availability != .free }
        let best = candidates.max { overlap($0, start, end) < overlap($1, start, end) }
        guard let best, overlap(best, start, end) > 0 else { return nil }
        return CalendarMatch(title: best.title ?? "Meeting", start: best.startDate, end: best.endDate,
                             attendees: (best.attendees ?? []).filter { !$0.isCurrentUser }.compactMap(\.name),
                             location: best.location.flatMap { $0.isEmpty ? nil : $0 },
                             nextOccurrence: nextOccurrence(of: best))
    }

    private func overlap(_ event: EKEvent, _ start: Date, _ end: Date) -> TimeInterval {
        min(end, event.endDate).timeIntervalSince(max(start, event.startDate))
    }

    /// The next time a repeating event happens (within 60 days), for "Next meeting".
    private func nextOccurrence(of event: EKEvent) -> Date? {
        guard event.hasRecurrenceRules else { return nil }
        let from = event.endDate.addingTimeInterval(60)
        let predicate = store.predicateForEvents(withStart: from, end: from.addingTimeInterval(60 * 86_400), calendars: [event.calendar])
        return store.events(matching: predicate)
            .filter { $0.calendarItemIdentifier == event.calendarItemIdentifier }
            .map(\.startDate)
            .min()
    }
}
