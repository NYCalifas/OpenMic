import Foundation

/// What the Lock Screen / Dynamic Island card shows, worked out from the
/// recorder's state (`ListeningSupervisor.State`) and nothing else. That is the
/// single source of truth: "Listening" on the card means the microphone is
/// recording right now, the same thing the Today screen shows.
public struct LockScreenCard: Sendable, Equatable {
    /// Green "Listening": only when the supervisor is `.listening`.
    public var isListening: Bool
    /// Start of the current listening stretch (drives the timer).
    public var since: Date
    /// Set when the user paused: the card stays, in orange, counting from here.
    public var pausedAt: Date?
    /// iOS shows the card as stale after this. While listening it is pushed
    /// forward by the recorder's heartbeat, so a card the app can no longer
    /// update (iOS closed the app, an update was lost) stops claiming "Listening"
    /// within a few minutes instead of running its timer for hours.
    public var staleDate: Date?

    /// A listening card turns stale this long after the last confirmation.
    public static let listeningStaleAfter: TimeInterval = 5 * 60
    /// Re-send a listening card at least this often, to push its stale date out.
    public static let keepAliveInterval: TimeInterval = 2 * 60
    /// iOS ends a Live Activity after about 8 hours; mark a paused card stale then.
    public static let maxPausedDuration: TimeInterval = 8 * 3600

    public init(isListening: Bool, since: Date, pausedAt: Date?, staleDate: Date?) {
        self.isListening = isListening
        self.since = since
        self.pausedAt = pausedAt
        self.staleDate = staleDate
    }

    /// The card to show for `state`.
    /// - Parameters:
    ///   - listeningSince: when the current listening stretch started.
    ///   - previous: the card on screen now, if any.
    ///   - cardExists: a card is on screen. Pausing keeps a card but never creates one.
    /// - Returns: nil when there should be no card.
    public static func make(state: ListeningSupervisor.State, listeningSince: Date?,
                            previous: LockScreenCard?, cardExists: Bool, now: Date) -> LockScreenCard? {
        switch state {
        case .listening:
            return LockScreenCard(isListening: true, since: listeningSince ?? now, pausedAt: nil,
                                  staleDate: now.addingTimeInterval(listeningStaleAfter))
        case .recovering, .interrupted, .paused:
            // The user wants to listen but the mic isn't recording (call, another
            // app, restarting): orange "Paused", never "Listening".
            return LockScreenCard(isListening: false, since: previous?.since ?? now, pausedAt: nil, staleDate: nil)
        case .idle:
            guard cardExists else { return nil }
            let pausedAt = previous?.pausedAt ?? now
            return LockScreenCard(isListening: false, since: previous?.since ?? pausedAt, pausedAt: pausedAt,
                                  staleDate: pausedAt.addingTimeInterval(maxPausedDuration))
        }
    }
}
