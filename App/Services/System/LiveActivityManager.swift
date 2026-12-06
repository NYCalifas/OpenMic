import ActivityKit
import Foundation
import os

/// Keeps one "Listening" Live Activity (Lock Screen + Dynamic Island) in step with
/// the listening state. It must be started while the app is in the foreground,
/// which is when the user starts listening.
@MainActor
final class LiveActivityManager {
    private var activity: Activity<ListeningActivityAttributes>?
    private var lastState: ListeningActivityAttributes.ContentState?
    private let log = Logger(subsystem: "app.openmic", category: "live-activity")

    init() {
        // Reattach to an activity left from a previous run.
        activity = Activity<ListeningActivityAttributes>.activities.first
    }

    /// `wantsListening == false` ends the activity.
    func update(wantsListening: Bool, isListening: Bool, since: Date?, mic: String, airPodsAvailable: Bool) {
        guard wantsListening else { end(); return }
        let state = ListeningActivityAttributes.ContentState(isListening: isListening, since: since ?? .now,
                                                             mic: mic, airPodsAvailable: airPodsAvailable)
        guard state != lastState else { return }
        lastState = state
        let content = ActivityContent(state: state, staleDate: nil)
        if let activity {
            let id = activity.id
            Task { await Self.update(id: id, content: content) }
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        do {
            activity = try Activity.request(attributes: ListeningActivityAttributes(), content: content)
        } catch {
            log.error("Live Activity not started: \(error.localizedDescription)")   // e.g. app in background
        }
    }

    func end() {
        lastState = nil
        guard let activity else { return }
        self.activity = nil
        let id = activity.id
        Task { await Self.end(id: id) }
    }

    // Activity isn't Sendable: pass its id and look it up off the main actor.
    private nonisolated static func update(id: String, content: ActivityContent<ListeningActivityAttributes.ContentState>) async {
        await Activity<ListeningActivityAttributes>.activities.first { $0.id == id }?.update(content)
    }

    private nonisolated static func end(id: String) async {
        await Activity<ListeningActivityAttributes>.activities.first { $0.id == id }?.end(nil, dismissalPolicy: .immediate)
    }
}
