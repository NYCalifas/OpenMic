import Foundation
import Observation
import OpenMicCore
import SwiftData
import os

/// Turns captured speech into searchable memory:
///
///   CapturedSegment ─▶ PendingAudio queue (SwiftData, survives termination)
///        │  live: now · battery saver: while charging (BGProcessingTask)
///        ▼
///   transcribe ─▶ TranscriptSegment ─▶ conversation closes after the silence gap
///        ▼
///   diarize (who spoke) ─▶ delete audio (unless kept) ─▶ summarize ─▶ chunk + embed
///
/// All dependencies are injected so the whole flow is tested with fakes.
@MainActor
@Observable
final class ConversationProcessor {
    private(set) var isProcessing = false
    private(set) var pendingCount = 0
    private(set) var lastError: OpenMicError?

    struct Dependencies {
        var transcriber: TranscriptionProviding
        var diarizer: SpeakerDiarizing
        var embedder: EmbeddingProviding
        var summarizer: Summarizing
        var audioStore: AudioStoring
        var location: LocationProviding?
        var conditions: DeviceConditionsProviding
        var background: BackgroundProcessingScheduling
        var settings: SettingsStore
        var now: @MainActor () -> Date = { .now }
    }

    /// Below this many words a "conversation" is noise ("ok", "thanks") and is dropped.
    static let minimumWords = 8
    /// ~1 h of 16 kHz audio ≈ 230 MB. Longer sessions use FluidAudio's streaming diarizer (Phase 2).
    static let maxDiarizationSamples = 16_000 * 3_600

    let context: ModelContext
    private let deps: Dependencies
    private let processingRetry = RetryPolicy.processing
    private let log = Logger(subsystem: "app.openmic", category: "pipeline")
    private var currentConversation: Conversation?

    init(context: ModelContext, dependencies: Dependencies) {
        self.context = context
        self.deps = dependencies
        refreshPendingCount()
    }

    func dismissError() { lastError = nil }

    // MARK: Intake

    /// Assigns a clip to the open conversation, or starts a new one after a silence gap.
    func enqueue(_ segment: CapturedSegment) {
        let segmenter = ConversationSegmenter(gap: deps.settings.conversationGap)
        let conversation: Conversation
        if let current = currentConversation,
           segmenter.continues(lastEnd: current.endedAt.timeIntervalSinceReferenceDate,
                               clipStart: segment.startedAt.timeIntervalSinceReferenceDate) {
            conversation = current
        } else {
            conversation = Conversation(startedAt: segment.startedAt)
            context.insert(conversation)
            currentConversation = conversation
            tagLocation(of: conversation)
        }
        conversation.endedAt = segment.endedAt
        conversation.status = .pending
        conversation.audioClips.append(AudioClipRef(fileName: segment.fileName,
                                                    startedAt: segment.startedAt, endedAt: segment.endedAt))
        context.insert(PendingAudio(fileName: segment.fileName, startedAt: segment.startedAt,
                                    endedAt: segment.endedAt, conversationID: conversation.id))
        save()
        refreshPendingCount()
    }

    /// Closes the open conversation if the silence gap has passed (or `force`).
    /// Returns true when a conversation was closed.
    @discardableResult
    func closeConversationIfIdle(force: Bool = false) -> Bool {
        guard let current = currentConversation else { return false }
        guard force || deps.now().timeIntervalSince(current.endedAt) >= deps.settings.conversationGap else { return false }
        currentConversation = nil
        if current.status == .pending, !hasPendingAudio(for: current.id) { current.status = .transcribed }
        save()
        return true
    }

    // MARK: Processing

    /// Live mode: process now. Battery saver or hot device: defer to a charging BG task.
    func processIfAllowed() async {
        let mayProcess = deps.settings.processingMode.mayProcess(isCharging: deps.conditions.isCharging,
                                                                 thermalIsSerious: deps.conditions.thermalIsSerious)
        guard mayProcess else {
            deps.background.scheduleProcessing()
            return
        }
        await processAll()
    }

    /// Transcribe queued audio, then label, summarize and index closed conversations.
    func processAll() async {
        guard !isProcessing else { return }
        isProcessing = true
        defer { isProcessing = false; refreshPendingCount() }
        do {
            try await transcribePending()
            try await finishClosedConversations()
        } catch is CancellationError {
            log.info("Processing cancelled (will resume next time)")
        } catch let error as OpenMicError {
            report(error)
        } catch {
            report(.transcriptionFailed(error.localizedDescription))
        }
    }

    private func transcribePending() async throws {
        let queue = try context.fetch(FetchDescriptor<PendingAudio>(sortBy: [SortDescriptor(\.startedAt)]))
        for item in queue {
            try Task.checkCancellation()
            let conversationID = item.conversationID
            guard let conversation = try context.fetch(
                FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == conversationID })).first
            else {
                deps.audioStore.delete(item.fileName)
                context.delete(item)
                continue
            }
            do {
                let lines = try await deps.transcriber.transcribe(fileURL: deps.audioStore.url(for: item.fileName))
                for line in lines {
                    let segment = TranscriptSegment(startedAt: item.startedAt.addingTimeInterval(line.start),
                                                    endedAt: item.startedAt.addingTimeInterval(line.end),
                                                    text: line.text)
                    segment.conversation = conversation
                    context.insert(segment)
                }
                context.delete(item)   // audio stays until diarization, then is deleted
                if conversation !== currentConversation, !hasPendingAudio(for: conversation.id, excluding: item.id) {
                    conversation.status = .transcribed
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                item.attempts += 1
                log.error("Transcription failed (attempt \(item.attempts)): \(error.localizedDescription)")
                if !processingRetry.shouldRetry(afterAttempt: item.attempts) {
                    context.delete(item)
                    conversation.status = .failed
                    report((error as? OpenMicError) ?? .transcriptionFailed(error.localizedDescription))
                }
                // Keep going with other clips; this one retries next pass.
            }
            save()
        }
    }

    private func finishClosedConversations() async throws {
        let transcribed = ConversationStatus.transcribed.rawValue
        let ready = try context.fetch(FetchDescriptor<Conversation>(predicate: #Predicate { $0.statusRaw == transcribed }))
        for conversation in ready where conversation !== currentConversation {
            try Task.checkCancellation()
            guard Chunker.wordCount(conversation.plainTranscript) >= Self.minimumWords else {
                deleteAudio(of: conversation)
                context.delete(conversation)
                save()
                continue
            }
            await labelSpeakers(in: conversation)
            if !deps.settings.keepAudio { deleteAudio(of: conversation) }
            await summarize(conversation)
            save()
        }
    }

    /// Re-run after the user renames speakers, so action items use real names.
    func resummarize(_ conversation: Conversation) async {
        await summarize(conversation)
        save()
    }

    private func summarize(_ conversation: Conversation) async {
        if deps.summarizer.isAvailable {
            do {
                let digest = try await deps.summarizer.digest(for: conversation.labeledTranscript)
                conversation.title = digest.title
                conversation.summary = digest.summary
                conversation.keyPoints = digest.keyPoints
                conversation.actionItems = digest.actionItems
                conversation.topics = digest.topics
            } catch {
                // Keep the transcript searchable even when summaries fail.
                report((error as? OpenMicError) ?? .intelligenceUnavailable(error.localizedDescription))
                applyFallbackTitle(to: conversation)
            }
        } else {
            applyFallbackTitle(to: conversation)
        }
        index(conversation)
        conversation.status = .summarized
    }

    private func applyFallbackTitle(to conversation: Conversation) {
        let words = conversation.plainTranscript.split(whereSeparator: \.isWhitespace).prefix(6)
        conversation.title = words.joined(separator: " ") + (words.count == 6 ? "…" : "")
    }

    // MARK: Speakers

    /// Runs on the whole conversation so "Speaker 2" means the same person throughout.
    /// Failure is non-fatal: the conversation keeps going without labels.
    private func labelSpeakers(in conversation: Conversation) async {
        do {
            let (samples, offsets) = try deps.audioStore.loadSamples(of: conversation.audioClips)
            guard !samples.isEmpty, samples.count < Self.maxDiarizationSamples else { return }
            let turns = try await deps.diarizer.diarize(samples: samples)
            guard !turns.isEmpty else { return }
            for segment in conversation.segments {
                guard let clip = conversation.audioClips.first(where: {
                    segment.startedAt >= $0.startedAt.addingTimeInterval(-0.5) && segment.startedAt <= $0.endedAt
                }), let offset = offsets[clip.fileName] else { continue }
                let start = offset + segment.startedAt.timeIntervalSince(clip.startedAt)
                let end = offset + segment.endedAt.timeIntervalSince(clip.startedAt)
                segment.speakerKey = SpeakerTurns.speaker(from: start, to: end, in: turns)
            }
        } catch {
            log.error("Diarization failed: \(error.localizedDescription)")
        }
    }

    // MARK: Index

    private func index(_ conversation: Conversation) {
        conversation.chunks.forEach { context.delete($0) }
        let chunks = Chunker.chunks(from: conversation.transcriptLines, speakerName: conversation.speakerName(for:))
        for chunk in chunks {
            guard let vector = deps.embedder.embed(chunk.text) else { continue }
            let memory = MemoryChunk(startedAt: chunk.start, text: chunk.text,
                                     embedding: vector, embeddingModel: deps.embedder.modelID)
            memory.conversation = conversation
            context.insert(memory)
        }
    }

    // MARK: Location

    private func tagLocation(of conversation: Conversation) {
        guard let location = deps.location, location.isEnabled else { return }
        Task {
            guard let fix = await location.fixForConversation() else { return }
            conversation.latitude = fix.latitude
            conversation.longitude = fix.longitude
            conversation.placeName = await location.placeName(for: fix)
            save()
        }
    }

    // MARK: Retention

    func purge(olderThanDays days: Int) {
        guard days > 0, let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: deps.now()) else { return }
        let old = (try? context.fetch(FetchDescriptor<Conversation>(predicate: #Predicate { $0.endedAt < cutoff }))) ?? []
        for conversation in old {
            if conversation === currentConversation { currentConversation = nil }
            deleteAudio(of: conversation)
            context.delete(conversation)   // per-object delete so cascade rules apply
        }
        save()
    }

    func deleteEverything() {
        currentConversation = nil
        for conversation in (try? context.fetch(FetchDescriptor<Conversation>())) ?? [] { context.delete(conversation) }
        for item in (try? context.fetch(FetchDescriptor<PendingAudio>())) ?? [] { context.delete(item) }
        save()
        deps.audioStore.deleteAll()
        refreshPendingCount()
    }

    // MARK: Helpers

    private func deleteAudio(of conversation: Conversation) {
        conversation.audioClips.forEach { deps.audioStore.delete($0.fileName) }
        conversation.audioClips = []
    }

    private func hasPendingAudio(for conversationID: UUID, excluding excluded: UUID? = nil) -> Bool {
        let items = (try? context.fetch(FetchDescriptor<PendingAudio>(
            predicate: #Predicate { $0.conversationID == conversationID }))) ?? []
        return items.contains { $0.id != excluded }
    }

    private func refreshPendingCount() {
        pendingCount = (try? context.fetchCount(FetchDescriptor<PendingAudio>())) ?? 0
    }

    private func save() {
        do {
            try context.save()
        } catch {
            log.fault("Save failed: \(error.localizedDescription)")
            report(.persistenceFailed(error.localizedDescription))
        }
    }

    private func report(_ error: OpenMicError) {
        log.error("\(error.errorDescription ?? "") \(error.debugDetail ?? "")")
        lastError = error
    }
}
