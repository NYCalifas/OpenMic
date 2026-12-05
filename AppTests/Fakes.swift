import Foundation
import OpenMicCore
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
    func rebuild() { rebuildCalls += 1; isRunning = false }
    func setSensitivity(_ value: Double) {}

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
    func transcribe(fileURL: URL) async throws -> [TranscribedLine] {
        if failingFiles.contains(fileURL.lastPathComponent) { throw OpenMicError.transcriptionFailed("fake") }
        return linesByFile[fileURL.lastPathComponent] ?? []
    }
}

final class FakeDiarizer: SpeakerDiarizing, @unchecked Sendable {
    var turns: [SpeakerTurn] = []
    func prepare() async throws {}
    func diarize(samples: [Float]) async throws -> [SpeakerTurn] { turns }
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

final class FakeSummarizer: Summarizing, @unchecked Sendable {
    var isAvailable = true
    var shouldFail = false
    private(set) var receivedTranscripts: [String] = []
    func digest(for labeledTranscript: String) async throws -> SummaryDigest {
        receivedTranscripts.append(labeledTranscript)
        if shouldFail { throw OpenMicError.intelligenceUnavailable("fake") }
        return SummaryDigest(title: "Launch sync", summary: "Discussed the launch.",
                             keyPoints: ["Launch moved to Friday"],
                             actionItems: [ActionItem(owner: "Me", task: "Tell design")],
                             topics: ["launch"])
    }
}

struct FakeAnswerer: RecallAnswering {
    var isAvailable = true
    func answer(question: String, excerpts: [RecallExcerpt]) async throws -> (answer: String, cited: [Int]) {
        ("Found \(excerpts.count)", excerpts.isEmpty ? [] : [1])
    }
}

/// In-memory audio: files are just names; samples are 1 s of silence per clip.
final class FakeAudioStore: AudioStoring, @unchecked Sendable {
    private(set) var deleted: [String] = []
    private(set) var deletedAll = false
    func url(for fileName: String) -> URL { URL(filePath: "/fake/\(fileName)") }
    func loadSamples(of clips: [AudioClipRef]) throws -> (samples: [Float], offsets: [String: TimeInterval]) {
        var offsets: [String: TimeInterval] = [:]
        for (index, clip) in clips.sorted(by: { $0.startedAt < $1.startedAt }).enumerated() {
            offsets[clip.fileName] = Double(index) * 10
        }
        return ([Float](repeating: 0, count: 16_000 * max(1, clips.count)), offsets)
    }
    func delete(_ fileName: String) { deleted.append(fileName) }
    func deleteAll() { deletedAll = true }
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
