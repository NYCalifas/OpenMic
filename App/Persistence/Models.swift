import Foundation
import OpenMicCore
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
    /// Lists sort by date. Without this index SQLite sorted whole rows in a temporary file, so
    /// every list load wrote the full table to disk (17 GB in a day on build 202612171307).
    #Index<Conversation>([\.startedAt])

    var id: UUID = UUID()
    /// Not read anywhere. A marker added with the index above: SwiftData doesn't add an index to an existing
    /// database unless a stored property changes too. Keep it, or upgrades lose the index.
    var schemaRevision: Int = 1
    var startedAt: Date = Date()
    var endedAt: Date = Date()

    // Summary (filled by Summarizer via Foundation Models)
    var title: String = "Untitled conversation"
    var summary: String = ""
    var keyPoints: [String] = []
    var actionItems: [ActionItem] = []
    var topics: [String] = []

    // Editable, source-linked versions of the summary (the plain fields above
    // mirror these for lists and search). See OpenMicCore/Editing.
    var summaryItems: [SourcedText] = []
    var keyPointItems: [SourcedText] = []
    var taskItems: [TaskItem] = []
    /// Extra sections for meeting minutes / the Gist (decisions, worth remembering…).
    var noteItems: [SourcedText] = []
    /// ConversationKind raw value. Nil = summarized before types existed (plain format A).
    var kindRaw: String?
    /// The user picked the type from the badge; detection won't change it.
    var kindIsUserSet: Bool = false
    /// Why OpenMic chose the type ("from your calendar").
    var kindReason: String?
    /// The calendar event this conversation happened in (opt-in, on device).
    var calendarTitle: String?
    var calendarAttendees: [String] = []
    var calendarLocation: String?
    var calendarStart: Date?
    var calendarEnd: Date?
    /// "Minutes ready" notification shown (once per meeting).
    var minutesPromptedAt: Date?
    /// The user sent the minutes from the email sheet ("Sent to work · time").
    var minutesSentAt: Date?
    /// The transcript changed since the summary was generated.
    var needsSummaryUpdate: Bool = false
    /// When the summary was last checked against the transcript, and what the check changed.
    var summaryCheckedAt: Date?
    var summaryCorrections: Int = 0
    /// Transcript removed by retention; summary, key points and to-dos are kept (and searchable).
    var isArchived: Bool = false
    /// [MeetingSpan] JSON: unscheduled meetings found in this conversation (Settings › Meetings).
    var meetingSpansData: Data?
    /// When meeting detection last ran on it (nil = not yet; older conversations wait for the backfill).
    var meetingCheckedAt: Date?

    var statusRaw: String = ConversationStatus.recording.rawValue

    /// Diarizer key ("1", "2", …) → display name ("Me", "Maya"). Set by the user per conversation.
    var speakerNames: [String: String] = [:]
    /// Names OpenMic is fairly but not fully sure of ("Maya?"), shown for the user to confirm.
    /// Never used in summaries until confirmed.
    var speakerSuggestions: [String: String] = [:]
    /// Audio clips that make up this conversation, kept until diarization finishes.
    var audioClips: [AudioClipRef] = []
    /// Why voices weren't separated (nil when they were, or before this was recorded).
    var speakerIssueRaw: String?

    // Where it happened (optional, on-device only). See LocationService.
    var latitude: Double?
    var longitude: Double?
    /// Shown place name: the Place's name (custom, Home/Work, or geocoded). See PlaceStore.
    var placeName: String?
    /// What reverse geocoding returned for this conversation (kept when the place is renamed).
    var geocodedName: String?
    /// The Place this conversation belongs to (PlaceBook, on device).
    var placeID: UUID?

    /// TranscriptionEngine raw value of the engine that wrote the transcript (nil = Apple, before 2026-12-09).
    var transcriptionEngineRaw: String?
    /// Re-transcribe was asked for and waits for the charger (Settings › Transcripts or the ••• menu).
    var retranscribeRequestedAt: Date?
    /// The new transcript is saved but cleanup and the summary still need redoing. Set so that a
    /// Re-transcribe cut off by the app closing finishes next time instead of leaving the old
    /// summary on the new transcript (bug 2026-12-13).
    var retranscribeFinishPending: Bool = false
    /// RetranscribeUndo JSON of the transcript before the last Re-transcribe (Undo).
    @Attribute(.externalStorage) var previousTranscript: Data?

    @Relationship(deleteRule: .cascade, inverse: \TranscriptSegment.conversation)
    var segments: [TranscriptSegment] = []

    @Relationship(deleteRule: .cascade, inverse: \MemoryChunk.conversation)
    var chunks: [MemoryChunk] = []

    init(startedAt: Date = .now) {
        self.startedAt = startedAt
        self.endedAt = startedAt
    }

    var transcriptionEngine: TranscriptionEngine { TranscriptionEngine.stored(transcriptionEngineRaw) }
    /// Re-transcribe needs the audio, which "Delete audio after" may have removed.
    var canRetranscribe: Bool { !audioClips.isEmpty && !segments.isEmpty && status == .summarized && !isArchived }

    var status: ConversationStatus {
        get { ConversationStatus(rawValue: statusRaw) ?? .recording }
        set { statusRaw = newValue.rawValue }
    }

    var duration: TimeInterval { endedAt.timeIntervalSince(startedAt) }

    var orderedSegments: [TranscriptSegment] { segments.sorted { $0.startedAt < $1.startedAt } }

    var plainTranscript: String {
        orderedSegments.map(\.text).joined(separator: " ")
    }

    /// Plain lines for OpenMicCore (chunking, labeled transcript).
    var transcriptLines: [TranscriptLine] {
        orderedSegments.map { TranscriptLine(id: $0.id, start: $0.startedAt, text: $0.text, speakerKey: $0.speakerKey) }
    }

    /// Transcript with speaker turns, e.g. "Me: …\nSpeaker 2: …" — what the LLM sees.
    var labeledTranscript: String { Chunker.labeledTranscript(transcriptLines, speakerName: speakerName(for:)) }

    /// Speakers in order of appearance. Reads each segment once (no sort of the models).
    var speakerKeys: [String] {
        let keyed = segments.compactMap { segment in segment.speakerKey.map { (start: segment.startedAt, key: $0) } }
        var seen = Set<String>()
        return keyed.sorted { $0.start < $1.start }.compactMap { seen.insert($0.key).inserted ? $0.key : nil }
    }

    func speakerName(for key: String) -> String {
        speakerNames[key] ?? "Speaker \(key)"
    }

    /// Deleted (or detached) while a view still holds it. Reading its stored properties
    /// then traps inside SwiftData, so views skip it (crash seen in builds 8–12).
    var isGone: Bool { isDeleted || modelContext == nil }

    /// Saved without a summary and summarized later (Apple Intelligence off, busy or too slow):
    /// "Summary waiting" on its Today card.
    var isWaitingForSummary: Bool {
        status == .summarized && needsSummaryUpdate && !isArchived && summary.isEmpty
    }

    /// For the screen only: an unconfirmed suggestion shows as "Maya?".
    var speakerIssue: SpeakerIssue? {
        get { speakerIssueRaw.flatMap(SpeakerIssue.init(rawValue:)) }
        set { speakerIssueRaw = newValue?.rawValue }
    }

    func displayName(for key: String) -> String {
        speakerNames[key] ?? speakerSuggestions[key].map { "\($0)?" } ?? "Speaker \(key)"
    }

    var kind: ConversationKind? {
        get { kindRaw.flatMap(ConversationKind.init(rawValue:)) }
        set { kindRaw = newValue?.rawValue }
    }

    func notes(_ section: SummarySection) -> [SourcedText] { noteItems.filter { $0.section == section } }

    /// Meetings found in the transcript (start and end cues, turn-taking, quiet).
    var meetingSpans: [MeetingSpan] {
        get { meetingSpansData.flatMap { try? JSONDecoder().decode([MeetingSpan].self, from: $0) } ?? [] }
        set { meetingSpansData = newValue.isEmpty ? nil : try? JSONEncoder().encode(newValue) }
    }

    /// The meeting that makes up most (60%+) of this conversation, if one was found.
    var detectedMeeting: MeetingSpan? {
        let length = max(duration, 1)
        return meetingSpans.first { $0.duration / length >= 0.6 }
    }

    /// Gets the "Meeting: " title: calendar meeting, marked by you, or found with high confidence.
    var isSureMeeting: Bool {
        MeetingTitle.isSureMeeting(kind: kind, hasCalendarEvent: calendarTitle != nil, userSet: kindIsUserSet,
                                   detected: detectedMeeting?.confidence)
    }

    /// Meetings that are only part of this conversation and weren't split out (shown as a band with Split).
    var meetingBands: [MeetingSpan] {
        let main = detectedMeeting
        return meetingSpans.filter { $0 != main }
    }

    /// To-dos the user hasn't deleted.
    var visibleTasks: [TaskItem] { taskItems.filter { !$0.isDeleted } }

    /// Copies the editable items into the plain fields used by lists and search.
    func syncMirrors() {
        summary = summaryItems.map(\.text).joined(separator: " ")
        keyPoints = keyPointItems.map(\.text)
        actionItems = visibleTasks.map { ActionItem(owner: $0.owner, task: $0.task) }
    }

    /// Conversations summarized before source links existed (and sample data) only
    /// have plain fields: split them into items and find likely sources by keywords.
    func backfillSourcedItems() {
        guard summaryItems.isEmpty, keyPointItems.isEmpty, taskItems.isEmpty else { return }
        let lines = orderedSegments.map { (id: $0.id, text: $0.text) }
        var sentences: [String] = []
        summary.enumerateSubstrings(in: summary.startIndex..., options: .bySentences) { sentence, _, _, _ in
            if let text = sentence?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { sentences.append(text) }
        }
        summaryItems = sentences.map { SourcedText(text: $0, sourceIDs: SourceMatcher.match($0, in: lines)) }
        keyPointItems = keyPoints.map { SourcedText(text: $0, sourceIDs: SourceMatcher.match($0, in: lines)) }
        taskItems = actionItems.map {
            TaskItem(task: $0.task, owner: $0.owner, sourceIDs: SourceMatcher.match($0.task, in: lines),
                     dueDate: Self.mentionedDate(in: $0.task, relativeTo: startedAt))
        }
    }

    /// A date written in a to-do ("on Dec 15", "before April 1"). `reference` is kept for
    /// future relative-date handling; NSDataDetector resolves words like "Friday" from today.
    static func mentionedDate(in text: String, relativeTo reference: Date) -> Date? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        var found: Date?
        detector.enumerateMatches(in: text, options: [], range: range) { match, _, stop in
            guard let match, let date = match.date else { return }
            // "before April 1" / "until March 3" come back as a range starting now:
            // the date that was mentioned is where the range ends.
            found = match.duration > 0 ? date.addingTimeInterval(match.duration) : date
            stop.pointee = true
        }
        return found
    }
}

/// A commitment someone made, attributed to the person who said it.
struct ActionItem: Codable, Hashable, Sendable {
    var owner: String
    var task: String
}

/// One captured audio file and where it sits on the wall clock.
struct AudioClipRef: Codable, Hashable, Sendable {
    var fileName: String
    var startedAt: Date
    var endedAt: Date
}

enum ConversationStatus: String, Codable, CaseIterable, Sendable {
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
    /// What speech recognition heard, kept when the user corrects the text (for Revert).
    var originalText: String?
    /// Heard by the Apple Watch backup mic while the iPhone wasn't listening.
    var recordedOnWatch: Bool = false
    /// The text was tidied by OpenMic's cleanup pass (not by the user); `originalText` is what was heard.
    var cleanedByOpenMic: Bool = false
    /// The user restored what was heard: cleanup leaves this line alone from now on.
    var keepAsHeard: Bool = false
    /// When each word was said (JSON `[WordTime]`, seconds from `startedAt`), so a line that
    /// holds two voices can be cut where the voice changes. Nil for older lines.
    var wordTimesData: Data?
    var conversation: Conversation?

    var isEdited: Bool { originalText != nil }
    var wordTimes: [WordTime] {
        get { WordTime.decode(wordTimesData) }
        set { wordTimesData = WordTime.encode(newValue) }
    }
    /// Edited by the user (not just cleaned up).
    var isUserEdited: Bool { originalText != nil && !cleanedByOpenMic }

    init(startedAt: Date, endedAt: Date, text: String, speakerKey: String? = nil) {
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.text = text
        self.speakerKey = speakerKey
    }
}

/// A unit of semantic recall (RAG): a ~150–250 word window of transcript, or a
/// conversation's summary, key points and to-dos.
@Model
final class MemoryChunk {
    enum Kind: String { case transcript, summary }

    var id: UUID = UUID()
    var startedAt: Date = Date()
    var text: String = ""
    /// Legacy Float32 vector (chunks indexed before compact storage).
    @Attribute(.externalStorage) var embeddingData: Data = Data()
    /// Compact int8 vector: a quarter of the size, same ranking.
    var embeddingInt8: Data = Data()
    var embeddingModel: String = ""
    var kindRaw: String = Kind.transcript.rawValue
    var conversation: Conversation?

    init(startedAt: Date, text: String, embedding: [Float], embeddingModel: String, kind: Kind = .transcript) {
        self.startedAt = startedAt
        self.text = text
        self.embeddingInt8 = Data(VectorMath.quantize(embedding))
        self.embeddingModel = embeddingModel
        self.kindRaw = kind.rawValue
    }

    var kind: Kind { Kind(rawValue: kindRaw) ?? .transcript }

    var embedding: [Float] {
        embeddingInt8.isEmpty ? VectorMath.decode([UInt8](embeddingData)) : VectorMath.dequantize([UInt8](embeddingInt8))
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
    /// Set when transcription gave up; the clip waits for Try Again (or the next charge).
    var failedAt: Date?

    init(fileName: String, startedAt: Date, endedAt: Date, conversationID: UUID) {
        self.fileName = fileName
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.conversationID = conversationID
    }
}

/// A stretch when listening was paused without the user asking (call, another app,
/// iOS closing OpenMic). Shown as "Paused 2:14–2:31 PM (call)" markers.
@Model
final class ListeningGap {
    var startedAt: Date = Date()
    var endedAt: Date = Date()
    var causeRaw: String = GapCause.other.rawValue

    init(_ record: ListeningGapRecord) {
        startedAt = record.start
        endedAt = record.end
        causeRaw = record.cause.rawValue
    }

    var record: ListeningGapRecord {
        ListeningGapRecord(start: startedAt, end: endedAt, cause: GapCause(rawValue: causeRaw) ?? .other)
    }
}

extension Conversation {
    /// Late audio (from the Watch backup mic) may still join: not summarized, archived or failed.
    var acceptsLateAudio: Bool {
        !isArchived && (status == .recording || status == .pending || status == .transcribed)
    }
}

extension Array where Element == Conversation {
    /// Only conversations that still exist (see `Conversation.isGone`).
    var live: [Conversation] { filter { !$0.isGone } }
}
