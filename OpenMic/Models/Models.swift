import Foundation
import SwiftData

// MARK: - Persistence model (SwiftData)
//
// Conversation  1 ──< TranscriptSegment      (what was said, with timestamps)
// Conversation  1 ──< MemoryChunk            (retrieval units with embeddings for "Ask")
//
// Raw audio is NOT a model. Audio files are temporary and deleted after
// transcription unless the user opts in to keeping them (privacy by default).

@Model
final class Conversation {
    var id: UUID = UUID()
    var startedAt: Date = Date()
    var endedAt: Date = Date()

    // Summary (filled by Summarizer via Foundation Models)
    var title: String = "Untitled conversation"
    var summary: String = ""
    var keyPoints: [String] = []
    var actionItems: [ActionItem] = []
    var topics: [String] = []
    var statusRaw: String = ConversationStatus.recording.rawValue

    /// Diarizer key ("1", "2", …) → display name ("Me", "Maya"). Set by the user per conversation.
    var speakerNames: [String: String] = [:]
    /// Audio clips that make up this conversation, kept until diarization finishes.
    var audioClips: [AudioClipRef] = []

    // Where it happened (optional, on-device only). See LocationService.
    var latitude: Double?
    var longitude: Double?
    var placeName: String?

    @Relationship(deleteRule: .cascade, inverse: \TranscriptSegment.conversation)
    var segments: [TranscriptSegment] = []

    @Relationship(deleteRule: .cascade, inverse: \MemoryChunk.conversation)
    var chunks: [MemoryChunk] = []

    init(startedAt: Date = .now) {
        self.startedAt = startedAt
        self.endedAt = startedAt
    }

    var status: ConversationStatus {
        get { ConversationStatus(rawValue: statusRaw) ?? .recording }
        set { statusRaw = newValue.rawValue }
    }

    var duration: TimeInterval { endedAt.timeIntervalSince(startedAt) }

    var orderedSegments: [TranscriptSegment] { segments.sorted { $0.startedAt < $1.startedAt } }

    var plainTranscript: String {
        orderedSegments.map(\.text).joined(separator: " ")
    }

    /// Transcript with speaker turns, e.g. "Me: …\nSpeaker 2: …" — what the LLM sees.
    var labeledTranscript: String {
        var lines: [String] = []
        var lastKey: String?
        for segment in orderedSegments {
            if lines.isEmpty || segment.speakerKey != lastKey {
                let name = segment.speakerKey.map(speakerName(for:)) ?? "Unknown"
                lines.append("\(name): \(segment.text)")
                lastKey = segment.speakerKey
            } else {
                lines[lines.count - 1] += " " + segment.text
            }
        }
        return lines.joined(separator: "\n")
    }

    var speakerKeys: [String] {
        var seen: [String] = []
        for key in orderedSegments.compactMap(\.speakerKey) where !seen.contains(key) { seen.append(key) }
        return seen
    }

    func speakerName(for key: String) -> String {
        speakerNames[key] ?? "Speaker \(key)"
    }
}

/// A commitment someone made, attributed to the person who said it.
struct ActionItem: Codable, Hashable {
    var owner: String
    var task: String
}

/// One captured audio file and where it sits on the wall clock.
struct AudioClipRef: Codable, Hashable {
    var fileName: String
    var startedAt: Date
    var endedAt: Date
}

enum ConversationStatus: String, Codable, CaseIterable {
    case recording      // still capturing speech
    case pending        // audio captured, waiting for transcription (e.g. until charging)
    case transcribed    // transcript ready; speaker labels + summary pending
    case summarized     // fully processed
    case failed
}

@Model
final class TranscriptSegment {
    var id: UUID = UUID()
    var startedAt: Date = Date()
    var endedAt: Date = Date()
    var text: String = ""
    /// Diarizer speaker key ("1", "2", …), stable within one conversation.
    /// Display names live in `Conversation.speakerNames`.
    var speakerKey: String?
    var conversation: Conversation?

    init(startedAt: Date, endedAt: Date, text: String, speakerKey: String? = nil) {
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.text = text
        self.speakerKey = speakerKey
    }
}

/// A ~150–250 word window of transcript used for semantic recall (RAG).
@Model
final class MemoryChunk {
    var id: UUID = UUID()
    var startedAt: Date = Date()
    var text: String = ""
    /// Float32 vector stored as raw bytes (compact, fast to load).
    @Attribute(.externalStorage) var embeddingData: Data = Data()
    var embeddingModel: String = ""
    var conversation: Conversation?

    init(startedAt: Date, text: String, embedding: [Float], embeddingModel: String) {
        self.startedAt = startedAt
        self.text = text
        self.embeddingData = embedding.withUnsafeBufferPointer { Data(buffer: $0) }
        self.embeddingModel = embeddingModel
    }

    var embedding: [Float] {
        embeddingData.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
}

/// Audio segment captured to disk, waiting for (deferred) transcription.
/// Stored as a lightweight model so the queue survives app termination.
@Model
final class PendingAudio {
    var id: UUID = UUID()
    var fileName: String = ""
    var startedAt: Date = Date()
    var endedAt: Date = Date()
    var conversationID: UUID = UUID()
    var attempts: Int = 0

    init(fileName: String, startedAt: Date, endedAt: Date, conversationID: UUID) {
        self.fileName = fileName
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.conversationID = conversationID
    }
}
