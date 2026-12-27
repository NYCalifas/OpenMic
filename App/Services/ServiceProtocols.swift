import Foundation
import OpenMicCore

// Every system dependency sits behind a protocol so the pipeline can be tested
// with fakes (see AppTests/Fakes.swift) and providers can be swapped later
// (e.g. a BYO-key cloud summarizer in Phase 2) without touching callers.

// MARK: Capture

/// A finished slice of speech written to disk (16 kHz mono AAC).
struct CapturedSegment: Sendable, Equatable {
    let fileName: String
    let startedAt: Date
    let endedAt: Date
}

/// What the capture engine reports. Delivered on the main actor.
enum CaptureEvent: Sendable, Equatable {
    case speechStarted
    case speechEnded
    case level(Float)
    case segment(CapturedSegment)
    case interruptionBegan
    /// Sent just before `interruptionBegan` / `routeChanged` to say why (gap labels).
    case micMuted
    case headsetDisconnected
    case interruptionEnded(shouldResume: Bool)
    case routeChanged
    case mediaServicesReset
}

@MainActor
protocol AudioCapturing: AnyObject {
    var onEvent: (@MainActor (CaptureEvent) -> Void)? { get set }
    var isRunning: Bool { get }
    func start() throws
    /// User pause: stops capture and releases the audio session.
    func stop()
    /// Stops capture but keeps the audio session, so a restart works from the background.
    func pause()
    /// Tear down and recreate the engine (after a media-services reset).
    func rebuild()
    func setSensitivity(_ value: Double)
    /// Applies the mic choice; switches live (without deactivating the session) if running.
    func setMicChoice(_ choice: MicChoice)
    /// The mic actually in use (AirPods fall back to iPhone when disconnected).
    var activeMic: MicChoice { get }
}

// MARK: Speech

struct TranscribedLine: Sendable, Equatable {
    /// Offsets in seconds from the start of the audio file.
    let start: TimeInterval
    let end: TimeInterval
    let text: String
    /// The engine that heard it (shown as a tag on the conversation).
    var engine: TranscriptionEngine = .apple
    /// Word times relative to `start` (empty when the engine gave none).
    var words: [WordTime] = []
}

protocol TranscriptionProviding: Sendable {
    func prepare() async throws
    /// - Parameter vocabulary: names and words the user keeps correcting; used as
    ///   recognition hints (SpeechAnalyzer contextual strings). May be empty.
    func transcribe(fileURL: URL, vocabulary: [String]) async throws -> [TranscribedLine]
    /// One continuous pass over clips joined end to end (16 kHz mono Float32), so sentences
    /// that cross a clip edge stay whole and earlier context helps. Times are seconds into
    /// `samples`. Providers that can't do this throw, and callers go clip by clip instead.
    func transcribe(samples: [Float], vocabulary: [String]) async throws -> [TranscribedLine]
    /// Frees the model's memory now if nothing is being transcribed. It loads again on next use.
    func releaseMemory() async
}

extension TranscriptionProviding {
    func releaseMemory() async {}

    func transcribe(samples: [Float], vocabulary: [String]) async throws -> [TranscribedLine] {
        throw OpenMicError.transcriptionFailed("Continuous transcription isn't available")
    }
}

/// Hears whether a clip has anyone speaking in it (vs. keyboard typing, clicks, music),
/// so noise isn't transcribed into made-up lines like "Thank you. Thank you."
protocol SpeechPresenceChecking: Sendable {
    /// Speech and typing confidence for each second of the file. Times are seconds into it.
    func check(fileURL: URL) async throws -> SpeechPresence
}

/// Tidies transcript lines after recognition (Settings › Transcripts › Cleanup).
/// Results still pass `TranscriptCleanup.accept` before they're used.
protocol TranscriptCleaning: Sendable {
    /// Cleaned text by line number, for the window's lines (lines left out stay as heard).
    /// - Parameter hints: names and words likely in this conversation (people, attendees, corrections).
    func clean(_ window: TranscriptCleanup.Window, mode: TranscriptCleanupMode, hints: [String]) async throws -> [Int: String]
}

protocol SpeakerDiarizing: Sendable {
    func prepare() async throws
    /// - Parameter samples: 16 kHz mono Float32.
    func diarize(samples: [Float]) async throws -> [SpeakerTurn]
    /// Turns plus one average voice embedding per speaker, used to match speakers
    /// across 10-minute windows. Embeddings are never stored.
    func diarizeWithVoices(samples: [Float]) async throws -> (turns: [SpeakerTurn], voices: [String: [Float]])
}

extension SpeakerDiarizing {
    func diarizeWithVoices(samples: [Float]) async throws -> (turns: [SpeakerTurn], voices: [String: [Float]]) {
        (try await diarize(samples: samples), [:])
    }
}

// MARK: Intelligence

protocol EmbeddingProviding: Sendable {
    var modelID: String { get }
    func embed(_ text: String) -> [Float]?
}

/// A generated sentence plus the numbered transcript lines it came from.
struct SourcedLine: Sendable, Equatable {
    var text: String
    var lines: [Int] = []
    /// Summary only: topic group (a blank line separates groups) and an optional list label.
    var group: Int = 0
    var label: String?
    /// Notes only: which minutes / Gist section, what it's about, and a date if one was said.
    var section: SummarySection?
    var category: NoteCategory?
    var date: Date?
}

/// A generated to-do plus the numbered transcript lines it came from.
struct DigestTask: Sendable, Equatable {
    var owner: String
    var task: String
    var lines: [Int] = []
    var dueDate: Date?
    var tags: [TaskTag] = []
}

/// Provider-neutral summary (no FoundationModels types), so fakes and future
/// providers (BYO API key, Sign in with ChatGPT) produce the same shape.
/// Line numbers refer to `NumberedTranscript` ("[3] Maya: …").
struct SummaryDigest: Sendable, Equatable {
    var title: String
    var summary: [SourcedLine]
    var keyPoints: [SourcedLine]
    var actionItems: [DigestTask]
    var topics: [String]
    /// Meeting minutes / Gist sections (decisions, open questions, worth remembering…).
    var notes: [SourcedLine] = []
    /// Set when the summary was checked against the transcript: sentences fixed or removed.
    var check: SummaryCheckReport?
}

struct SummaryCheckReport: Sendable, Equatable {
    var corrections = 0
    var removed = 0
}

/// What the summarizer knows about the conversation besides the transcript.
struct SummaryContext: Sendable, Equatable {
    var kind: ConversationKind = .everyday
    var calendarTitle: String?
    var attendees: [String] = []
    /// Next occurrence of a repeating calendar meeting (filled in after generation; not sent to the model).
    var nextMeeting: Date?
    /// The owner's first name, so the model knows "Harvey" is the user ("you").
    var ownerName: String?
    /// Check every summary sentence against the lines it cites (Settings › Summaries).
    var checkAgainstTranscript = false
}

protocol Summarizing: Sendable {
    var isAvailable: Bool { get }
    /// Why summaries can't run right now (e.g. Apple Intelligence is off), when known.
    var unavailableError: OpenMicError? { get }
    /// - Parameter numberedTranscript: `NumberedTranscript.text` ("[n] Speaker: text" per line).
    /// - Parameter date: when the conversation happened (to resolve "Friday" into a due date).
    /// - Parameter context: meeting minutes vs. the Gist, plus the calendar event if any.
    func digest(for numberedTranscript: String, date: Date, context: SummaryContext) async throws -> SummaryDigest
    /// Which numbered lines ("[n] Speaker: text") open a meeting, show it was already underway,
    /// say it is nearing its end, or close it. Lines it isn't sure of are left out.
    func meetingCues(for numberedLines: String) async throws -> [Int: MeetingCueKind]
}

extension Summarizing {
    var unavailableError: OpenMicError? { nil }
    func meetingCues(for numberedLines: String) async throws -> [Int: MeetingCueKind] { [:] }
}

struct RecallExcerpt: Sendable, Equatable {
    let number: Int
    let date: Date
    let placeName: String?
    let conversationTitle: String
    let text: String
}

/// A previous question and answer in the same Ask thread (for follow-ups).
struct RecallTurn: Sendable, Equatable {
    let question: String
    let answer: String
    /// What was actually searched: the standalone version of a follow-up ("What day is the
    /// next meeting Juan set up?"), so a chain of follow-ups keeps the original subject.
    var query: String?
    /// The passages the answer cited, offered again to the next follow-up.
    var sources: [RecallSource] = []
}

/// A follow-up rewritten so it makes sense on its own, plus a 1–4 word topic label.
struct FollowUpRewrite: Sendable, Equatable {
    let question: String
    let topic: String
}

protocol RecallAnswering: Sendable {
    var isAvailable: Bool { get }
    /// Returns the answer and the 1-based numbers of the excerpts it relied on.
    /// `facts` back the lookup tools (to-dos, counts, people); `history` holds earlier turns.
    func answer(question: String, excerpts: [RecallExcerpt], facts: [ConversationFact],
                history: [RecallTurn]) async throws -> (answer: String, cited: [Int])
    /// Rewrites a follow-up ("What day?") as a standalone question from the earlier turns.
    /// nil when it can't (no model, busy, too slow): the caller falls back to `FollowUp`.
    func rewrite(followUp: String, history: [RecallTurn]) async -> FollowUpRewrite?
}

extension RecallAnswering {
    func rewrite(followUp: String, history: [RecallTurn]) async -> FollowUpRewrite? { nil }
}

// MARK: Reminders

/// Mirrors the user's own to-dos into Apple Reminders (opt-in, an "OpenMic" list).
@MainActor
protocol RemindersSyncing: AnyObject {
    var isEnabled: Bool { get }
    /// Creates, updates or removes the reminder for a to-do.
    /// Returns the reminder id to store, or nil when there is (now) no reminder.
    func push(_ item: TaskItem, notes: String) -> String?
    /// Whether the reminder is completed in Reminders; nil if it no longer exists.
    func isCompleted(reminderID: String) -> Bool?
}

// MARK: Calendar

/// Reads the user's calendar on device to spot meetings (opt-in). Nothing is written.
@MainActor
protocol CalendarProviding: AnyObject {
    var isEnabled: Bool { get }
    /// The timed event that overlaps this span the most, if any.
    func event(overlapping start: Date, _ end: Date) -> CalendarMatch?
}

// MARK: Storage, location, system

/// An audio file on disk, for recovering clips cut off when iOS closed the app.
struct StoredClip: Sendable, Equatable {
    let fileName: String
    let createdAt: Date
    let duration: TimeInterval
}

/// Where captured audio lives. Files are protected until first unlock and excluded from backup.
protocol AudioStoring: Sendable {
    func url(for fileName: String) -> URL
    /// Concatenates clips (oldest first) into one 16 kHz buffer; returns each clip's offset in seconds.
    func loadSamples(of clips: [AudioClipRef]) throws -> (samples: [Float], offsets: [String: TimeInterval])
    func delete(_ fileName: String)
    func deleteAll()
    /// Names of the audio files on disk. Only lists the folder: opens nothing, so it is safe at launch.
    func storedFileNames() -> [String]
    /// When a clip was made and how long it is. Opens and scans the file: never call it on the
    /// main thread. Nil if the file is missing, empty or unreadable.
    func clipInfo(_ fileName: String) -> StoredClip?
}

struct LocationFix: Sendable, Equatable {
    let latitude: Double
    let longitude: Double
}

@MainActor
protocol LocationProviding: AnyObject {
    var isEnabled: Bool { get }
    func fixForConversation() async -> LocationFix?
    func placeName(for fix: LocationFix) async -> String?
}

@MainActor
protocol DeviceConditionsProviding {
    var isCharging: Bool { get }
    var thermalIsSerious: Bool { get }
}

/// "Minutes ready" for a meeting: Send / Review First / Not Now.
@MainActor
protocol MinutesNotifying {
    func minutesReady(conversationID: UUID, title: String)
}

/// Settings › Testing: "44 of 44 conversations have completed processing."
@MainActor
protocol ProcessingNotifying {
    func processingFinished(_ notice: ProcessingNotice)
}

@MainActor
protocol NotificationScheduling {
    func registerCategories()
    func notifyPaused(_ reason: ListeningSupervisor.PauseReason)
    func clearPaused()
    /// Dead man's switch: a "Listening stopped" alert that fires unless re-armed
    /// before `seconds` pass. Re-armed while capture is alive, so it only shows if
    /// iOS closes OpenMic (the app can't send anything at the moment it's killed).
    func armStoppedAlert(after seconds: TimeInterval)
    func disarmStoppedAlert()
}

enum PermissionStatus: Sendable, Equatable { case notDetermined, granted, denied }

@MainActor
protocol PermissionsProviding {
    var microphone: PermissionStatus { get }
    var speech: PermissionStatus { get }
    func requestMicrophone() async -> Bool
    func requestSpeech() async -> Bool
    func requestNotifications() async -> Bool
}

@MainActor
protocol BackgroundProcessingScheduling {
    func scheduleProcessing()
}
