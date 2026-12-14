/// Pure state machine that decides how to react to everything that can stop the
/// microphone: calls, Siri, other apps, route changes, media-server resets and
/// iOS terminating the app. The app feeds it events and performs the returned
/// effects, so every recovery path is unit tested without AVFoundation.
public struct ListeningSupervisor: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        /// The user has not asked to listen.
        case idle
        case listening
        /// Something else holds the mic (phone call, Siri, another recorder).
        case interrupted
        /// Waiting for a scheduled restart attempt.
        case recovering(attempt: Int)
        /// Gave up automatic recovery; the user must tap Resume.
        case paused(PauseReason)
    }

    public enum PauseReason: String, Sendable, Equatable {
        case interruptionNotResumable
        case restartFailed
        case permissionDenied
        case appWasTerminated
    }

    public enum Event: Sendable, Equatable {
        case userStarted
        case userStopped
        case engineStarted
        case engineFailed(isPermissionError: Bool)
        case interruptionBegan
        case interruptionEnded(shouldResume: Bool)
        /// Route change (headphones unplugged, Bluetooth device switched).
        case routeChanged
        /// AVAudioSession media services were reset; everything must be rebuilt.
        case mediaServicesReset
        case retryTimerFired
        /// App launched; `wantedListening` is the persisted intent from last run.
        case appLaunched(wantedListening: Bool, isForeground: Bool)
        case appBecameActive
    }

    public enum Effect: Sendable, Equatable {
        case startEngine
        case stopEngine
        case rebuildEngine
        case scheduleRetry(after: Double)
        case persistWantsListening(Bool)
        case notifyPaused(PauseReason)
        case clearPausedNotification
    }

    public private(set) var state: State = .idle
    public let policy: RetryPolicy
    /// While another app or a call holds the mic, check this often whether it's free again.
    public let micCheckInterval: Double
    /// Give up and ask the user after this many checks (default: 30 minutes).
    public let micCheckLimit: Int
    private var micChecks = 0

    public init(policy: RetryPolicy = .microphoneRestart, micCheckInterval: Double = 5, micCheckLimit: Int = 360) {
        self.policy = policy
        self.micCheckInterval = micCheckInterval
        self.micCheckLimit = micCheckLimit
    }

    /// Whether the user's intent is to be listening (drives the UI toggle).
    public var wantsListening: Bool { state != .idle }
    public var isListening: Bool { state == .listening }

    public mutating func handle(_ event: Event) -> [Effect] {
        switch (state, event) {
        case (_, .userStarted):
            state = .recovering(attempt: 1)
            micChecks = 0
            return [.persistWantsListening(true), .clearPausedNotification, .startEngine]

        case (_, .userStopped):
            state = .idle
            return [.persistWantsListening(false), .clearPausedNotification, .stopEngine]

        case (.idle, _):
            if case let .appLaunched(wanted, foreground) = event, wanted {
                // iOS cannot start recording from the background, so only resume in
                // the foreground; otherwise tell the user listening stopped.
                if foreground {
                    state = .recovering(attempt: 1)
                    return [.startEngine]
                }
                state = .paused(.appWasTerminated)
                return [.notifyPaused(.appWasTerminated)]
            }
            return []

        case (_, .engineStarted):
            state = .listening
            micChecks = 0
            return [.clearPausedNotification]

        case (.listening, .interruptionBegan), (.recovering, .interruptionBegan):
            // Some apps never send "interruption ended", so keep checking whether the
            // mic is free instead of waiting for it.
            state = .interrupted
            micChecks = 0
            return [.scheduleRetry(after: micCheckInterval)]

        case let (.interrupted, .interruptionEnded(shouldResume)):
            if shouldResume { state = .recovering(attempt: 1) }
            // Without shouldResume, try anyway; a failed start keeps the checks going.
            return [.startEngine]

        case (.interrupted, .retryTimerFired), (.interrupted, .appBecameActive):
            return [.startEngine]

        case (.interrupted, .engineFailed(isPermissionError: false)):
            micChecks += 1
            guard micChecks < micCheckLimit else {
                state = .paused(.interruptionNotResumable)
                return [.notifyPaused(.interruptionNotResumable)]
            }
            return [.scheduleRetry(after: micCheckInterval)]

        case let (_, .engineFailed(isPermissionError)):
            if isPermissionError {
                state = .paused(.permissionDenied)
                return [.notifyPaused(.permissionDenied)]
            }
            return retry(after: currentAttempt)

        case (.listening, .routeChanged):
            state = .recovering(attempt: 1)
            return [.startEngine]

        case (.paused, .mediaServicesReset):
            return [.rebuildEngine]

        case (_, .mediaServicesReset):
            state = .recovering(attempt: 1)
            return [.rebuildEngine, .startEngine]

        case let (.recovering(attempt), .retryTimerFired):
            state = .recovering(attempt: attempt)
            return [.startEngine]

        case (.recovering, .appBecameActive):
            // Opening the app is the best moment to restart: don't wait for the next check.
            return [.startEngine]

        case (.paused(let reason), .appBecameActive) where reason != .permissionDenied:
            // Bringing the app forward is the earliest moment iOS lets us restart.
            state = .recovering(attempt: 1)
            return [.startEngine]

        default:
            return []
        }
    }

    private var currentAttempt: Int {
        if case let .recovering(attempt) = state { return attempt }
        return 1
    }

    private mutating func retry(after attempt: Int) -> [Effect] {
        let next = attempt + 1
        state = .recovering(attempt: next)
        if let delay = policy.delay(beforeAttempt: next, random: { 0.5 }) {
            return [.scheduleRetry(after: delay)]
        }
        // Quick retries used up. iOS often refuses a restart for a while (a call still
        // ending, AirPods or a car switching over, the app in the background), so keep
        // checking slowly, like an interruption, instead of pausing after 1.5 s.
        micChecks += 1
        guard micChecks < micCheckLimit else {
            state = .paused(.restartFailed)
            return [.notifyPaused(.restartFailed)]
        }
        return [.scheduleRetry(after: micCheckInterval)]
    }
}
