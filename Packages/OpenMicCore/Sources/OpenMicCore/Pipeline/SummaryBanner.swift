import Foundation

/// Where a "summarize the waiting conversations" run is, for the Today banner:
/// "Summarizing 1 of 2…" over "“Get out of the car…” · part 3 of 9".
///
/// Bug 2026-12-16 (Javier): the banner said only "Summaries are unavailable right now", and
/// Try Again showed nothing for minutes, so it looked like it did nothing.
public struct SummaryRunProgress: Sendable, Equatable {
    public enum Step: Sendable, Equatable {
        /// Waiting for Apple Intelligence to take the request.
        case starting
        /// Reading part `part` of a long conversation.
        case reading(part: Int, of: Int)
        case writing
        case checking
    }

    /// The conversation being summarized.
    public var id: UUID
    /// Its place in this run, from 1.
    public var number: Int
    public var total: Int
    /// The conversation's current title (its first words, until the summary names it).
    public var title: String
    public var step: Step

    public init(id: UUID, number: Int, total: Int, title: String, step: Step = .starting) {
        self.id = id; self.number = number; self.total = max(total, number)
        self.title = title; self.step = step
    }

    /// "Summarizing 1 of 2…"
    public var headline: String { "Summarizing \(number) of \(total)…" }

    /// "“Get out of the car…” · part 3 of 9"
    public var detail: String {
        let name = "“\(Self.short(title))”"
        switch step {
        case .starting: return "\(name)  ·  starting"
        case .reading(let part, let parts): return "\(name)  ·  part \(min(part, parts)) of \(parts)"
        case .writing: return "\(name)  ·  writing the summary"
        case .checking: return "\(name)  ·  checking the summary"
        }
    }

    /// This conversation's progress (0..<1). Never 1 while work remains.
    public var fraction: Double {
        switch step {
        case .starting: 0.02
        case .reading(let part, let parts): parts > 0 ? 0.05 + 0.7 * Double(max(min(part, parts), 1) - 1) / Double(parts) : 0.05
        case .writing: 0.8
        case .checking: 0.92
        }
    }

    /// The first words of a title, cut at a word: "Get out of the car. Get" → "Get out of the car…".
    public static func short(_ title: String, maxCharacters: Int = 20) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxCharacters else { return trimmed }
        var result = ""
        for word in trimmed.split(separator: " ") {
            let next = result.isEmpty ? String(word) : result + " " + word
            if next.count > maxCharacters { break }
            result = next
        }
        if result.isEmpty { result = String(trimmed.prefix(maxCharacters)) }
        return result.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!? ")) + "…"
    }
}

/// The Today banner for conversations that are waiting for a summary (mockups A–D, Javier
/// approved 2026-12-16). Problems the user fixes in Settings (Apple Intelligence off, still
/// downloading, language) keep their own banner.
public enum SummaryBanner: Sendable, Equatable {
    /// A: waiting, says why. C (`retried`): the user's Summarize Now didn't finish them either.
    case waiting(count: Int, reason: Reason, retried: Bool)
    /// B: a run is going.
    case summarizing(SummaryRunProgress)
    /// D: they're done. The note hides by itself.
    case done(count: Int)

    public enum Reason: Sendable, Equatable {
        /// A request ran out of time (long conversations).
        case timedOut
        /// iOS limited Apple Intelligence for a moment.
        case busy
        /// Apple Intelligence didn't answer, for a reason it didn't say.
        case noAnswer
    }

    /// Seconds the "ready" note stays up.
    public static let doneNoteSeconds: TimeInterval = 4

    /// The banner's reason for this error, or nil when another banner (or none) covers it.
    public static func reason(for error: OpenMicError?) -> Reason? {
        switch error {
        case .summaryTimedOut: .timedOut
        case .summaryBusy: .busy
        case .intelligenceUnavailable: .noAnswer
        default: nil
        }
    }

    /// What Today shows, if anything. A run in progress wins, then the "ready" note, then waiting.
    public static func current(waiting: Int, lastError: OpenMicError?, retried: Bool,
                               run: SummaryRunProgress?, justFinished: Int) -> SummaryBanner? {
        if let run { return .summarizing(run) }
        if justFinished > 0 { return .done(count: justFinished) }
        if waiting > 0, let reason = reason(for: lastError) { return .waiting(count: waiting, reason: reason, retried: retried) }
        return nil
    }

    public var title: String {
        switch self {
        case .waiting(let count, let reason, let retried):
            if retried {
                return count == 1 ? "1 conversation still has no summary." : "\(count) conversations still have no summary."
            }
            let long = reason == .timedOut ? "long " : ""
            return count == 1 ? "1 \(long)conversation is waiting for a summary."
                : "\(count) \(long)conversations are waiting for a summary."
        case .summarizing(let run): return run.headline
        case .done(let count):
            return count == 1 ? "Summary ready for 1 conversation." : "Summaries ready for \(count) conversations."
        }
    }

    public var subtitle: String {
        switch self {
        case .waiting(let count, let reason, let retried):
            if retried {
                switch reason {
                case .timedOut: return "Apple Intelligence stopped answering twice. Next try: when charging."
                case .busy: return "iOS is still limiting Apple Intelligence. Next try: when charging."
                case .noAnswer: return "Apple Intelligence still didn't answer. Next try: when charging."
                }
            }
            let them = count == 1 ? "it" : "them"
            switch reason {
            case .timedOut: return "Apple Intelligence ran out of time. OpenMic finishes \(them) while charging."
            case .busy: return "iOS paused Apple Intelligence for a moment. OpenMic finishes \(them) while charging."
            case .noAnswer: return "Apple Intelligence didn't answer. OpenMic finishes \(them) while charging."
            }
        case .summarizing(let run): return run.detail
        case .done: return "This note hides by itself in a few seconds."
        }
    }

    /// The button: "Summarize Now" (A), "Try Again" (C), none while running or done.
    public var actionTitle: String? {
        switch self {
        case .waiting(_, _, let retried): retried ? "Try Again" : "Summarize Now"
        case .summarizing, .done: nil
        }
    }
}
