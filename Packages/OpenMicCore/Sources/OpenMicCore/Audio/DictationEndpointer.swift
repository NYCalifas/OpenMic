import Foundation

/// Decides when a spoken question is finished, so it can be sent with no tap:
/// ~1 s after the words stop changing. Also gives up if nothing is said,
/// and caps very long dictation.
public struct DictationEndpointer: Sendable, Equatable {
    public enum Decision: Equatable, Sendable {
        /// The speaker paused: send what was said.
        case submit
        /// Nothing was said: stop listening without sending.
        case noSpeech
    }

    public var silence: TimeInterval
    public var noSpeechTimeout: TimeInterval
    public var maxDuration: TimeInterval
    public private(set) var startedAt: Date
    public private(set) var lastChange: Date?
    private var lastText = ""

    public init(startedAt: Date, silence: TimeInterval = 1.0, noSpeechTimeout: TimeInterval = 8, maxDuration: TimeInterval = 60) {
        self.startedAt = startedAt
        self.silence = silence
        self.noSpeechTimeout = noSpeechTimeout
        self.maxDuration = maxDuration
    }

    /// Feed every live transcript update.
    public mutating func update(text: String, at date: Date) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != lastText else { return }
        lastText = trimmed
        lastChange = trimmed.isEmpty ? lastChange : date
    }

    public var hasSpeech: Bool { !lastText.isEmpty }

    /// Call on a short timer.
    public func decision(at now: Date) -> Decision? {
        if hasSpeech {
            if let lastChange, now.timeIntervalSince(lastChange) >= silence { return .submit }
            if now.timeIntervalSince(startedAt) >= maxDuration { return .submit }
            return nil
        }
        return now.timeIntervalSince(startedAt) >= noSpeechTimeout ? .noSpeech : nil
    }
}

/// Settings › Ask › "Send after pause": how long a pause ends a spoken question.
public enum AskSendDelay: String, CaseIterable, Identifiable, Sendable {
    case fast, normal, relaxed

    public var id: String { rawValue }
    public var seconds: TimeInterval {
        switch self {
        case .fast: 1.0
        case .normal: 1.5
        case .relaxed: 2.5
        }
    }
    public var title: String {
        switch self {
        case .fast: "Fast"
        case .normal: "Normal"
        case .relaxed: "Relaxed"
        }
    }
    /// e.g. "1 s", "1.5 s"
    public var detail: String { seconds == seconds.rounded() ? "\(Int(seconds)) s" : "\(seconds) s" }
}
