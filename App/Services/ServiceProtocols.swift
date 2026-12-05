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
    case interruptionEnded(shouldResume: Bool)
    case routeChanged
    case mediaServicesReset
}

@MainActor
protocol AudioCapturing: AnyObject {
    var onEvent: (@MainActor (CaptureEvent) -> Void)? { get set }
    var isRunning: Bool { get }
    func start() throws
    func stop()
    /// Tear down and recreate the engine (after a media-services reset).
    func rebuild()
    func setSensitivity(_ value: Double)
}

// MARK: Speech

struct TranscribedLine: Sendable, Equatable {
    /// Offsets in seconds from the start of the audio file.
    let start: TimeInterval
    let end: TimeInterval
    let text: String
}

protocol TranscriptionProviding: Sendable {
    func prepare() async throws
    func transcribe(fileURL: URL) async throws -> [TranscribedLine]
}

protocol SpeakerDiarizing: Sendable {
    func prepare() async throws
    /// - Parameter samples: 16 kHz mono Float32.
    func diarize(samples: [Float]) async throws -> [SpeakerTurn]
}

// MARK: Intelligence

protocol EmbeddingProviding: Sendable {
    var modelID: String { get }
    func embed(_ text: String) -> [Float]?
}

/// Provider-neutral summary (no FoundationModels types), so fakes and future
/// providers (BYO API key, Sign in with ChatGPT) produce the same shape.
struct SummaryDigest: Sendable, Equatable {
    var title: String
    var summary: String
    var keyPoints: [String]
    var actionItems: [ActionItem]
    var topics: [String]
}

protocol Summarizing: Sendable {
    var isAvailable: Bool { get }
    func digest(for labeledTranscript: String) async throws -> SummaryDigest
}

struct RecallExcerpt: Sendable, Equatable {
    let number: Int
    let date: Date
    let placeName: String?
    let conversationTitle: String
    let text: String
}

protocol RecallAnswering: Sendable {
    var isAvailable: Bool { get }
    /// Returns the answer and the 1-based numbers of the excerpts it relied on.
    func answer(question: String, excerpts: [RecallExcerpt]) async throws -> (answer: String, cited: [Int])
}

// MARK: Storage, location, system

/// Where captured audio lives. Files are protected until first unlock and excluded from backup.
protocol AudioStoring: Sendable {
    func url(for fileName: String) -> URL
    /// Concatenates clips (oldest first) into one 16 kHz buffer; returns each clip's offset in seconds.
    func loadSamples(of clips: [AudioClipRef]) throws -> (samples: [Float], offsets: [String: TimeInterval])
    func delete(_ fileName: String)
    func deleteAll()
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

@MainActor
protocol NotificationScheduling {
    func registerCategories()
    func notifyPaused(_ reason: ListeningSupervisor.PauseReason)
    func clearPaused()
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
