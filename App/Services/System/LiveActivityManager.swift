import ActivityKit
import Foundation
import OpenMicCore
import os

/// The few ActivityKit calls the manager needs, behind a protocol so tests can
/// check the Lock Screen card against the recorder without a device.
@MainActor
protocol LiveActivityHost: AnyObject, Sendable {
    var areActivitiesEnabled: Bool { get }
    /// OpenMic cards on screen now (active or stale).
    func liveCards() -> [(id: String, state: ListeningActivityAttributes.ContentState)]
    /// Starts a card (only works while the app is in the foreground). Returns its id.
    func request(_ state: ListeningActivityAttributes.ContentState, staleDate: Date?) throws -> String
    func update(id: String, state: ListeningActivityAttributes.ContentState, staleDate: Date?) async
    func end(id: String) async
}

/// Keeps exactly one "Listening" Live Activity (Lock Screen + Dynamic Island) in
/// step with the recorder.
///
/// - What it shows comes only from `LockScreenCard.make`, i.e. from the
///   recorder's state, so "Listening" on the card means the mic is recording.
/// - Every sync first looks at the cards actually on screen: it adopts a card
///   left from an earlier run, and ends any extra ones, so no card is ever left
///   behind un-updated.
/// - Updates run one after another, in order, so an older update can't land
///   after a newer one.
/// - While listening the card carries a stale date a few minutes out, pushed
///   forward by the recorder's heartbeat. If the app stops updating it, the
///   card shows "Not confirmed" instead of a green "Listening".
///
/// Pausing keeps the card, in orange (option A). It goes away when the user
/// swipes it off, or when iOS ends it (Live Activities last about 8 hours).
@MainActor
final class LiveActivityManager {
    private let host: LiveActivityHost
    private let now: () -> Date
    private var trackedID: String?
    private var shown: (card: LockScreenCard, state: ListeningActivityAttributes.ContentState, sentAt: Date)?
    private var adoptedCard: LockScreenCard?
    private var ending = Set<String>()
    private var queue: Task<Void, Never>?
    private let log = Logger(subsystem: "app.openmic", category: "live-activity")

    init(host: LiveActivityHost = ActivityKitHost(), now: @escaping () -> Date = Date.init) {
        self.host = host
        self.now = now
    }

    /// Call on every recorder change and on the recorder's heartbeat.
    func sync(state: ListeningSupervisor.State, listeningSince: Date?, mic: String, airPodsAvailable: Bool) {
        reconcileWithScreen()
        let previous = shown?.card ?? adoptedCard
        guard let card = LockScreenCard.make(state: state, listeningSince: listeningSince, previous: previous,
                                             cardExists: trackedID != nil, now: now()) else { return }
        let content = ListeningActivityAttributes.ContentState(
            isListening: card.isListening, since: card.since, mic: mic,
            airPodsAvailable: airPodsAvailable, pausedAt: card.pausedAt)
        // Same look, recently sent: nothing to do (a listening card is re-sent
        // every couple of minutes to push its stale date out).
        if let shown, shown.state == content,
           !card.isListening || now().timeIntervalSince(shown.sentAt) < LockScreenCard.keepAliveInterval {
            return
        }
        if let id = trackedID {
            shown = (card, content, now())
            let host = host, staleDate = card.staleDate
            enqueue { await host.update(id: id, state: content, staleDate: staleDate) }
            return
        }
        guard host.areActivitiesEnabled else { return }
        do {
            trackedID = try host.request(content, staleDate: card.staleDate)
            shown = (card, content, now())
        } catch {
            log.error("Live Activity not started: \(error.localizedDescription)")   // e.g. app in background
        }
    }

    /// Match what's on screen: forget a card the user swiped away, adopt one
    /// left from an earlier run, and end any extras.
    private func reconcileWithScreen() {
        let live = host.liveCards().filter { !ending.contains($0.id) }
        if let id = trackedID, !live.contains(where: { $0.id == id }) {
            trackedID = nil
            shown = nil
        }
        if trackedID == nil, let first = live.first {
            trackedID = first.id
            shown = nil          // force a fresh update of the adopted card
            adoptedCard = LockScreenCard(isListening: first.state.isListening, since: first.state.since,
                                         pausedAt: first.state.pausedAt, staleDate: nil)
        }
        for extra in live where extra.id != trackedID {
            ending.insert(extra.id)
            let host = host, id = extra.id
            enqueue { await host.end(id: id) }
        }
    }

    /// Runs ActivityKit calls one at a time, in the order they were made.
    private func enqueue(_ work: @escaping @Sendable () async -> Void) {
        let previous = queue
        queue = Task {
            await previous?.value
            await work()
        }
    }

    /// For tests: wait until queued ActivityKit calls have run.
    func flush() async { await queue?.value }
}

/// The real ActivityKit.
@MainActor
final class ActivityKitHost: LiveActivityHost {
    var areActivitiesEnabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    func liveCards() -> [(id: String, state: ListeningActivityAttributes.ContentState)] {
        Activity<ListeningActivityAttributes>.activities
            .filter { $0.activityState == .active || $0.activityState == .stale }
            .map { ($0.id, $0.content.state) }
    }

    func request(_ state: ListeningActivityAttributes.ContentState, staleDate: Date?) throws -> String {
        try Activity.request(attributes: ListeningActivityAttributes(),
                             content: ActivityContent(state: state, staleDate: staleDate)).id
    }

    func update(id: String, state: ListeningActivityAttributes.ContentState, staleDate: Date?) async {
        await Self.update(id: id, content: ActivityContent(state: state, staleDate: staleDate))
    }

    func end(id: String) async { await Self.end(id: id) }

    // Activity isn't Sendable: pass its id and look it up off the main actor.
    private nonisolated static func update(id: String, content: ActivityContent<ListeningActivityAttributes.ContentState>) async {
        await Activity<ListeningActivityAttributes>.activities.first { $0.id == id }?.update(content)
    }

    private nonisolated static func end(id: String) async {
        await Activity<ListeningActivityAttributes>.activities.first { $0.id == id }?.end(nil, dismissalPolicy: .immediate)
    }
}
