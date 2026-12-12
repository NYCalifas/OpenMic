import Foundation

/// Settings › Testing › Notify for: which finished runs send a "processing finished" notification.
/// A testing aid while OpenMic is in TestFlight.
public enum ProcessingNoticeLevel: String, CaseIterable, Identifiable, Sendable {
    /// Every run, including "1 of 1" after each new conversation.
    case everyRun
    /// Runs of 3 or more, plus every run the user started. Default.
    case threeOrMore
    /// Only runs the user started (Re-transcribe, Redo, Update or Check older conversations).
    case onlyMine

    public static let `default`: ProcessingNoticeLevel = .threeOrMore
    public static func stored(_ raw: String?) -> ProcessingNoticeLevel { raw.flatMap(Self.init) ?? .default }

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .everyRun: "Every run"
        case .threeOrMore: "Runs of 3 or more"
        case .onlyMine: "Only runs I start"
        }
    }
    public var detail: String {
        switch self {
        case .everyRun: "Includes “1 of 1” after each conversation."
        case .threeOrMore: "Catch-ups while charging or overnight."
        case .onlyMine: "Re-transcribe, Redo, Update and Check older conversations."
        }
    }
}

/// Notification category and keys for "processing finished" (What's this? / Open Setting).
public enum ProcessingNoticeAction {
    public static let category = "PROCESSING_DONE"
    public static let whatsThis = "PROCESSING_WHATS_THIS"
    public static let openSetting = "PROCESSING_OPEN_SETTING"
    public static let jobKey = "job"
    public static let summaryKey = "summary"
}

/// One finished (or paused) processing run, turned into the notification text,
/// e.g. "Processing finished" / "44 of 44 conversations have completed processing."
public struct ProcessingNotice: Equatable, Sendable {
    public enum Job: String, CaseIterable, Sendable {
        /// New recordings: transcribe, label speakers, summarize.
        case newConversations
        /// Settings › Transcription engine › Re-transcribe kept audio (or one conversation's menu).
        case retranscribe
        /// Settings › Transcripts › Redo older conversations (cleanup + checked summary).
        case redoAccuracy
        /// Settings › Summaries › Update older summaries.
        case olderSummaries
        /// Settings › Meetings › Check older conversations.
        case meetingCheck

        /// "What's this?" sheet title.
        public var name: String {
            switch self {
            case .newConversations: "Processing new conversations"
            case .retranscribe: "Re-transcribe"
            case .redoAccuracy: "Redo older conversations"
            case .olderSummaries: "Update older summaries"
            case .meetingCheck: "Meeting check"
            }
        }

        /// What this processing does, in plain words ("What's this?").
        public var definition: String {
            switch self {
            case .newConversations:
                "After a conversation ends, OpenMic turns its audio into text on this iPhone, labels who spoke, "
                    + "cleans up the transcript, spots meetings, and writes the summary and to-dos. "
                    + "In Battery saver it waits for the charger."
            case .retranscribe:
                "Transcribes kept audio again with the engine picked in Settings (Apple or Whisper), then redoes "
                    + "speakers, summary, to-dos and search. It runs while the iPhone is charging. "
                    + "Undo on a conversation brings back its old transcript."
            case .redoAccuracy:
                "Cleans up older transcripts (filler words, repeats, punctuation) and rewrites their summaries, "
                    + "checking each sentence against the transcript."
            case .olderSummaries:
                "Rewrites summaries made before meeting minutes and the Gist in the current formats."
            case .meetingCheck:
                "Looks through older conversations for meetings you didn’t have on your calendar. It joins a meeting "
                    + "a pause cut in two, gives a clear meeting its own conversation, and adds Outcomes: decisions, "
                    + "action items and follow-ups."
            }
        }

        /// What stays the same, or nil when nothing the user changed is touched.
        public var keeps: String? {
            switch self {
            case .newConversations: nil
            case .retranscribe: "Your edited lines, speaker names and pins are kept."
            default: "Your pins, edits and checked-off to-dos are kept."
            }
        }

        /// Where the setting lives ("Settings › Meetings › Check older conversations").
        public var settingPath: String {
            switch self {
            case .newConversations: "Settings › Battery › Processing"
            case .retranscribe: "Settings › Re-transcribe › Re-transcribe kept audio"
            case .redoAccuracy: "Settings › Transcripts › Redo older conversations"
            case .olderSummaries: "Settings › Summaries › Update older summaries"
            case .meetingCheck: "Settings › Summaries › Meetings › Check older conversations"
            }
        }

        /// Runs the user starts by hand always notify (except when the setting is off).
        public var isUserStarted: Bool { self != .newConversations }

        var finishedTitle: String {
            switch self {
            case .newConversations: "Processing finished"
            case .retranscribe: "Re-transcribe finished"
            case .redoAccuracy: "Redo finished"
            case .olderSummaries: "Summaries updated"
            case .meetingCheck: "Meeting check finished"
            }
        }
        var pausedTitle: String {
            switch self {
            case .newConversations: "Processing paused"
            case .retranscribe: "Re-transcribe paused"
            case .redoAccuracy: "Redo paused"
            case .olderSummaries: "Summary update paused"
            case .meetingCheck: "Meeting check paused"
            }
        }
        /// "have completed processing", "were re-transcribed", …
        func verb(plural: Bool) -> String {
            let have = plural ? "have" : "has", were = plural ? "were" : "was"
            switch self {
            case .newConversations: return "\(have) completed processing"
            case .retranscribe: return "\(were) re-transcribed"
            case .redoAccuracy: return "\(were) cleaned up and re-checked"
            case .olderSummaries: return "\(were) re-summarized"
            case .meetingCheck: return "\(were) checked for meetings"
            }
        }
    }

    public var job: Job
    /// Conversations in this run.
    public var total: Int
    /// Conversations that finished without an error.
    public var done: Int
    /// Conversations that couldn't be processed (failed audio, model unavailable).
    public var failed: Int
    /// The run stopped early (left the charger, iOS ended background time, cancelled).
    public var paused: Bool

    public init(job: Job, total: Int, done: Int, failed: Int = 0, paused: Bool = false) {
        self.job = job
        self.total = max(0, total)
        self.done = min(max(0, done), self.total)
        self.failed = min(max(0, failed), self.total - self.done)
        self.paused = paused
    }

    /// Whether this run should notify. Empty runs never do.
    public func shouldNotify(isOn: Bool, level: ProcessingNoticeLevel) -> Bool {
        guard isOn, total > 0 else { return false }
        if job.isUserStarted { return true }
        switch level {
        case .everyRun: return true
        case .threeOrMore: return total >= 3
        case .onlyMine: return false
        }
    }

    public var title: String { paused ? job.pausedTitle : job.finishedTitle }

    /// One line for the "What's this?" sheet, e.g. "30 of 31 conversations checked · 1 couldn’t be processed".
    public var summary: String {
        body.replacingOccurrences(of: ". ", with: " · ").trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    public var body: String {
        let noun = total == 1 ? "conversation" : "conversations"
        if paused {
            let next = job == .newConversations || job == .retranscribe ? "The rest continue on the next charge."
                                                : "Start it again in Settings to finish the rest."
            return "\(done) of \(total) \(noun) done. \(next)"
        }
        var text = "\(done) of \(total) \(noun) \(job.verb(plural: done != 1))."
        if failed > 0 { text += " \(failed) couldn’t be processed." }
        return text
    }
}
