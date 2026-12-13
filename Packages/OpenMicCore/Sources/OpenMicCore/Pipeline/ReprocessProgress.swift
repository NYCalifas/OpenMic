import Foundation

/// Where a Re-transcribe (or a Redo of older conversations) is, in words people can follow.
///
/// Bug 2026-12-13 (Javier): Settings showed "Re-transcribing… 100%" next to "29 waiting" and
/// nothing moved for a long time. The bar only counted the listening pass; after it, cleanup,
/// summary and the summary check ran for many minutes with no sign of progress. This names
/// each step and counts its parts, so the bar only reaches 100% when the conversation is done.
public struct ReprocessProgress: Sendable, Equatable {
    public enum Step: Int, Sendable, CaseIterable {
        case transcribing, speakers, cleanup, summary

        /// Shown under the bar, for example "Cleaning up the transcript".
        public var title: String {
            switch self {
            case .transcribing: "Listening again"
            case .speakers: "Finding speakers"
            case .cleanup: "Cleaning up the transcript"
            case .summary: "Rewriting the summary"
            }
        }

        /// Share of a conversation's time each step usually takes, measured on device:
        /// Whisper and cleanup are the long ones.
        var weight: Double {
            switch self {
            case .transcribing: 0.45
            case .speakers: 0.05
            case .cleanup: 0.35
            case .summary: 0.15
            }
        }
    }

    /// The conversation being worked on.
    public var id: UUID
    /// Its place in this run, from 1.
    public var number: Int
    /// How many conversations this run has: done ones, this one and the ones still waiting.
    public var total: Int
    public var step: Step
    /// Parts of this step finished, and how many there are (0 when it can't be counted).
    public var part: Int
    public var parts: Int

    public init(id: UUID, number: Int, total: Int, step: Step = .transcribing, part: Int = 0, parts: Int = 0) {
        self.id = id; self.number = number; self.total = max(total, number)
        self.step = step; self.part = part; self.parts = parts
    }

    /// This conversation's progress (0..<1). Never 1 while work remains, so "100%" means done.
    public var fraction: Double {
        let before = Step.allCases.filter { $0.rawValue < step.rawValue }.reduce(0) { $0 + $1.weight }
        let within = parts > 0 ? Double(min(part, parts)) / Double(parts) : 0
        return min(before + step.weight * within, 0.99)
    }

    /// "Conversation 1 of 30"
    public var headline: String { "Conversation \(number) of \(total)" }

    /// "Cleaning up the transcript · part 12 of 32", or just the step when it can't be counted.
    public var detail: String {
        parts > 1 ? "\(step.title) · part \(min(part + 1, parts)) of \(parts)" : step.title
    }

    /// Conversations after this one: "29 more waiting".
    public var waitingAfter: Int { max(total - number, 0) }
}
