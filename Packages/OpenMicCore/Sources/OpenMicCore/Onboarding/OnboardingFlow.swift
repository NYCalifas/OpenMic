/// Order and rules of the first-run flow. The SwiftUI views only render the
/// current step; this type decides which steps apply and when "Continue" is allowed.
public struct OnboardingFlow: Sendable, Equatable {
    public enum Step: String, CaseIterable, Sendable, Identifiable {
        case welcome, privacy, consent, microphone, speech, notifications, location, intelligence, done
        public var id: String { rawValue }
    }

    public struct Answers: Sendable, Equatable {
        public var acknowledgedRecordingLaws = false
        public var acknowledgedNoSecretRecording = false
        public var isAdult = false
        public var microphoneGranted = false
        public var speechGranted = false
        /// The user chose "Skip for now" (e.g. the prompt didn't respond). Listening
        /// still works; transcription asks again when it first needs permission.
        public var speechSkipped = false
        public init() {}
    }

    public private(set) var step: Step = .welcome
    public var answers = Answers()
    /// The location step is optional and can be turned off for a simpler flow.
    public var includesLocation: Bool
    /// The on-device vs cloud choice. Hidden until Apple approves OpenMic for
    /// Private Cloud Compute (Harvey 2026-12-08): on device is the only option.
    public var includesIntelligence: Bool

    public init(includesLocation: Bool = true, includesIntelligence: Bool = false) {
        self.includesLocation = includesLocation
        self.includesIntelligence = includesIntelligence
    }

    public var steps: [Step] {
        Step.allCases.filter { (includesLocation || $0 != .location) && (includesIntelligence || $0 != .intelligence) }
    }
    public var progress: Double {
        let index = steps.firstIndex(of: step) ?? 0
        return Double(index) / Double(max(1, steps.count - 1))
    }

    /// Required steps block Continue until satisfied. Speech can be skipped (it can
    /// be granted later); notifications, location and AI provider never block.
    public var canContinue: Bool {
        switch step {
        case .consent:
            answers.acknowledgedRecordingLaws && answers.acknowledgedNoSecretRecording && answers.isAdult
        case .microphone: answers.microphoneGranted
        case .speech: answers.speechGranted || answers.speechSkipped
        default: true
        }
    }

    @discardableResult
    public mutating func advance() -> Bool {
        guard canContinue, let index = steps.firstIndex(of: step), index + 1 < steps.count else { return false }
        step = steps[index + 1]
        return true
    }

    public mutating func back() {
        guard let index = steps.firstIndex(of: step), index > 0, step != .done else { return }
        step = steps[index - 1]
    }
}
