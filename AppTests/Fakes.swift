import Foundation
import OpenMicCore
import os
@testable import OpenMic

@MainActor
final class FakeCapture: AudioCapturing {
    var onEvent: (@MainActor (CaptureEvent) -> Void)?
    private(set) var isRunning = false
    var failuresBeforeSuccess = 0
    var startError: OpenMicError = .microphoneUnavailable
    private(set) var startCalls = 0
    private(set) var rebuildCalls = 0

    func start() throws {
        startCalls += 1
        if failuresBeforeSuccess > 0 {
            failuresBeforeSuccess -= 1
            throw startError
        }
        isRunning = true
    }
    func stop() { isRunning = false }
    private(set) var pauseCalls = 0
    func pause() { pauseCalls += 1; isRunning = false }
    func rebuild() { rebuildCalls += 1; isRunning = false }
    func setSensitivity(_ value: Double) {}
    private(set) var micChoice: MicChoice = .iPhone
    var airPodsConnected = true
    func setMicChoice(_ choice: MicChoice) { micChoice = choice }
    var activeMic: MicChoice { micChoice == .airPods && airPodsConnected ? .airPods : .iPhone }

    func emit(_ event: CaptureEvent) { onEvent?(event) }
}

@MainActor
final class FakePermissions: PermissionsProviding {
    var microphone: PermissionStatus = .granted
    var speech: PermissionStatus = .granted
    var grantOnRequest = true
    func requestMicrophone() async -> Bool { microphone = grantOnRequest ? .granted : .denied; return grantOnRequest }
    func requestSpeech() async -> Bool { grantOnRequest }
    func requestNotifications() async -> Bool { grantOnRequest }
}

@MainActor
final class FakeNotifications: NotificationScheduling {
    private(set) var paused: [ListeningSupervisor.PauseReason] = []
    private(set) var clears = 0
    func registerCategories() {}
    func notifyPaused(_ reason: ListeningSupervisor.PauseReason) { paused.append(reason) }
    func clearPaused() { clears += 1 }
    private(set) var stoppedAlertArmed = false
    func armStoppedAlert(after seconds: TimeInterval) { stoppedAlertArmed = true }
    func disarmStoppedAlert() { stoppedAlertArmed = false }
}

struct FakeConditions: DeviceConditionsProviding {
    var isCharging = false
    var thermalIsSerious = false
}

@MainActor
final class FakeBackground: BackgroundProcessingScheduling {
    private(set) var scheduled = 0
    func scheduleProcessing() { scheduled += 1 }
}

/// Returns canned lines per file; can be told to fail.
final class FakeTranscriber: TranscriptionProviding, @unchecked Sendable {
    var linesByFile: [String: [TranscribedLine]] = [:]
    var failingFiles: Set<String> = []
    func prepare() async throws {}
    private(set) var receivedVocabulary: [[String]] = []
    /// File names in the order they were transcribed.
    private(set) var transcribedFiles: [String] = []
    /// True from a transcription until `releaseMemory`, like Whisper's model.
    private(set) var isLoaded = false
    private(set) var releases = 0
    func releaseMemory() async { isLoaded = false; releases += 1 }
    func transcribe(fileURL: URL, vocabulary: [String]) async throws -> [TranscribedLine] {
        isLoaded = true
        receivedVocabulary.append(vocabulary)
        transcribedFiles.append(fileURL.lastPathComponent)
        if failingFiles.contains(fileURL.lastPathComponent) { throw OpenMicError.transcriptionFailed("fake") }
        return linesByFile[fileURL.lastPathComponent] ?? []
    }
    /// Set to support continuous transcription (times are seconds into the joined samples).
    var streamLines: [TranscribedLine]?
    private(set) var streamedSampleCounts: [Int] = []
    func transcribe(samples: [Float], vocabulary: [String]) async throws -> [TranscribedLine] {
        guard let streamLines else { throw OpenMicError.transcriptionFailed("no stream") }
        isLoaded = true
        streamedSampleCounts.append(samples.count)
        receivedVocabulary.append(vocabulary)
        return streamLines
    }
}

/// Uppercases the first letter and adds a period, or returns a fixed rewrite per line text.
final class FakeCleaner: TranscriptCleaning, @unchecked Sendable {
    var rewrites: [String: String] = [:]
    private(set) var windows: [TranscriptCleanup.Window] = []
    func clean(_ window: TranscriptCleanup.Window, mode: TranscriptCleanupMode, hints: [String]) async throws -> [Int: String] {
        windows.append(window)
        var out: [Int: String] = [:]
        for line in window.lines { out[line.number] = rewrites[line.text] ?? line.text }
        return out
    }
}

final class FakeDiarizer: SpeakerDiarizing, @unchecked Sendable {
    var turns: [SpeakerTurn] = []
    /// Average voice per speaker key; empty = no embeddings (like NoOpDiarizer).
    var voices: [String: [Float]] = [:]
    /// Thrown by every call when set (e.g. models not downloaded yet).
    var error: Error?
    /// Voices returned for audio shorter than 10 s (one line or one speaker's lines).
    var shortAudioVoices: [String: [Float]]?
    /// Voices by audio length in seconds, when a test needs different voices per line.
    var voicesBySeconds: [Int: [String: [Float]]] = [:]
    /// When set, each call notes whether this transcriber's model was still loaded.
    var watched: FakeTranscriber?
    private(set) var transcriberWasLoaded: [Bool] = []
    func prepare() async throws { if let error { throw error } }
    func diarize(samples: [Float]) async throws -> [SpeakerTurn] { turns }
    func diarizeWithVoices(samples: [Float]) async throws -> (turns: [SpeakerTurn], voices: [String: [Float]]) {
        if let watched { transcriberWasLoaded.append(watched.isLoaded) }
        if let error { throw error }
        if let byLength = voicesBySeconds[samples.count / 16_000] { return (turns, byLength) }
        // Short audio (a sampled line or speaker, < 10 s) can sound like someone else.
        if let shortAudioVoices, samples.count < 16_000 * 10 { return (turns, shortAudioVoices) }
        return (turns, voices)
    }
}

final class FakeVoiceStore: VoiceProfileStoring, @unchecked Sendable {
    var profile: VoiceProfile?
    init(_ profile: VoiceProfile? = nil) { self.profile = profile }
    func load() -> VoiceProfile? { profile }
    func save(_ profile: VoiceProfile) throws { self.profile = profile }
    func delete() { profile = nil }
    var people: [KnownVoice] = []
    func loadPeople() -> [KnownVoice] { people }
    func savePeople(_ people: [KnownVoice]) throws { self.people = people }
    func deletePeople() { people = [] }
}

/// Bag-of-words embedding over a tiny vocabulary: deterministic and good enough
/// to test ranking without NaturalLanguage.
struct FakeEmbedder: EmbeddingProviding {
    let modelID = "fake.bow.v1"
    let vocabulary = ["launch", "budget", "friday", "design", "lunch", "dentist", "contract", "maya"]
    func embed(_ text: String) -> [Float]? {
        let lower = text.lowercased()
        return VectorMath.normalized(vocabulary.map { lower.contains($0) ? 1.0 : 0.0 })
    }
}

/// Like a device where the sentence-embedding model is unavailable.
struct NilEmbedder: EmbeddingProviding {
    let modelID = "none"
    func embed(_ text: String) -> [Float]? { nil }
}

final class FakeSummarizer: Summarizing, @unchecked Sendable {
    var isAvailable = true
    var shouldFail = false
    var failure: OpenMicError = .intelligenceUnavailable("fake")
    var unavailableError: OpenMicError?
    /// Thrown instead of `failure` when set (for example a `ModelGate.ModelTimeout`).
    var thrown: (any Error)?
    private(set) var receivedTranscripts: [String] = []
    var digest = SummaryDigest(title: "Launch sync",
                               summary: [SourcedLine(text: "Discussed the launch.", lines: [1])],
                               keyPoints: [SourcedLine(text: "Launch moved to Friday", lines: [1])],
                               actionItems: [DigestTask(owner: "Me", task: "Tell design", lines: [2], tags: [.work])],
                               topics: ["launch"])
    private(set) var receivedContexts: [SummaryContext] = []
    /// Reported when the context asks for a check (like the real summarizer).
    var checkReport = SummaryCheckReport()
    func digest(for numberedTranscript: String, date: Date, context: SummaryContext) async throws -> SummaryDigest {
        receivedTranscripts.append(numberedTranscript)
        receivedContexts.append(context)
        if let thrown { throw thrown }
        if shouldFail { throw failure }
        var result = digest
        if context.checkAgainstTranscript { result.check = checkReport }
        return result
    }
}

struct FakeAnswerer: RecallAnswering {
    var isAvailable = true
    /// A fixed reply (e.g. an empty answer, or no citations) instead of "Found N".
    var reply: (answer: String, cited: [Int])?
    func answer(question: String, excerpts: [RecallExcerpt], facts: [ConversationFact],
                history: [RecallTurn]) async throws -> (answer: String, cited: [Int]) {
        reply ?? ("Found \(excerpts.count)", excerpts.isEmpty ? [] : [1])
    }
    /// What the model would rewrite a follow-up to; nil = no model rewrite (fallback path).
    var rewriteTo: FollowUpRewrite?
    func rewrite(followUp: String, history: [RecallTurn]) async -> FollowUpRewrite? { rewriteTo }
}

/// In-memory audio: files are just names; samples are 1 s of silence per clip.
final class FakeAudioStore: AudioStoring, @unchecked Sendable {
    private(set) var deleted: [String] = []
    private(set) var deletedAll = false
    /// Set to a real folder for tests that move files in (Watch clips).
    var root: URL?
    func url(for fileName: String) -> URL { (root ?? URL(filePath: "/fake")).appending(path: fileName) }
    func loadSamples(of clips: [AudioClipRef]) throws -> (samples: [Float], offsets: [String: TimeInterval]) {
        var offsets: [String: TimeInterval] = [:]
        for (index, clip) in clips.sorted(by: { $0.startedAt < $1.startedAt }).enumerated() {
            offsets[clip.fileName] = Double(index) * 10
        }
        return ([Float](repeating: 0, count: 16_000 * 10 * max(1, clips.count)), offsets)   // 10 s per clip
    }
    func delete(_ fileName: String) { deleted.append(fileName) }
    func deleteAll() { deletedAll = true }
    var onDisk: [StoredClip] = []
    func storedFileNames() -> [String] { onDisk.map(\.fileName) }
    /// Files opened to read their length, and whether any was opened on the main thread.
    private let opened = OSAllocatedUnfairLock(initialState: (names: [String](), onMain: false))
    var openedFiles: [String] { opened.withLock { $0.names } }
    var openedOnMainThread: Bool { opened.withLock { $0.onMain } }
    func clipInfo(_ fileName: String) -> StoredClip? {
        let isMain = Thread.isMainThread
        opened.withLock { $0.names.append(fileName); $0.onMain = $0.onMain || isMain }
        return onDisk.first { $0.fileName == fileName }
    }
}

func isolatedSettings(_ values: [String: Any] = [:]) -> SettingsStore {
    let suite = "OpenMicTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    values.forEach { defaults.set($0.value, forKey: $0.key) }
    return SettingsStore(defaults: defaults)
}

/// Collects values from main-actor callbacks.
@MainActor
final class Recorder<Value> {
    var values: [Value] = []
}

@MainActor
final class FakeCalendar: CalendarProviding {
    var isEnabled = true
    var events: [CalendarMatch] = []
    func event(overlapping start: Date, _ end: Date) -> CalendarMatch? {
        events.first { $0.start < end && $0.end > start }
    }
}

final class FakeReminders: RemindersSyncing {
    var isEnabled = true
    /// reminder id → (title, completed)
    var reminders: [String: (title: String, done: Bool)] = [:]
    private var next = 0
    func push(_ item: TaskItem, notes: String) -> String? {
        guard item.isMine, !item.isDeleted else {
            if let id = item.reminderID { reminders[id] = nil }
            return nil
        }
        let id = item.reminderID ?? { next += 1; return "R\(next)" }()
        reminders[id] = (item.task, item.isDone)
        return id
    }
    func isCompleted(reminderID: String) -> Bool? { reminders[reminderID]?.done }
}

/// Mutable value shared with closures in tests.
final class Box<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

/// Speech-presence results by file name; files not listed get no result (unknown).
final class FakeSpeechCheck: SpeechPresenceChecking, @unchecked Sendable {
    var byFile: [String: SpeechPresence] = [:]
    func check(fileURL: URL) async throws -> SpeechPresence {
        guard let heard = byFile[fileURL.lastPathComponent] else { throw OpenMicError.transcriptionFailed("no result") }
        return heard
    }

    static let typing = SpeechPresence(windows: [.init(start: 0, end: 20, speech: 0.02, typing: 0.9)])
    static func speech(_ ranges: [ClosedRange<Double>]) -> SpeechPresence {
        SpeechPresence(windows: ranges.map { .init(start: $0.lowerBound, end: $0.upperBound, speech: 0.9, typing: 0) })
    }
}

@MainActor
final class FakeProcessingNotifier: ProcessingNotifying {
    var notices: [ProcessingNotice] = []
    func processingFinished(_ notice: ProcessingNotice) { notices.append(notice) }
}
