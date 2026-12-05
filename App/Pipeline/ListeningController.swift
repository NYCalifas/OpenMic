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
    private var userInitiated = false
    private var reportedListening = false

    init(capture: AudioCapturing,
         permissions: PermissionsProviding,
         notifications: NotificationScheduling,
         settings: SettingsStore,
         policy: RetryPolicy = .microphoneRestart,
         sleep: @escaping @Sendable (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        self.capture = capture
        self.permissions = permissions
        self.notifications = notifications
        self.settings = settings
        self.sleep = sleep
        self.supervisor = ListeningSupervisor(policy: policy)
        capture.onEvent = { [weak self] event in self?.handle(event) }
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
        capture.stop()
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
        case .level(let value): level = value
        case .speechStarted: isCapturingSpeech = true
        case .speechEnded: isCapturingSpeech = false
        case .segment(let segment): onSegment?(segment)
        case .interruptionBegan: send(.interruptionBegan)
        case .interruptionEnded(let resume): send(.interruptionEnded(shouldResume: resume))
        case .routeChanged: send(.routeChanged)
        case .mediaServicesReset: send(.mediaServicesReset)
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
            onListeningChanged?(supervisor.isListening, userInitiated)
            userInitiated = false
        }
        if case .idle = supervisor.state { listeningSince = nil }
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
