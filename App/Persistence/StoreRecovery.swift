import Foundation
import SwiftData
import os

/// Brings back conversations from a store that was set aside (`Persistence.setAside`).
///
/// Build 202612070530 and earlier could set the database aside when iOS woke the app
/// before the first unlock after a restart (the store was locked, not broken). The data
/// was kept as `default.corrupt-<time>.store`. This copies what is missing back into
/// the current store, once per set-aside file, and never deletes the set-aside file.
@MainActor
enum StoreRecovery {
    struct Result: Equatable {
        var conversations = 0
        var pendingClips = 0
        var duplicatesRemoved = 0
    }

    static let doneKey = "recoveredStores"
    private static let log = Logger(subsystem: "app.openmic", category: "persistence")

    /// Recovers every set-aside store not handled yet. Runs once per file.
    @discardableResult
    static func recoverIfNeeded(into context: ModelContext,
                                defaults: UserDefaults = .standard,
                                backups: [URL] = Persistence.setAsideStores(),
                                audioFileExists: (String) -> Bool) async -> Result {
        var done = Set(defaults.stringArray(forKey: doneKey) ?? [])
        var total = Result()
        for backup in backups where !done.contains(backup.lastPathComponent) {
            do {
                let result = try await recover(from: backup, into: context, audioFileExists: audioFileExists)
                total.conversations += result.conversations
                total.pendingClips += result.pendingClips
                total.duplicatesRemoved += result.duplicatesRemoved
                log.notice("Recovered \(result.conversations) conversations from \(backup.lastPathComponent, privacy: .public)")
                done.insert(backup.lastPathComponent)
            } catch {
                // Leave it for the next launch; the file stays untouched either way.
                log.error("Couldn't read \(backup.lastPathComponent, privacy: .public): \(error.localizedDescription)")
            }
        }
        defaults.set(Array(done).sorted(), forKey: doneKey)
        return total
    }

    static func recover(from backup: URL, into context: ModelContext,
                        audioFileExists: (String) -> Bool) async throws -> Result {
        // Work on a copy, so opening (and any automatic migration) never changes the original.
        let fileManager = FileManager.default
        let work = fileManager.temporaryDirectory.appending(path: "recovery-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: work) }
        let copy = work.appending(path: "old.store")
        try fileManager.copyItem(at: backup, to: copy)
        for suffix in ["-wal", "-shm"] where fileManager.fileExists(atPath: backup.path + suffix) {
            try fileManager.copyItem(atPath: backup.path + suffix, toPath: copy.path + suffix)
        }

        let schema = Schema(Persistence.models)
        let old = try ModelContainer(for: schema, configurations: ModelConfiguration("recovery", schema: schema, url: copy))
        let oldContext = ModelContext(old)
        // A context doesn't retain its container: keep it alive until we're done reading.
        defer { withExtendedLifetime(old) {} }

        let current = try context.fetch(FetchDescriptor<Conversation>())
        let currentIDs = Set(current.map(\.id))
        var result = Result()
        var recoveredFiles: Set<String> = []

        let oldConversations = try oldContext.fetch(FetchDescriptor<Conversation>(sortBy: [SortDescriptor(\.startedAt)]))
        for (index, source) in oldConversations.enumerated() where !currentIDs.contains(source.id) {
            restore(source, into: context)
            recoveredFiles.formUnion(source.audioClips.map(\.fileName))
            result.conversations += 1
            if index.isMultiple(of: 10) { await Task.yield() }   // keep the screen responsive
        }

        // Audio that was waiting to be transcribed. Skip files the current store already uses.
        let usedFiles = Set(current.flatMap { $0.audioClips.map(\.fileName) })
            .union(((try? context.fetch(FetchDescriptor<PendingAudio>())) ?? []).map(\.fileName))
        for clip in try oldContext.fetch(FetchDescriptor<PendingAudio>())
        where !usedFiles.contains(clip.fileName) && audioFileExists(clip.fileName) {
            let pending = PendingAudio(fileName: clip.fileName, startedAt: clip.startedAt,
                                       endedAt: clip.endedAt, conversationID: clip.conversationID)
            pending.attempts = clip.attempts
            pending.failedAt = clip.failedAt
            context.insert(pending)
            result.pendingClips += 1
        }

        // While the old store was set aside, its leftover audio looked unclaimed and became
        // new conversations. Those are copies of recovered ones: remove them.
        for conversation in current where !conversation.audioClips.isEmpty
            && conversation.audioClips.allSatisfy({ recoveredFiles.contains($0.fileName) }) {
            context.delete(conversation)
            result.duplicatesRemoved += 1
        }

        for gap in (try? oldContext.fetch(FetchDescriptor<ListeningGap>())) ?? [] {
            context.insert(ListeningGap(gap.record))
        }
        try context.save()
        return result
    }

    private static func restore(_ source: Conversation, into context: ModelContext) {
        let target = Conversation(startedAt: source.startedAt)
        context.insert(target)
        target.id = source.id
        target.endedAt = source.endedAt
        target.title = source.title
        target.summary = source.summary
        target.keyPoints = source.keyPoints
        target.actionItems = source.actionItems
        target.topics = source.topics
        target.summaryItems = source.summaryItems
        target.keyPointItems = source.keyPointItems
        target.taskItems = source.taskItems
        target.noteItems = source.noteItems
        target.kindRaw = source.kindRaw
        target.kindIsUserSet = source.kindIsUserSet
        target.kindReason = source.kindReason
        target.calendarTitle = source.calendarTitle
        target.calendarAttendees = source.calendarAttendees
        target.calendarLocation = source.calendarLocation
        target.calendarStart = source.calendarStart
        target.calendarEnd = source.calendarEnd
        target.minutesPromptedAt = source.minutesPromptedAt
        target.minutesSentAt = source.minutesSentAt
        target.needsSummaryUpdate = source.needsSummaryUpdate
        target.isArchived = source.isArchived
        target.statusRaw = source.statusRaw
        target.speakerNames = source.speakerNames
        target.speakerSuggestions = source.speakerSuggestions
        target.audioClips = source.audioClips
        target.latitude = source.latitude
        target.longitude = source.longitude
        target.placeName = source.placeName
        target.geocodedName = source.geocodedName
        target.placeID = source.placeID
        for segment in source.segments {
            let copy = TranscriptSegment(startedAt: segment.startedAt, endedAt: segment.endedAt,
                                         text: segment.text, speakerKey: segment.speakerKey)
            copy.id = segment.id
            copy.originalText = segment.originalText
            copy.conversation = target
            context.insert(copy)
        }
        for chunk in source.chunks {
            let copy = MemoryChunk(startedAt: chunk.startedAt, text: chunk.text, embedding: [],
                                   embeddingModel: chunk.embeddingModel, kind: chunk.kind)
            copy.id = chunk.id
            copy.embeddingInt8 = chunk.embeddingInt8
            copy.embeddingData = chunk.embeddingData
            copy.conversation = target
            context.insert(copy)
        }
    }
}
