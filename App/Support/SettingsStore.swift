import Foundation
import OpenMicCore

/// Typed access to user settings. Views keep using @AppStorage with the same
/// keys; services read through this type so tests can inject an isolated suite.
struct SettingsStore: @unchecked Sendable {
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var processingMode: ProcessingMode {
        ProcessingMode(rawValue: defaults.string(forKey: SettingsKey.processingMode) ?? "") ?? .live
    }
    /// Settings › Privacy › Delete audio after (upgrades the old "Keep audio recordings" switch).
    var audioRetention: AudioRetention {
        AudioRetention.stored(defaults.string(forKey: SettingsKey.audioRetention),
                              legacyKeepAudio: defaults.bool(forKey: SettingsKey.keepAudio))
    }
    /// Audio stays after processing (anything but "Right away").
    var keepsAudio: Bool { audioRetention != .rightAway }
    var voiceLearning: Bool { defaults.bool(forKey: SettingsKey.voiceLearning) }
    /// Settings › Learning Voices › Voice match (Balanced when unset).
    var voiceMatch: VoiceMatchLevel { VoiceMatchLevel.stored(defaults.string(forKey: SettingsKey.voiceMatch)) }
    /// Delete transcripts after: 30 days by default; 0 = Never.
    var retentionDays: Int {
        defaults.object(forKey: SettingsKey.retentionDays) == nil ? 30 : defaults.integer(forKey: SettingsKey.retentionDays)
    }
    /// Settings › Meetings (defaults until changed).
    var meetings: MeetingSettings {
        get {
            defaults.data(forKey: SettingsKey.meetingSettings)
                .flatMap { try? JSONDecoder().decode(MeetingSettings.self, from: $0) } ?? MeetingSettings()
        }
        nonmutating set { defaults.set(try? JSONEncoder().encode(newValue), forKey: SettingsKey.meetingSettings) }
    }
    var conversationGap: TimeInterval {
        let value = defaults.double(forKey: SettingsKey.conversationGapSeconds)
        return value > 0 ? value : 120
    }
    /// Settings › Transcripts › Cleanup (default Smart).
    var transcriptCleanup: TranscriptCleanupMode {
        TranscriptCleanupMode(rawValue: defaults.string(forKey: SettingsKey.transcriptCleanup) ?? "") ?? .default
    }

    /// Settings › Transcripts › Transcription engine (default Apple).
    var transcriptionEngine: TranscriptionEngine {
        TranscriptionEngine.stored(defaults.string(forKey: SettingsKey.transcriptionEngine))
    }

    /// Settings › Summaries › Check against transcript (default on).
    var checkSummaries: Bool { defaults.object(forKey: SettingsKey.checkSummaries) as? Bool ?? true }

    /// Settings › Testing › Notify when processing finishes (default on) and how often.
    var processingNotice: Bool { defaults.object(forKey: SettingsKey.processingNotice) as? Bool ?? true }
    var processingNoticeLevel: ProcessingNoticeLevel {
        ProcessingNoticeLevel.stored(defaults.string(forKey: SettingsKey.processingNoticeLevel))
    }

    /// Names from People (Settings › Other People), as recognition and cleanup hints.
    var peopleNames: [String] {
        guard let data = defaults.data(forKey: SettingsKey.peopleBook),
              let book = try? JSONDecoder().decode(PeopleBook.self, from: data) else { return [] }
        return book.people.map(\.name)
    }

    /// Words the user keeps correcting, used as transcription hints. Stored on device only.
    var personalVocabulary: PersonalVocabulary {
        get {
            guard let data = defaults.data(forKey: SettingsKey.personalVocabulary),
                  let value = try? JSONDecoder().decode(PersonalVocabulary.self, from: data) else { return PersonalVocabulary() }
            return value
        }
        nonmutating set { defaults.set(try? JSONEncoder().encode(newValue), forKey: SettingsKey.personalVocabulary) }
    }

    /// All-time talk time (survives retention cleanup).
    var talkTimeLedger: TalkTimeLedger {
        get {
            guard let data = defaults.data(forKey: SettingsKey.talkTimeLedger),
                  let value = try? JSONDecoder().decode(TalkTimeLedger.self, from: data) else { return TalkTimeLedger() }
            return value
        }
        nonmutating set { defaults.set(try? JSONEncoder().encode(newValue), forKey: SettingsKey.talkTimeLedger) }
    }

    /// "Flag this moment" taps from the Watch.
    var flagLedger: FlagLedger {
        get {
            guard let data = defaults.data(forKey: SettingsKey.flagLedger),
                  let value = try? JSONDecoder().decode(FlagLedger.self, from: data) else { return FlagLedger() }
            return value
        }
        nonmutating set { defaults.set(try? JSONEncoder().encode(newValue), forKey: SettingsKey.flagLedger) }
    }

    /// When the iPhone was listening, for the Watch backup mic.
    var listeningLog: ListeningLog {
        get {
            guard let data = defaults.data(forKey: SettingsKey.listeningLog),
                  let value = try? JSONDecoder().decode(ListeningLog.self, from: data) else { return ListeningLog() }
            return value
        }
        nonmutating set { defaults.set(try? JSONEncoder().encode(newValue), forKey: SettingsKey.listeningLog) }
    }

    var vadSensitivity: Double { defaults.object(forKey: SettingsKey.vadSensitivity) as? Double ?? 0.5 }

    var wantsListening: Bool {
        get { defaults.bool(forKey: SettingsKey.wantsListening) }
        nonmutating set { defaults.set(newValue, forKey: SettingsKey.wantsListening) }
    }

    var micChoice: MicChoice {
        get { defaults.string(forKey: SettingsKey.micChoice).flatMap(MicChoice.init(rawValue:)) ?? .iPhone }
        nonmutating set { defaults.set(newValue.rawValue, forKey: SettingsKey.micChoice) }
    }

    var recognizeOthers: Bool { defaults.bool(forKey: SettingsKey.recognizeOthers) }

    var listeningHeartbeat: Date? {
        get { defaults.object(forKey: SettingsKey.listeningHeartbeat) as? Date }
        nonmutating set { defaults.set(newValue, forKey: SettingsKey.listeningHeartbeat) }
    }

    // MARK: Consent record (auditable: which terms, when)

    var consentVersion: Int { defaults.integer(forKey: SettingsKey.consentVersion) }
    var consentDate: Date? { defaults.object(forKey: SettingsKey.consentDate) as? Date }
    var needsConsent: Bool { Consent.needsConsent(storedVersion: consentVersion) }

    func recordConsent(at date: Date = .now) {
        defaults.set(Consent.currentVersion, forKey: SettingsKey.consentVersion)
        defaults.set(date, forKey: SettingsKey.consentDate)
    }
}
