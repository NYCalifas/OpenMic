import ActivityKit
import Foundation
import os

/// Keeps one "Listening" Live Activity (Lock Screen + Dynamic Island) in step with
/// the listening state. It must be started while the app is in the foreground,
/// which is when the user starts listening.
///
/// Pausing keeps the card, in orange, so the user can see they're paused and
/// resume from the Lock Screen. It goes away when the user swipes it off, or
/// when iOS ends it (Live Activities last about 8 hours).
@MainActor
final class LiveActivityManager {
    private var activity: Activity<ListeningActivityAttributes>?
    private var lastState: ListeningActivityAttributes.ContentState?
    private let log = Logger(subsystem: "app.openmic", category: "live-activity")
    /// iOS ends a Live Activity after about 8 hours; mark it stale then.
    static let maxPausedDuration: TimeInterval = 8 * 3600

    init() {
        // Reattach to an activity left from a previous run (it may be a paused card).
        if let existing = Activity<ListeningActivityAttributes>.activities.first(where: { $0.activityState == .active || $0.activityState == .stale }) {
            activity = existing
            lastState = existing.content.state
        }
    }

    /// `wantsListening == false` (the user paused) keeps an existing card in its
    /// paused look; it never starts a new one.
    func update(wantsListening: Bool, isListening: Bool, since: Date?, mic: String, airPodsAvailable: Bool) {
        dropIfEnded()
        let state: ListeningActivityAttributes.ContentState
        var staleDate: Date?
        if wantsListening {
            state = .init(isListening: isListening, since: since ?? .now, mic: mic,
                          airPodsAvailable: airPodsAvailable, pausedAt: nil)
        } else {
            guard activity != nil else { return }
            let pausedAt = lastState?.pausedAt ?? .now
            state = .init(isListening: false, since: lastState?.since ?? pausedAt, mic: mic,
                          airPodsAvailable: airPodsAvailable, pausedAt: pausedAt)
            staleDate = pausedAt.addingTimeInterval(Self.maxPausedDuration)
        }
        guard state != lastState else { return }
        lastState = state
        let content = ActivityContent(state: state, staleDate: staleDate)
        if let activity {
            let id = activity.id
            Task { await Self.update(id: id, content: content) }
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { lastState = nil; return }
        do {
            activity = try Activity.request(attributes: ListeningActivityAttributes(), content: content)
        } catch {
            lastState = nil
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

    /// The user swiped the card away (or iOS ended it): forget it, so the next
    /// Start shows a fresh one.
    private func dropIfEnded() {
        guard let activity, activity.activityState == .ended || activity.activityState == .dismissed else { return }
        self.activity = nil
        lastState = nil
    }

    // Activity isn't Sendable: pass its id and look it up off the main actor.
    private nonisolated static func update(id: String, content: ActivityContent<ListeningActivityAttributes.ContentState>) async {
        await Activity<ListeningActivityAttributes>.activities.first { $0.id == id }?.update(content)
    }

    private nonisolated static func end(id: String) async {
        await Activity<ListeningActivityAttributes>.activities.first { $0.id == id }?.end(nil, dismissalPolicy: .immediate)
    }
}
