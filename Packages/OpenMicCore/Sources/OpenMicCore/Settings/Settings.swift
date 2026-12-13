/// UserDefaults keys and user-facing setting values shared by the app and tests.
public enum SettingsKey {
    public static let processingMode = "processingMode"
    public static let keepAudio = "keepAudio"
    /// Settings › Privacy › Delete audio after (AudioRetention raw value). Replaces keepAudio.
    public static let audioRetention = "audioRetention"
    public static let retentionDays = "retentionDays"
    public static let flagLedger = "flagLedger"
    /// ListeningLog JSON: when the iPhone was listening (Watch clips fill only the rest).
    public static let listeningLog = "listeningLog"
    /// WatchFlagStyle raw value; Double Tap only when unset.
    public static let watchFlagStyle = "watchFlagStyle"
    /// Bool, set once the Watch reports in; missing = not known yet.
    public static let watchSupportsDoubleTap = "watchSupportsDoubleTap"
    public static let conversationGapSeconds = "conversationGapSeconds"
    /// MeetingSettings JSON (Settings › Meetings): finding unscheduled meetings, split, thresholds.
    public static let meetingSettings = "meetingSettings"
    public static let vadSensitivity = "vadSensitivity"
    public static let intelligenceProvider = "intelligenceProvider"
    public static let locationTagging = "locationTagging"
    public static let consentVersion = "consentVersion"
    public static let consentDate = "consentDate"
    public static let wantsListening = "wantsListening"
    public static let personalVocabulary = "personalVocabulary"
    public static let remindersSync = "remindersSync"
    public static let remindersListID = "remindersListID"
    public static let tasksList = "tasksList"
    public static let tasksGrouping = "tasksGrouping"
    public static let talkTimeLedger = "talkTimeLedger"
    public static let placeBook = "placeBook"
    /// PeopleBook JSON: people the user can assign to-dos to (name + relationship, no voice data).
    public static let peopleBook = "peopleBook"
    public static let speakToAsk = "speakToAsk"
    /// Last time capture was confirmed alive (gap marker after iOS closes the app).
    public static let listeningHeartbeat = "listeningHeartbeat"
    public static let micChoice = "micChoice"
    /// Recognize people the user chose to remember (with their consent). Off by default.
    public static let recognizeOthers = "recognizeOthers"
    /// "Use voice to learn who's speaking": hold audio for 24 h so naming a speaker can teach
    /// OpenMic that voice, even when "Keep audio recordings" is off. Off by default.
    public static let voiceLearning = "voiceLearning"
    /// VoiceMatchLevel raw value; Balanced (0.72) when unset.
    public static let voiceMatch = "voiceMatch"
    /// AskSendDelay raw value; Fast (1 s) when unset.
    public static let askSendDelay = "askSendDelay"
    /// AskSuggestionStyle raw value; Smarter list when unset.
    public static let askSuggestionStyle = "askSuggestionStyle"
    /// AskFollowUpMode raw value; Smart, show topic when unset (Javier's pick, 2026-12-13).
    public static let askFollowUps = "askFollowUps"
    /// Read the user's calendar (on device) to spot meetings and write minutes. Off by default.
    public static let calendarMeetings = "calendarMeetings"
    /// The user's first name: summaries say "you" instead of it. Optional.
    public static let ownerName = "ownerName"
    /// TranscriptStyle raw value; Paragraphs when unset.
    public static let transcriptStyle = "transcriptStyle"
    /// TranscriptCleanupMode raw value (absent = .smart).
    public static let transcriptCleanup = "transcriptCleanup"
    /// TranscriptionEngine raw value; Apple when unset. Used for new conversations and Re-transcribe.
    public static let transcriptionEngine = "transcriptionEngine"
    /// Folder of the downloaded Whisper model (relative to Application Support).
    public static let whisperModelFolder = "whisperModelFolder"
    /// Check summaries against the transcript (absent = on).
    public static let checkSummaries = "checkSummaries"
    /// DismissedTasks JSON: to-dos the user marked "Not a to-do" (similar ones are skipped).
    public static let dismissedTasks = "dismissedTasks"
    /// Settings › Meeting Minutes.
    public static let minutesEmail = "minutesEmail"
    /// MinutesSendMode raw value; Ask when unset.
    public static let minutesSendMode = "minutesSendMode"
    public static let minutesOnlyCalendar = "minutesOnlyCalendar"
    public static let minutesIncludeActions = "minutesIncludeActions"
    public static let minutesIncludeDiscussion = "minutesIncludeDiscussion"
    public static let minutesUseName = "minutesUseName"
    public static let minutesIncludeTranscript = "minutesIncludeTranscript"
    /// Settings › Testing › Notify when processing finishes (absent = on).
    public static let processingNotice = "processingNotice"
    /// ProcessingNoticeLevel raw value; Runs of 3 or more when unset.
    public static let processingNoticeLevel = "processingNoticeLevel"
}

public enum ProcessingMode: String, CaseIterable, Identifiable, Sendable {
    /// Transcribe each conversation shortly after it ends. Freshest, more battery.
    case live
    /// Store compressed speech and transcribe while charging. Best battery.
    case batterySaver

    public var id: String { rawValue }
    public var title: String { self == .live ? "Near real-time" : "Battery saver" }
    public var detail: String {
        self == .live
            ? "Transcribes about 2 minutes after each conversation. Uses more battery."
            : "Saves speech securely and transcribes while your iPhone charges."
    }

    /// Whether processing may run now.
    public func mayProcess(isCharging: Bool, thermalIsSerious: Bool) -> Bool {
        if thermalIsSerious { return false }
        return self == .live || isCharging
    }
}

/// Version of the consent text. Bump when the onboarding terms change materially,
/// so returning users are asked again (keeps an auditable record).
public enum Consent {
    public static let currentVersion = 1
    public static func needsConsent(storedVersion: Int) -> Bool { storedVersion < currentVersion }
}

/// Groups consecutive speech clips into conversations separated by silence gaps.
public struct ConversationSegmenter: Sendable, Equatable {
    public var gap: Double
    public init(gap: Double = 120) { self.gap = gap }

    /// True when a clip starting at `clipStart` continues the conversation that last ended at `lastEnd`.
    public func continues(lastEnd: Double?, clipStart: Double) -> Bool {
        guard let lastEnd else { return false }
        return clipStart - lastEnd < gap
    }
}
