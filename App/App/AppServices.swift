import Foundation
import OpenMicCore

/// Dependency container. `live` wires real iOS services; tests build their own
/// with fakes (AppTests/Fakes.swift). One place to swap a provider, e.g. a BYO-key
/// cloud summarizer in Phase 2.
@MainActor
struct AppServices {
    var capture: AudioCapturing
    var transcriber: TranscriptionProviding
    var diarizer: SpeakerDiarizing
    var embedder: EmbeddingProviding
    var summarizer: Summarizing
    var answerer: RecallAnswering
    var audioStore: AudioStoring
    var locationService: LocationService
    var conditions: DeviceConditionsProviding
    var notifications: NotificationScheduling
    var permissions: PermissionsProviding
    var background: BackgroundProcessingScheduling
    var settings: SettingsStore
    var reminders: RemindersSyncing?
    var calendar: CalendarProviding?
    /// Extra time from iOS so app-open catch-up never stops mid-save.
    var backgroundTime: BackgroundTimeGranting = UIKitBackgroundTime()

    static func live(settings: SettingsStore = SettingsStore()) -> AppServices {
        let store = FileAudioStore()
        return AppServices(
            capture: AudioCaptureEngine(store: store),
            // Settings › Transcripts › Transcription engine (Apple, or Whisper once downloaded).
            transcriber: EngineSwitchingTranscriptionService(apple: AppleSpeechTranscriptionService(),
                                                             whisper: WhisperKitTranscriptionService(),
                                                             settings: settings),
            diarizer: Diarization.makeDefault(),
            // Bundled MiniLM (Ask by meaning); Apple's model if the bundle lacks it.
            embedder: MiniLMEmbedding() ?? AppleSentenceEmbedding(),
            summarizer: FoundationModelsSummarizer(),
            answerer: FoundationModelsRecallAnswerer(),
            audioStore: store,
            locationService: LocationService(),
            conditions: SystemDeviceConditions(),
            notifications: NotificationService(),
            permissions: SystemPermissions(),
            background: BackgroundTaskScheduler(identifier: RecordingCoordinator.processingTaskID),
            settings: settings,
            reminders: RemindersSyncService(settings: settings),
            calendar: CalendarService(settings: settings))
    }
}
