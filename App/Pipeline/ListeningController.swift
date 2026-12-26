import Foundation
import Observation
import OpenMicCore
import os

/// Owns the microphone lifecycle. Every event (user taps, calls, route changes,
/// media resets, relaunch) goes through `ListeningSupervisor`, a pure state machine
/// in OpenMicCore, and this class performs the effects it returns.
@MainActor
@Observable
final class ListeningController {
    private(set) var supervisor: ListeningSupervisor
    private(set) var level: Float = 0
    private(set) var isCapturingSpeech = false
    private(set) var listeningSince: Date?
    private(set) var lastError: OpenMicError?

    /// Finished speech clips, handed to the conversation processor.
    var onSegment: (@MainActor (CapturedSegment) -> Void)?
    /// Listening on/off, for the battery-test uptime log.
    var onListeningChanged: (@MainActor (_ listening: Bool, _ userInitiated: Bool) -> Void)?
    /// A pause the user didn't ask for has ended ("Paused 2:14–2:31 PM (call)").
    var onGap: (@MainActor (ListeningGapRecord) -> Void)?
    /// Listening state or mic changed (drives the Live Activity).
    var onStatusChanged: (@MainActor () -> Void)?
    /// Capture is alive (about every 30 s while recording): re-confirms the Live Activity.
    var onHeartbeat: (@MainActor () -> Void)?

    /// The mic the user picked, and the one actually in use.
    private(set) var micChoice: MicChoice = .iPhone
    private(set) var activeMic: MicChoice = .iPhone

    var state: ListeningSupervisor.State { supervisor.state }
    var isListening: Bool { supervisor.isListening }
    /// The user's intent: true from "Start" until "Pause", even while recovering.
    var wantsListening: Bool { supervisor.wantsListening }

    private let capture: AudioCapturing
    private let permissions: PermissionsProviding
    private let notifications: NotificationScheduling
    private let settings: SettingsStore
    private let sleep: @Sendable (Double) async -> Void
    private let log = Logger(subsystem: "app.openmic", category: "listening")
    private var retryTask: Task<Void, Never>?
    private let isOnCall: @MainActor () -> Bool
    private let now: () -> Date
    private var gaps = GapTracker()
    private var pendingCause: GapCause = .other
    private var lastBeat = Date.distantPast
    /// "Listening stopped" fires this long after the last sign of life.
    static let stoppedAlertDelay: TimeInterval = 180
    private var userInitiated = false
    private var reportedListening = false

    init(capture: AudioCapturing,
         permissions: PermissionsProviding,
         notifications: NotificationScheduling,
         settings: SettingsStore,
         policy: RetryPolicy = .microphoneRestart,
         micCheckLimit: Int = 360,
         isOnCall: @escaping @MainActor () -> Bool = { false },
         now: @escaping () -> Date = Date.init,
         sleep: @escaping @Sendable (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        self.capture = capture
        self.permissions = permissions
        self.notifications = notifications
        self.settings = settings
        self.sleep = sleep
        self.isOnCall = isOnCall
        self.now = now
        self.supervisor = ListeningSupervisor(policy: policy, micCheckInterval: 5, micCheckLimit: micCheckLimit)
        capture.onEvent = { [weak self] event in self?.handle(event) }
        micChoice = settings.micChoice
        capture.setMicChoice(micChoice)
    }

    // MARK: Microphone

    /// iPhone or AirPods. Switches live while listening; remembered for next time.
    func switchMic(to choice: MicChoice) {
        micChoice = choice
        settings.micChoice = choice
        capture.setMicChoice(choice)
        refreshActiveMic()
    }

    /// Call after route changes (AirPods connected or removed).
    func refreshActiveMic() {
        activeMic = capture.isRunning ? capture.activeMic : micChoice
        onStatusChanged?()
    }

    // MARK: Intents

    func start() async {
        lastError = nil
        if permissions.microphone != .granted, !(await permissions.requestMicrophone()) {
            lastError = .microphonePermissionDenied
            return
        }
        // Speech permission may have been skipped during onboarding: ask now, without
        // blocking the microphone (clips queue up until transcription is allowed).
        if permissions.speech == .notDetermined {
            let permissions = self.permissions
            Task { _ = await permissions.requestSpeech() }
        }
        userInitiated = true
        send(.userStarted)
    }

    func stop() {
        userInitiated = true
        send(.userStopped)
    }

    /// Paused (after a failed recovery) counts as "not listening" for the button,
    /// so one tap resumes instead of stopping.
    func toggle() async {
        if case .paused = supervisor.state { await start(); return }
        if wantsListening { stop() } else { await start() }
    }

    /// Call once at launch with the persisted intent from the previous run.
    func restore(isForeground: Bool) {
        // The user tapped Start while launch was still recovering clips: nothing to restore, and
        // an "app closed" gap opened now would run until the next real pause.
        guard supervisor.state == .idle else { return }
        // iOS closed OpenMic while listening: the gap starts at the last sign of life.
        if settings.wantsListening, let lastAlive = settings.listeningHeartbeat {
            gaps.stopped(at: lastAlive, cause: .appClosed)
        }
        send(.appLaunched(wantedListening: settings.wantsListening, isForeground: isForeground))
    }

    /// Call whenever the scene becomes active: the earliest point iOS lets us restart.
    func appBecameActive() { send(.appBecameActive) }

    func dismissError() { lastError = nil }

    // MARK: Ask dictation

    /// True while the mic is lent to Ask dictation, so the user's question
    /// isn't saved as a conversation.
    private(set) var isSuspendedForDictation = false

    /// Pauses capture without changing the user's listening intent.
    func suspendForDictation() {
        guard capture.isRunning else { return }
        isSuspendedForDictation = true
        isCapturingSpeech = false
        capture.pause()        // keep the session: resuming may happen after the app leaves the screen
    }

    func resumeAfterDictation() {
        guard isSuspendedForDictation else { return }
        isSuspendedForDictation = false
        do {
            try capture.start()
        } catch {
            send(.engineFailed(isPermissionError: false))   // supervisor retries with backoff
        }
    }

    // MARK: Event loop

    private func handle(_ event: CaptureEvent) {
        // Ask dictation owns the mic: its session changes must not restart capture.
        // (A segment flushed just before the pause still counts.)
        if isSuspendedForDictation {
            switch event {
            case .segment, .interruptionBegan: break
            default: return
            }
        }
        switch event {
        case .level(let value):
            level = value
            heartbeat()
        case .speechStarted: isCapturingSpeech = true
        case .speechEnded: isCapturingSpeech = false
        case .segment(let segment): onSegment?(segment)
        case .micMuted:
            pendingCause = .micMuted
        case .headsetDisconnected:
            pendingCause = .airPodsDisconnected
        case .interruptionBegan:
            pendingCause = isOnCall() ? .call : (pendingCause == .micMuted ? .micMuted : .otherApp)
            send(.interruptionBegan)
        case .interruptionEnded(let resume): send(.interruptionEnded(shouldResume: resume))
        case .routeChanged:
            if pendingCause != .airPodsDisconnected { pendingCause = .headphones }
            send(.routeChanged)
        case .mediaServicesReset:
            pendingCause = .audioReset
            send(.mediaServicesReset)
        }
    }

    private func send(_ event: ListeningSupervisor.Event) {
        let effects = supervisor.handle(event)
        log.debug("\(String(describing: event)) → \(String(describing: self.supervisor.state))")
        for effect in effects { perform(effect) }

        // Effects can re-enter `send` (start → engineStarted); compare with what was
        // last reported so each transition is reported exactly once.
        if supervisor.isListening != reportedListening {
            reportedListening = supervisor.isListening
            listeningSince = supervisor.isListening ? (listeningSince ?? .now) : nil
            if !supervisor.isListening { level = 0; isCapturingSpeech = false }
            trackGap(listening: supervisor.isListening)
            onListeningChanged?(supervisor.isListening, userInitiated)
            userInitiated = false
        }
        if supervisor.isListening { activeMic = capture.activeMic }
        onStatusChanged?()
        if case .idle = supervisor.state {
            listeningSince = nil
            gaps.cancel()
            settings.listeningHeartbeat = nil
            notifications.disarmStoppedAlert()
        }
    }

    // MARK: Gaps and the "Listening stopped" alert

    private func trackGap(listening: Bool) {
        if listening {
            if let gap = gaps.resumed(at: now()) { onGap?(gap) }
            pendingCause = .other
            notifications.disarmStoppedAlert()      // clears a delivered alert too
            heartbeat(force: true)
        } else if supervisor.wantsListening, !userInitiated {
            gaps.stopped(at: now(), cause: pendingCause)
        }
    }

    /// Capture is alive: push the "Listening stopped" alert further out.
    private func heartbeat(force: Bool = false) {
        let date = now()
        guard supervisor.isListening, force || date.timeIntervalSince(lastBeat) >= 30 else { return }
        lastBeat = date
        settings.listeningHeartbeat = date
        notifications.armStoppedAlert(after: Self.stoppedAlertDelay)
        onHeartbeat?()
    }

    private func perform(_ effect: ListeningSupervisor.Effect) {
        switch effect {
        case .startEngine:
            retryTask?.cancel()
            capture.setSensitivity(settings.vadSensitivity)
            do {
                try capture.start()
                send(.engineStarted)
            } catch {
                let mapped = (error as? OpenMicError) ?? .audioEngineFailed(error.localizedDescription)
                log.error("Engine start failed: \(mapped.debugDetail ?? String(describing: mapped))")
                lastError = mapped
                send(.engineFailed(isPermissionError: mapped == .microphonePermissionDenied))
            }
        case .stopEngine:
            retryTask?.cancel()
            capture.stop()
        case .rebuildEngine:
            capture.rebuild()
        case .scheduleRetry(let delay):
            retryTask?.cancel()
            retryTask = Task { [weak self, sleep] in
                await sleep(delay)
                guard !Task.isCancelled else { return }
                self?.send(.retryTimerFired)
            }
        case .persistWantsListening(let value):
            settings.wantsListening = value
        case .notifyPaused(let reason):
            notifications.notifyPaused(reason)
        case .clearPausedNotification:
            notifications.clearPaused()
            if supervisor.isListening { lastError = nil }
        }
    }
}
