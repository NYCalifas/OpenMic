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
    /// The older-conversation meeting check is running (automatic or from Settings).
    var isCheckingMeetings = false
    private(set) var pendingCount = 0
    /// Conversations still to transcribe or summarize (not counting failed ones).
    private(set) var waitingConversations = 0
    /// Conversations whose audio couldn't be transcribed (Try Again).
    private(set) var failedCount = 0
    /// This run's order and progress ("Processing 2 of 4", Now / Next / Waiting · 4th).
    private(set) var queue = ProcessingQueue()
    private(set) var lastError: OpenMicError?

    // Today banner for summaries that are waiting (bug 2026-12-16, mockups A–D).
    /// Conversations saved without a summary that are summarized later.
    private(set) var summariesWaiting = 0
    /// The user's Summarize Now ended with some still waiting ("still has no summary").
    private(set) var summaryRetried = false
    /// How many the last run finished, for the "Summaries ready" note (0 = no note).
    private(set) var summariesJustFinished = 0
    /// The conversation a waiting-summaries run is on, and its step.
    private(set) var summaryRunProgress: SummaryRunProgress?
    /// Whether Today shows that run (the user asked, or the banner was already up; X hides it).
    private var summaryRunVisible = false
    private var isRetryingSummaries = false
    /// The user tapped Summarize Now while a background run was already going.
    private var userAskedDuringRun = false
    /// "Summarizing 1 of 2…" on Today.
    var summaryRun: SummaryRunProgress? { summaryRunVisible ? summaryRunProgress : nil }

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
        var reminders: RemindersSyncing?
        /// Spots meetings from the user's calendar (opt-in). Nil = off.
        var calendar: CalendarProviding? = nil
        /// The owner's enrolled voice, for labeling "Me" automatically. Nil = off.
        var voiceProfiles: VoiceProfileStoring? = nil
        /// "Minutes ready" notifications (Settings › Meeting Minutes). Nil = off.
        var minutes: MinutesNotifying? = nil
        /// Settings › Testing: "44 of 44 conversations have completed processing." Nil = off.
        var processingDone: ProcessingNotifying? = nil
        /// Transcript cleanup (Settings › Transcripts). Nil = off.
        var cleaner: TranscriptCleaning? = nil
        /// Hears typing and other noise so it isn't transcribed. Nil = off (text filter only).
        var speechCheck: SpeechPresenceChecking? = nil
        var now: @MainActor () -> Date = { .now }
    }

    /// Below this many words a "conversation" is noise ("ok", "thanks") and is dropped.
    static let minimumWords = 8
    /// ~1 h of 16 kHz audio ≈ 230 MB. Longer sessions use FluidAudio's streaming diarizer (Phase 2).
    /// Speaker labeling runs on windows this long, so memory stays about 40 MB.
    static let diarizationWindow: TimeInterval = 600
    /// With "Use voice to learn who's speaking" on (and Keep audio off), audio is held this
    /// long after a conversation ends so "This is me" / "Remember voice" can learn from it.
    static let voiceLearningHold: TimeInterval = 24 * 3600

    let context: ModelContext
    let deps: Dependencies
    private let processingRetry = RetryPolicy.processing
    private let log = Logger(subsystem: "app.openmic", category: "pipeline")
    private var currentConversation: Conversation?

    init(context: ModelContext, dependencies: Dependencies) {
        self.context = context
        self.deps = dependencies
        refreshPendingCount()
    }

    func dismissError() {
        if SummaryBanner.reason(for: lastError) != nil { summaryRetried = false }
        lastError = nil
    }

    /// Summarize Now / Try Again on the Today banner. Starts right away, skipping the pause after
    /// a timeout, and always shows progress, so the tap never looks like it did nothing.
    func summarizeWaitingNow() async {
        summariesJustFinished = 0
        summaryRunVisible = true
        guard !isRetryingSummaries else {               // already running: now it shows
            userAskedDuringRun = true
            return
        }
        ModelGate.shared.clearCoolDown()
        await retryWaitingSummaries(limit: 10, userRequested: true)
    }

    /// X on the banner while it summarizes: hide it, the work carries on.
    func hideSummaryRun() { summaryRunVisible = false }

    /// The "Summaries ready" note hid itself (or was closed).
    func clearSummariesDoneNote() { summariesJustFinished = 0 }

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

    /// A clip recorded on the Watch while the iPhone wasn't listening (backup mic). It can
    /// arrive long after it was recorded, so it joins the nearest unfinished conversation
    /// by time, or starts its own; it never reopens a summarized one. Returns false if the
    /// file couldn't be stored.
    @discardableResult
    func importWatchClip(_ clip: WatchClip, from file: URL) -> Bool {
        let destination = deps.audioStore.url(for: clip.fileName)
        do {
            if FileManager.default.fileExists(atPath: destination.path) { return true }   // already have it
            try FileManager.default.moveItem(at: file, to: destination)
        } catch {
            log.error("Watch clip not stored: \(error.localizedDescription)")
            return false
        }
        lastWatchClipArrival = deps.now()
        let gap = deps.settings.conversationGap
        let lower = clip.startedAt.addingTimeInterval(-gap), upper = clip.endedAt.addingTimeInterval(gap)
        let nearby = ((try? context.fetch(FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.endedAt >= lower && $0.startedAt <= upper }))) ?? []).live
        let candidates = nearby.map {
            LateClipPlacement.Candidate(id: $0.id, start: $0.startedAt, end: $0.endedAt, isOpen: $0.acceptsLateAudio)
        }
        let conversation: Conversation
        if let id = LateClipPlacement.pick(start: clip.startedAt, end: clip.endedAt, candidates: candidates, gap: gap),
           let match = nearby.first(where: { $0.id == id }) {
            conversation = match
        } else {
            conversation = Conversation(startedAt: clip.startedAt)
            conversation.endedAt = clip.endedAt
            context.insert(conversation)
        }
        conversation.startedAt = min(conversation.startedAt, clip.startedAt)
        conversation.endedAt = max(conversation.endedAt, clip.endedAt)
        conversation.status = .pending
        conversation.audioClips.append(AudioClipRef(fileName: clip.fileName, startedAt: clip.startedAt, endedAt: clip.endedAt))
        context.insert(PendingAudio(fileName: clip.fileName, startedAt: clip.startedAt,
                                    endedAt: clip.endedAt, conversationID: conversation.id))
        save()
        refreshPendingCount()
        return true
    }

    /// When the iPhone itself captured speech around [start, end] (Watch clips excluded).
    func iPhoneSpeech(from start: Date, to end: Date) -> [DateInterval] {
        let lower = start.addingTimeInterval(-3600), upper = end.addingTimeInterval(3600)
        let nearby = ((try? context.fetch(FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.endedAt >= lower && $0.startedAt <= upper }))) ?? []).live
        return nearby.flatMap(\.audioClips)
            .filter { !WatchClip.isWatchFile($0.fileName) && $0.endedAt >= start && $0.startedAt <= end }
            .map { DateInterval(start: $0.startedAt, end: max($0.endedAt, $0.startedAt)) }
    }

    /// While the Watch records, a clip arrives about once a minute: hold Watch
    /// conversations open until clips stop arriving, so they aren't summarized in pieces.
    static let watchArrivalWindow: TimeInterval = 90
    private var lastWatchClipArrival: Date?

    private func isWaitingForWatchAudio(_ conversation: Conversation) -> Bool {
        guard let lastWatchClipArrival,
              deps.now().timeIntervalSince(lastWatchClipArrival) < Self.watchArrivalWindow else { return false }
        return conversation.audioClips.contains { WatchClip.isWatchFile($0.fileName) }
    }

    /// Clips whose recording was cut off when iOS closed the app: the file is on disk
    /// but was never queued. Queue them so that speech isn't lost. Call at launch,
    /// before listening starts.
    ///
    /// Only files no conversation knows are opened, and off the main thread. Opening every
    /// saved clip on the main thread is why iOS closed build 202612171307 for taking over
    /// 10 s to launch in the background (0x8BADF00D).
    func recoverInterruptedClips() async {
        let store = deps.audioStore
        // Listed before anything is awaited, so a clip that starts recording meanwhile isn't in it.
        let onDisk = store.storedFileNames()
        guard !onDisk.isEmpty else { return }
        let known = claimedFileNames()
        let unclaimed = onDisk.filter { !known.contains($0) }
        guard !unclaimed.isEmpty else { return }
        let found = await Task.detached(priority: .userInitiated) { unclaimed.compactMap { store.clipInfo($0) } }.value
        // Checked again: a clip may have been queued while the files were read.
        let claimed = claimedFileNames()
        let orphans = found
            .filter { !claimed.contains($0.fileName) && $0.duration >= 1 }
            .sorted { $0.createdAt < $1.createdAt }
        guard !orphans.isEmpty else { return }
        // Anything open now started after launch (the user tapped Start during the wait). Recovered
        // clips are older: keep them out of it, so it isn't split and its end time doesn't move back.
        let live = currentConversation
        currentConversation = nil
        for clip in orphans {
            log.info("Recovered a clip cut off by app termination (\(Int(clip.duration)) s)")
            enqueue(CapturedSegment(fileName: clip.fileName, startedAt: clip.createdAt,
                                    endedAt: clip.createdAt.addingTimeInterval(clip.duration)))
        }
        closeConversationIfIdle(force: true)
        currentConversation = live
    }

    /// Audio files that are queued or already belong to a conversation.
    private func claimedFileNames() -> Set<String> {
        let pending = ((try? context.fetch(FetchDescriptor<PendingAudio>())) ?? []).map(\.fileName)
        let attached = ((try? context.fetch(FetchDescriptor<Conversation>())) ?? []).flatMap { $0.audioClips.map(\.fileName) }
        return Set(pending).union(attached)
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
    /// While charging, waiting Re-transcribes follow.
    func processAll() async {
        await processNewAudio()
        // Outside `isProcessing` (bug 2026-12-13): running the whole Re-transcribe queue inside it
        // held up new conversations until every waiting one was done.
        if deps.conditions.isCharging, !Task.isCancelled { await runRetranscribeQueue() }
        if !Task.isCancelled { await checkOlderMeetingsAutomatically() }
    }

    private func processNewAudio() async {
        guard !isProcessing else { return }
        isProcessing = true
        defer { isProcessing = false; refreshPendingCount() }
        defer { queue = ProcessingQueue() }
        removeNoiseLinesOnce()
        shareSplitAudioOnce()
        retimeWhisperConversationsOnce()
        do {
            if deps.conditions.isCharging { resetFailedClips(olderThan: 3600) }   // retry by themselves while charging
            try await processQueue()
            announce(queueNotice(paused: false))
            await retryWaitingSummaries()
        } catch is CancellationError {
            log.info("Processing cancelled (will resume next time)")
            announce(queueNotice(paused: true))
        } catch let error as OpenMicError {
            report(error)
            announce(queueNotice(paused: true))
        } catch {
            report(.transcriptionFailed(error.localizedDescription))
            announce(queueNotice(paused: true))
        }
    }

    // MARK: Processing-finished notification (Settings › Testing)

    /// Sends the notice if Settings › Testing allows it.
    func announce(_ notice: ProcessingNotice?) {
        guard let notice, let notifier = deps.processingDone,
              notice.shouldNotify(isOn: deps.settings.processingNotice, level: deps.settings.processingNoticeLevel)
        else { return }
        notifier.processingFinished(notice)
    }

    /// This run's counts. The conversation still being recorded isn't finished, so it isn't counted.
    private func queueNotice(paused: Bool) -> ProcessingNotice? {
        let ids = queue.order.filter { $0 != currentConversation?.id }
        guard !ids.isEmpty else { return nil }
        let finished = ids.filter { queue.finished.contains($0) }
        let failed = finished.filter { fetchConversation($0)?.status == .failed }.count
        return ProcessingNotice(job: .newConversations, total: ids.count, done: finished.count - failed,
                                failed: failed, paused: paused)
    }

    /// One conversation at a time, oldest first: transcribe all its clips, then (once it has
    /// closed) label speakers and summarize, before moving on. Conversations that arrive during
    /// the run join the end of the line.
    private func processQueue() async throws {
        queue = ProcessingQueue(items: workList())
        var rounds = 0
        while rounds < 3 {
            rounds += 1
            for id in queue.order where !queue.finished.contains(id) {
                try Task.checkCancellation()
                guard let conversation = fetchConversation(id) else { queue.finish(id); continue }
                queue.start(id, stage: .transcribing)
                try await transcribeClips(of: conversation)
                if conversation !== currentConversation, conversation.status == .transcribed,
                   !isWaitingForWatchAudio(conversation) {
                    queue.setStage(.summarizing)
                    try await finish(conversation)
                }
                queue.finish(id)
                refreshPendingCount()
            }
            let more = workList()
            guard !more.isEmpty, more.contains(where: { !queue.finished.contains($0.id) }) else { return }
            queue.append(more)
        }
    }

    /// Conversations with clips to transcribe or a transcript to summarize, oldest first.
    private func workList() -> [ProcessingQueue.Item] {
        let clips = ((try? context.fetch(FetchDescriptor<PendingAudio>())) ?? []).filter { $0.failedAt == nil }
        var ids = Set(clips.map(\.conversationID))
        releaseOrphanedPending(pendingClips: clips)
        let transcribed = ConversationStatus.transcribed.rawValue
        let ready = (try? context.fetch(FetchDescriptor<Conversation>(predicate: #Predicate { $0.statusRaw == transcribed }))) ?? []
        ids.formUnion(ready.filter { $0 !== currentConversation }.map(\.id))
        var items: [ProcessingQueue.Item] = []
        for id in ids {
            if let conversation = fetchConversation(id) {
                items.append(.init(id: id, startedAt: conversation.startedAt))
            } else {
                // Clips whose conversation is gone: clean up.
                for clip in clips where clip.conversationID == id {
                    deps.audioStore.delete(clip.fileName)
                    context.delete(clip)
                }
            }
        }
        return items
    }

    /// A conversation is closed in memory (`currentConversation`). If the app was quit
    /// before that happened, it kept "Waiting" (pending) forever with all its audio already
    /// transcribed, and nothing picked it up again (Harvey 2026-12-08: a 1 h meeting and
    /// several short ones stuck overnight). Any pending conversation that isn't the open
    /// one and has no audio left to transcribe moves on to labeling and summarizing.
    private func releaseOrphanedPending(pendingClips: [PendingAudio]) {
        let pending = ConversationStatus.pending.rawValue, recording = ConversationStatus.recording.rawValue
        let stuck = ((try? context.fetch(FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.statusRaw == pending || $0.statusRaw == recording }))) ?? []).live
        let waitingFor = Set(pendingClips.map(\.conversationID))
        var changed = false
        for conversation in stuck where conversation !== currentConversation && !waitingFor.contains(conversation.id) {
            // Failed clips that weren't retried yet keep it out of the summary for now.
            let id = conversation.id
            let failed = (try? context.fetchCount(FetchDescriptor<PendingAudio>(
                predicate: #Predicate { $0.conversationID == id }))) ?? 0
            if failed > 0 {
                conversation.status = .failed
            } else {
                conversation.status = .transcribed
            }
            changed = true
            log.info("Released a conversation left waiting after the app closed")
        }
        if changed { save() }
    }

    private func fetchConversation(_ id: UUID) -> Conversation? {
        try? context.fetch(FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == id })).first
    }

    /// Names and words likely in this conversation: corrections first, then People and attendees.
    private func recognitionHints(for conversation: Conversation) -> [String] {
        var seen = Set<String>()
        return (deps.settings.personalVocabulary.terms + deps.settings.peopleNames + conversation.calendarAttendees)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    private func transcribeClips(of conversation: Conversation) async throws {
        let conversationID = conversation.id
        let clips = try context.fetch(FetchDescriptor<PendingAudio>(
            predicate: #Predicate { $0.conversationID == conversationID }, sortBy: [SortDescriptor(\.startedAt)]))
        let hints = recognitionHints(for: conversation)
        // Saving after every clip made every list on screen reload hundreds of times
        // for a long conversation. Save at most every 15 s, and at the end.
        var lastSave = deps.now()
        defer { save() }

        // One continuous pass per ≤10-minute window: sentences that cross a clip edge stay
        // whole and the recognizer keeps earlier context. If that fails, go clip by clip.
        var pending = clips.filter { $0.failedAt == nil }
        // Keyboard typing with no speech: skip the clip and delete its audio. Other clips the
        // classifier isn't sure about (quiet or distant talk) are kept.
        var presence: [String: SpeechPresence] = [:]
        if let check = deps.speechCheck {
            for item in pending {
                try Task.checkCancellation()
                guard let heard = try? await check.check(fileURL: deps.audioStore.url(for: item.fileName)) else { continue }
                presence[item.fileName] = heard
            }
            let noise = pending.filter { presence[$0.fileName]?.isTypingNoise == true }
            if !noise.isEmpty {
                log.info("Skipped \(noise.count) clip(s) of typing with no speech")
                for item in noise {
                    deps.audioStore.delete(item.fileName)
                    context.delete(item)
                }
                pending.removeAll { item in noise.contains { $0 === item } }
                if pending.isEmpty, conversation !== currentConversation,
                   !hasPendingAudio(for: conversation.id, excluding: noise.map(\.id)) {
                    conversation.status = .transcribed
                }
            }
        }
        let byName = Dictionary(pending.map { ($0.fileName, $0) }, uniquingKeysWith: { first, _ in first })
        let refs = pending.map { AudioClipRef(fileName: $0.fileName, startedAt: $0.startedAt, endedAt: $0.endedAt) }
        let windows = SpeakerWindows.plan(refs.map { (id: $0, duration: $0.endedAt.timeIntervalSince($0.startedAt)) },
                                          maxDuration: Self.diarizationWindow)
        for window in windows {
            try Task.checkCancellation()
            let items = window.compactMap { byName[$0.fileName] }
            if window.count > 1, await transcribeAsOneStream(window, items: items, into: conversation, hints: hints,
                                                             presence: presence) {
                // done
            } else {
                for item in items {
                    try Task.checkCancellation()
                    try await transcribeClip(item, into: conversation, hints: hints, presence: presence[item.fileName])
                }
            }
            if deps.now().timeIntervalSince(lastSave) >= 15 {
                save()
                lastSave = deps.now()
            }
        }
    }

    /// Returns false when continuous transcription isn't possible (then each clip is done alone).
    private func transcribeAsOneStream(_ window: [AudioClipRef], items: [PendingAudio], into conversation: Conversation,
                                       hints: [String], presence: [String: SpeechPresence]) async -> Bool {
        do {
            let store = deps.audioStore
            let (samples, offsets) = try await Task.detached(priority: .utility) {
                try store.loadSamples(of: window)
            }.value
            guard !samples.isEmpty else { return false }
            // Cut off: throws, so the clips are kept for next time.
            let speech = Self.joined(presence, offsets: offsets, clips: window)
            let heard = try await hear(samples, hints: hints, presence: speech)
            if let engine = heard.mainEngine { conversation.transcriptionEngineRaw = engine.rawValue }
            let lines = Self.withoutNoise(heard, presence: speech)
            let timeline = ClipTimeline(window.compactMap { clip in
                offsets[clip.fileName].map { ClipTimeline.Clip(id: clip.fileName, offset: $0, startedAt: clip.startedAt) }
            })
            for line in lines.flatMap({ $0.sentences() }) {
                guard let placed = timeline.place(line) else { continue }
                let segment = TranscriptSegment(startedAt: placed.start, endedAt: placed.end, text: line.text)
                segment.wordTimes = placed.words
                segment.recordedOnWatch = WatchClip.isWatchFile(placed.clipID)
                segment.conversation = conversation
                context.insert(segment)
            }
            for item in items { context.delete(item) }   // audio stays until diarization, then is deleted
            if conversation !== currentConversation, !hasPendingAudio(for: conversation.id, excluding: items.map(\.id)) {
                conversation.status = .transcribed
            }
            return true
        } catch is CancellationError {
            return false
        } catch {
            log.info("Continuous transcription unavailable, going clip by clip: \(error.localizedDescription)")
            return false
        }
    }

    /// One pass over joined audio, then a second listen to talk that got no text. Throws when cut
    /// off, because the result may then be empty or partial.
    private func hear(_ samples: [Float], hints: [String], presence: SpeechPresence?) async throws -> [TranscribedLine] {
        let heard = try await deps.transcriber.transcribe(samples: samples, vocabulary: hints)
        try Task.checkCancellation()
        return try await deps.transcriber.recoveringMissedSpeech(
            heard, hints: hints, presence: presence, duration: Double(samples.count) / AudioFormat.sampleRate) { samples }
    }

    private func transcribeClip(_ item: PendingAudio, into conversation: Conversation, hints: [String],
                                presence: SpeechPresence?) async throws {
        do {
            let store = deps.audioStore
            let clip = AudioClipRef(fileName: item.fileName, startedAt: item.startedAt, endedAt: item.endedAt)
            let first = try await deps.transcriber.transcribe(fileURL: store.url(for: item.fileName), vocabulary: hints)
            try Task.checkCancellation()        // cut off: keep the clip for next time
            let heard = try await deps.transcriber.recoveringMissedSpeech(
                first, hints: hints, presence: presence, duration: presence?.windows.map(\.end).max() ?? 0) {
                    try await Task.detached(priority: .utility) { try store.loadSamples(of: [clip]).samples }.value
                }
            if let engine = heard.mainEngine { conversation.transcriptionEngineRaw = engine.rawValue }
            let lines = Self.withoutNoise(heard, presence: presence)
            for line in lines.flatMap({ $0.sentences() }) {
                let segment = TranscriptSegment(startedAt: item.startedAt.addingTimeInterval(line.start),
                                                endedAt: item.startedAt.addingTimeInterval(line.end),
                                                text: line.text)
                segment.wordTimes = line.words
                segment.recordedOnWatch = WatchClip.isWatchFile(item.fileName)
                segment.conversation = conversation
                context.insert(segment)
            }
            context.delete(item)   // audio stays until diarization, then is deleted
            if conversation !== currentConversation, !hasPendingAudio(for: conversation.id, excluding: [item.id]) {
                conversation.status = .transcribed
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            item.attempts += 1
            log.error("Transcription failed (attempt \(item.attempts)): \(error.localizedDescription)")
            if !processingRetry.shouldRetry(afterAttempt: item.attempts) {
                // Keep the clip so Try Again (or the next charge) can retry it.
                item.failedAt = deps.now()
                conversation.status = .failed
                report((error as? OpenMicError) ?? .transcriptionFailed(error.localizedDescription))
            }
            // Keep going with other clips; this one retries next pass.
        }
    }

    // MARK: Typing and other noise

    /// Drops lines a recognizer made up from noise ("Thank you. Thank you.", "Thanks for
    /// watching"). See `NonSpeechFilter`.
    static func withoutNoise(_ lines: [TranscribedLine], presence: SpeechPresence?) -> [TranscribedLine] {
        let keep = NonSpeechFilter.keep(lines.map { .init(start: $0.start, end: $0.end, text: $0.text) }, speech: presence)
        return keep.map { lines[$0] }
    }

    /// Each clip's speech times placed at its offset in the joined samples. Nil when any
    /// clip has no result (then only certain hallucinations are dropped).
    static func joined(_ presence: [String: SpeechPresence], offsets: [String: TimeInterval],
                       clips: [AudioClipRef]) -> SpeechPresence? {
        var parts: [SpeechPresence] = []
        for clip in clips {
            guard let offset = offsets[clip.fileName] else { continue }   // missing file: not in the samples
            guard let heard = presence[clip.fileName] else { return nil }
            parts.append(heard.shifted(by: offset))
        }
        return parts.isEmpty ? nil : .merged(parts)
    }

    static let splitAudioRepairKey = "splitAudioRepair.v1"

    /// One time, for meetings split before 2026-12-15: a clip that straddled the cut went to
    /// only one side, so lines on the other side had no audio (a tap opened the menu instead
    /// of playing). Gives each conversation the clips of its neighbors that overlap its lines.
    func shareSplitAudioOnce() {
        let defaults = deps.settings.defaults
        guard !defaults.bool(forKey: Self.splitAudioRepairKey) else { return }
        defaults.set(true, forKey: Self.splitAudioRepairKey)
        let conversations = ((try? context.fetch(FetchDescriptor<Conversation>(sortBy: [SortDescriptor(\.startedAt)])))
                             ?? []).live.filter { !$0.audioClips.isEmpty }
        var shared = 0
        for (index, conversation) in conversations.enumerated() {
            let neighbors = [index - 1, index + 1].filter(conversations.indices.contains).map { conversations[$0] }
            let have = Set(conversation.audioClips.map(\.fileName))
            let lines = conversation.segments
            for clip in neighbors.flatMap(\.audioClips) where !have.contains(clip.fileName) {
                let uncovered = lines.contains { line in
                    line.startedAt < clip.endedAt && line.endedAt > clip.startedAt
                        && !conversation.audioClips.contains { $0.startedAt < line.endedAt && $0.endedAt > line.startedAt }
                }
                guard uncovered else { continue }
                conversation.audioClips.append(clip)
                shared += 1
            }
        }
        if shared > 0 {
            save()
            log.info("Shared \(shared) audio clip(s) across meeting splits")
        }
    }

    static let whisperRetimeKey = "whisperRetime.v1"
    /// Conversations queued by `retimeWhisperConversationsOnce` that haven't been redone yet.
    static let whisperRetimeIDsKey = "whisperRetime.ids"
    /// Those of them that couldn't be queued yet.
    static let whisperRetimeWaitingKey = "whisperRetime.waiting"

    /// One time, for Whisper transcripts made before the word-time fix (2026-12-16): their line
    /// times are wrong (name hints shifted every word), so a tap played other words. Javier chose
    /// to re-transcribe them automatically: each one with audio still kept is queued for
    /// Re-transcribe, which runs while charging. Their speakers and edits carry over by words,
    /// not by the wrong times (`Retranscription.mergeByWords`).
    /// One that can't run yet (still waiting for its summary, or archived) is queued once it can.
    func retimeWhisperConversationsOnce() {
        let defaults = deps.settings.defaults
        if !defaults.bool(forKey: Self.whisperRetimeKey) {
            let ids = ((try? context.fetch(FetchDescriptor<Conversation>())) ?? []).live
                .filter { $0.transcriptionEngine == .whisper && !$0.audioClips.isEmpty && !$0.segments.isEmpty }
                .map(\.id.uuidString)
            defaults.set(ids, forKey: Self.whisperRetimeIDsKey)
            defaults.set(ids, forKey: Self.whisperRetimeWaitingKey)
            defaults.set(true, forKey: Self.whisperRetimeKey)
        }
        let waiting = defaults.stringArray(forKey: Self.whisperRetimeWaitingKey) ?? []
        guard !waiting.isEmpty else { return }
        var later: [String] = [], queued = 0
        for id in waiting {
            guard let conversation = UUID(uuidString: id).flatMap(fetchConversation), !conversation.isGone,
                  !conversation.audioClips.isEmpty else { continue }
            guard conversation.canRetranscribe else { later.append(id); continue }
            // Halfway through an older Re-transcribe: its new lines have wrong times too, so start over.
            conversation.retranscribeFinishPending = false
            if conversation.retranscribeRequestedAt == nil { conversation.retranscribeRequestedAt = deps.now() }
            queued += 1
        }
        save()
        defaults.set(later, forKey: Self.whisperRetimeWaitingKey)
        if queued > 0 { log.info("Queued \(queued) Whisper conversation(s) to fix line times") }
    }

    /// App open: queues them even on battery, so the conversation shows "Waiting in line", and asks
    /// iOS for time on the charger, since plugging in with the app closed doesn't reach the app.
    func queueRetimesForCharging() {
        retimeWhisperConversationsOnce()
        if retranscribeQueueCount() > 0 { deps.background.scheduleProcessing() }
    }

    /// A meeting split moves lines with wrong times into a new conversation: fix that one too.
    func shareRetime(from source: Conversation, to pieces: [Conversation]) {
        guard needsRetime(source) else { return }
        let defaults = deps.settings.defaults
        let new = pieces.filter { $0 !== source }.map(\.id.uuidString)
        for key in [Self.whisperRetimeIDsKey, Self.whisperRetimeWaitingKey] {
            defaults.set((defaults.stringArray(forKey: key) ?? []) + new, forKey: key)
        }
    }

    private func needsRetime(_ conversation: Conversation) -> Bool {
        (deps.settings.defaults.stringArray(forKey: Self.whisperRetimeIDsKey) ?? []).contains(conversation.id.uuidString)
    }

    private func retimed(_ conversation: Conversation) {
        let defaults = deps.settings.defaults
        let left = (defaults.stringArray(forKey: Self.whisperRetimeIDsKey) ?? []).filter { $0 != conversation.id.uuidString }
        defaults.set(left, forKey: Self.whisperRetimeIDsKey)
    }

    /// v2 (2026-12-15) runs again for the foreign-language caption lines added to
    /// `NonSpeechFilter.outroFragments` ("Продолжение следует...").
    static let noiseCleanupKey = "noiseCleanup.v2"

    /// One time, for transcripts made before the typing filter: removes loops of stock
    /// phrases ("Thank you. Thank you. Thank you.") and caption outros in any language.
    /// The audio may be gone, so lone "Thank you" lines stay. Lines the user edited are
    /// never touched.
    func removeNoiseLinesOnce() {
        let defaults = deps.settings.defaults
        guard !defaults.bool(forKey: Self.noiseCleanupKey) else { return }
        defaults.set(true, forKey: Self.noiseCleanupKey)
        let conversations = ((try? context.fetch(FetchDescriptor<Conversation>())) ?? []).live
        var removed = 0
        for conversation in conversations {
            let segments = conversation.orderedSegments.filter { !$0.isUserEdited }
            let lines = segments.map { NonSpeechFilter.Line(start: $0.startedAt.timeIntervalSinceReferenceDate,
                                                             end: $0.endedAt.timeIntervalSinceReferenceDate,
                                                             text: $0.originalText ?? $0.text) }
            let keep = Set(NonSpeechFilter.keep(lines, speech: nil))
            for (index, segment) in segments.enumerated() where !keep.contains(index) {
                context.delete(segment)
                removed += 1
            }
        }
        if removed > 0 {
            save()
            log.info("Removed \(removed) made-up lines from typing or noise in older transcripts")
        }
    }

    private func finish(_ conversation: Conversation) async throws {
        try Task.checkCancellation()
        guard Chunker.wordCount(conversation.plainTranscript) >= Self.minimumWords else {
            deleteAudio(of: conversation)
            context.delete(conversation)
            save()
            return
        }
        await labelSpeakers(in: conversation)
        // Audio is kept 24 h after a failed split so "Find Speakers Again" can work.
        let holdForRetry = conversation.speakerIssue?.holdsAudio == true
        if !deps.settings.keepsAudio, !deps.settings.voiceLearning, !holdForRetry { deleteAudio(of: conversation) }
        await cleanTranscript(of: conversation)      // speakers first, so cleanup sees who said what
        // Unscheduled meetings: may join this to a meeting cut by a pause, or split out the chat before and after.
        let pieces = await findMeetings(in: conversation)
        for piece in pieces {
            await summarize(piece)
            promptMinutesIfNeeded(for: piece)
        }
        recordTalkTime(of: pieces)
        save()
    }

    /// Ask mode: "Minutes ready" once per meeting, only after a work email is set.
    func promptMinutesIfNeeded(for conversation: Conversation) {
        let defaults = deps.settings.defaults
        let email = defaults.string(forKey: SettingsKey.minutesEmail)?.trimmingCharacters(in: .whitespaces) ?? ""
        let mode = MinutesSendMode(rawValue: defaults.string(forKey: SettingsKey.minutesSendMode) ?? "") ?? .ask
        let onlyCalendar = defaults.object(forKey: SettingsKey.minutesOnlyCalendar) as? Bool ?? true
        guard let notifier = deps.minutes, !email.isEmpty, !conversation.summary.isEmpty,
              MinutesEmail.shouldPrompt(mode: mode, isMeeting: conversation.kind == .meeting,
                                        hasCalendarEvent: conversation.calendarTitle != nil,
                                        onlyCalendarMeetings: onlyCalendar,
                                        alreadyPrompted: conversation.minutesPromptedAt != nil) else { return }
        conversation.minutesPromptedAt = deps.now()
        notifier.minutesReady(conversationID: conversation.id, title: conversation.title)
    }

    // MARK: Try Again

    /// Try Again on a failed conversation. Returns false when there is nothing left to retry
    /// (its audio is already deleted and nothing was transcribed).
    @discardableResult
    func retry(_ conversation: Conversation) -> Bool {
        let conversationID = conversation.id
        let failed = (try? context.fetch(FetchDescriptor<PendingAudio>(
            predicate: #Predicate { $0.conversationID == conversationID }))) ?? []
        if !failed.isEmpty {
            for clip in failed { clip.failedAt = nil; clip.attempts = 0 }
            conversation.status = .pending
        } else if !conversation.orderedSegments.isEmpty {
            conversation.status = .transcribed      // transcript exists: just summarize again
        } else {
            // Failed before this version (clip records were dropped): re-queue audio still on disk.
            let onDisk = conversation.audioClips.filter { FileManager.default.fileExists(atPath: deps.audioStore.url(for: $0.fileName).path) }
            guard !onDisk.isEmpty else { return false }
            for clip in onDisk {
                context.insert(PendingAudio(fileName: clip.fileName, startedAt: clip.startedAt,
                                            endedAt: clip.endedAt, conversationID: conversationID))
            }
            conversation.status = .pending
        }
        save()
        refreshPendingCount()
        return true
    }

    /// Failed clips get another go while charging, at most once an hour.
    private func resetFailedClips(olderThan age: TimeInterval) {
        let clips = (try? context.fetch(FetchDescriptor<PendingAudio>())) ?? []
        let cutoff = deps.now().addingTimeInterval(-age)
        for clip in clips {
            guard let failedAt = clip.failedAt, failedAt < cutoff else { continue }
            clip.failedAt = nil
            clip.attempts = 0
            if let conversation = fetchConversation(clip.conversationID), conversation.status == .failed {
                conversation.status = .pending
            }
        }
        save()
    }

    /// Problems that go away by themselves or once the user changes a setting.
    static func isSummaryAvailabilityError(_ error: OpenMicError) -> Bool {
        switch error {
        case .appleIntelligenceOff, .appleIntelligenceDownloading, .summaryLanguageUnsupported, .intelligenceUnavailable,
             .summaryTimedOut, .summaryBusy: true
        default: false
        }
    }

    /// Summarizes conversations that were saved without a summary because Apple
    /// Intelligence was off, downloading or busy. A few per pass to spare the battery.
    func retryWaitingSummaries(limit: Int = 5, userRequested: Bool = false) async {
        guard !isRetryingSummaries else { return }
        guard deps.summarizer.isAvailable else {
            if userRequested {          // say why instead of doing nothing
                if let reason = deps.summarizer.unavailableError { report(reason) }
                summaryRetried = true
                summaryRunVisible = false
            }
            return
        }
        let summarized = ConversationStatus.summarized.rawValue
        var descriptor = FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.statusRaw == summarized && $0.needsSummaryUpdate && !$0.isArchived && $0.summary == "" },
            sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
        descriptor.fetchLimit = limit
        let waiting = (try? context.fetch(descriptor)) ?? []
        guard !waiting.isEmpty else { refreshSummariesWaiting(); return }
        // Show the run when the user asked, or when the banner already told them about these.
        if userRequested || SummaryBanner.reason(for: lastError) != nil { summaryRunVisible = true }
        isRetryingSummaries = true
        defer {
            isRetryingSummaries = false
            summaryRunProgress = nil
            summaryRunVisible = false
            userAskedDuringRun = false
        }
        var finished = 0
        for (offset, conversation) in waiting.enumerated() {
            guard !Task.isCancelled else { break }
            summaryRunProgress = SummaryRunProgress(id: conversation.id, number: offset + 1, total: waiting.count,
                                                    title: conversation.title)
            conversation.needsSummaryUpdate = false
            await summarizeShowingSteps(conversation)
            save()
            if !conversation.summary.isEmpty || !conversation.summaryItems.isEmpty { finished += 1 }
        }
        refreshSummariesWaiting()
        if summariesWaiting == 0 {
            if finished > 0, summaryRunVisible { summariesJustFinished = finished }
            summaryRetried = false
        } else if userRequested || userAskedDuringRun {
            summaryRetried = true
        }
    }

    /// Summarizes one conversation and passes its steps ("part 3 of 9") to the Today banner.
    private func summarizeShowingSteps(_ conversation: Conversation) async {
        let id = conversation.id
        let reporter: @Sendable (SummaryRunProgress.Step) -> Void = { [weak self] step in
            Task { @MainActor in
                guard let self, self.summaryRunProgress?.id == id else { return }
                self.summaryRunProgress?.step = step
            }
        }
        await SummaryPassReporter.$current.withValue(reporter) {
            await summarize(conversation)
        }
    }

    private func refreshSummariesWaiting() {
        let summarized = ConversationStatus.summarized.rawValue
        summariesWaiting = (try? context.fetchCount(FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.statusRaw == summarized && $0.needsSummaryUpdate && !$0.isArchived && $0.summary == "" }))) ?? 0
        if summariesWaiting == 0, SummaryBanner.reason(for: lastError) != nil {
            lastError = nil          // nothing left waiting: the reason no longer applies
        }
    }

    /// With nothing new to process: summaries still waiting, then the older-conversation meeting
    /// check. Follows Settings › Processing (Battery saver waits for the charger).
    func catchUpOlderConversations() async {
        guard deps.settings.processingMode.mayProcess(isCharging: deps.conditions.isCharging,
                                                      thermalIsSerious: deps.conditions.thermalIsSerious) else { return }
        await retryWaitingSummaries()
        await checkOlderMeetingsAutomatically()
    }

    /// Re-run after the user renames speakers or corrects the transcript.
    /// Pinned or edited sentences and the user's to-do state are kept (SummaryMerge).
    func resummarize(_ conversation: Conversation) async {
        await summarize(conversation)
        save()
    }

    // MARK: Re-transcribe

    /// The conversation being re-transcribed now, which step it's on and how far along.
    private(set) var retranscribing: ReprocessProgress?
    private var isRetranscribing = false
    /// The conversation "Redo older conversations" is working on, so Re-transcribe doesn't
    /// replace its lines at the same time.
    private var redoingID: UUID?

    /// Conversations that still have their audio, so they can be re-transcribed.
    func retranscribeCandidates() -> [Conversation] {
        let summarized = ConversationStatus.summarized.rawValue
        let done = (try? context.fetch(FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.statusRaw == summarized && !$0.isArchived },
            sortBy: [SortDescriptor(\.startedAt, order: .reverse)]))) ?? []
        return done.filter(\.canRetranscribe)
    }

    /// Conversations waiting for the charger to be re-transcribed.
    func retranscribeQueueCount() -> Int {
        (try? context.fetchCount(retranscribeQueueDescriptor())) ?? 0
    }

    /// Queues one conversation. It runs now if the iPhone is charging, otherwise on the next charge.
    func requestRetranscribe(_ conversation: Conversation) {
        guard conversation.canRetranscribe else { return }
        retimeWhisperConversationsOnce()      // first: an old transcript must carry over by words, not times
        conversation.retranscribeRequestedAt = deps.now()
        save()
        startRetranscribingIfCharging()
    }

    /// Settings › Transcripts › Re-transcribe kept audio. Returns how many were queued.
    @discardableResult
    func requestRetranscribeAll() -> Int {
        retimeWhisperConversationsOnce()
        let candidates = retranscribeCandidates()
        for conversation in candidates where conversation.retranscribeRequestedAt == nil {
            conversation.retranscribeRequestedAt = deps.now()
        }
        save()
        startRetranscribingIfCharging()
        return candidates.count
    }

    func cancelRetranscribe(_ conversation: Conversation) {
        guard conversation.id != retranscribing?.id else { return }    // it's nearly done; let it finish
        dropFromRetranscribeQueue(conversation)
        save()
    }

    func cancelAllRetranscribes() {
        for conversation in (try? context.fetch(retranscribeQueueDescriptor())) ?? [] where conversation.id != retranscribing?.id {
            dropFromRetranscribeQueue(conversation)
        }
        save()
    }

    /// A conversation whose new transcript is already in but whose summary isn't redone goes to
    /// "Redo older conversations" (Settings › Transcripts), so it isn't left half-finished.
    private func dropFromRetranscribeQueue(_ conversation: Conversation) {
        if conversation.retranscribeFinishPending {
            conversation.retranscribeFinishPending = false
            conversation.summaryCheckedAt = nil
        }
        conversation.retranscribeRequestedAt = nil
    }

    private func startRetranscribingIfCharging() {
        guard deps.conditions.isCharging, !deps.conditions.thermalIsSerious else {
            deps.background.scheduleProcessing()
            return
        }
        Task { await runRetranscribeQueue() }
    }

    /// Works through the queue, newest first, while the iPhone stays on the charger.
    /// New audio goes first: between conversations it waits while new conversations are processed.
    func runRetranscribeQueue() async {
        guard !isRetranscribing else { return }
        isRetranscribing = true
        defer { isRetranscribing = false }
        var done = 0, failed = 0
        while !Task.isCancelled, deps.conditions.isCharging, !deps.conditions.thermalIsSerious {
            while isProcessing, !Task.isCancelled { try? await Task.sleep(for: .seconds(5)) }
            let queue = (try? context.fetch(retranscribeQueueDescriptor())) ?? []
            guard !queue.isEmpty else { break }
            guard let next = queue.first(where: { $0.id != redoingID }) else {
                try? await Task.sleep(for: .seconds(5))      // Redo is on the only one left
                continue
            }
            let number = done + failed + 1
            if await retranscribe(next, number: number, total: done + failed + queue.count) {
                done += 1
            } else if Task.isCancelled {
                break       // the background time ran out: it stays queued for the next charge
            } else {
                failed += 1
                dropFromRetranscribeQueue(next)
                save()
            }
        }
        let left = retranscribeQueueCount()
        if left > 0 { deps.background.scheduleProcessing() }
        if done + failed > 0 {
            announce(ProcessingNotice(job: .retranscribe, total: done + failed + left, done: done,
                                      failed: failed, paused: left > 0))
        }
    }

    /// For the background task: a run started while the app was open stops when iOS suspends the app.
    /// It carries on during the task's time, so the task must not end before it does.
    func waitForRetranscribes() async {
        while isRetranscribing, !Task.isCancelled { try? await Task.sleep(for: .seconds(1)) }
        if retranscribeQueueCount() > 0 { deps.background.scheduleProcessing() }
    }

    private func retranscribeQueueDescriptor() -> FetchDescriptor<Conversation> {
        FetchDescriptor<Conversation>(predicate: #Predicate { $0.retranscribeRequestedAt != nil },
                                      sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
    }

    /// Transcribes the kept audio again with the engine in Settings, then redoes cleanup,
    /// summary, to-dos and search. Edited lines, speaker names and pins are kept, and the
    /// old transcript is saved for Undo. Returns false if it couldn't run.
    ///
    /// The steps are shown as they happen (bug 2026-12-13: the bar used to say 100% after the
    /// listening pass while cleanup and the summary still had many minutes to go).
    @discardableResult
    func retranscribe(_ conversation: Conversation, number: Int = 1, total: Int = 1) async -> Bool {
        guard !conversation.isGone, conversation.retranscribeFinishPending || conversation.canRetranscribe else { return false }
        retranscribing = ReprocessProgress(id: conversation.id, number: number, total: total)
        defer { retranscribing = nil }
        if !conversation.retranscribeFinishPending {
            guard await replaceTranscript(of: conversation) else { return false }
        }
        guard !conversation.isGone else { return false }

        // Speakers carry over by time; a conversation that never had them gets a first try.
        if !conversation.segments.contains(where: { $0.speakerKey != nil }) {
            retranscribing?.step = .speakers
            await labelSpeakers(in: conversation)
        }
        retranscribing?.step = .cleanup
        await cleanTranscript(of: conversation) { part, parts in
            self.retranscribing?.part = part
            self.retranscribing?.parts = parts
        }
        retranscribing?.step = .summary
        retranscribing?.part = 0
        retranscribing?.parts = 0
        await summarize(conversation)        // keeps pins and to-dos; re-indexes Ask
        // Cut off (the background time ran out): it stays queued and finishes next time.
        guard !Task.isCancelled else { save(); return true }
        conversation.retranscribeFinishPending = false
        conversation.retranscribeRequestedAt = nil
        retimed(conversation)
        save()
        return true
    }

    /// Listens to the kept audio again and swaps in the new lines. The old transcript is kept for Undo.
    /// Leaves the conversation marked `retranscribeFinishPending` for the remaining steps.
    private func replaceTranscript(of conversation: Conversation) async -> Bool {
        let clips = conversation.audioClips.sorted { $0.startedAt < $1.startedAt }
        let windows = SpeakerWindows.plan(clips.map { (id: $0, duration: $0.endedAt.timeIntervalSince($0.startedAt)) },
                                          maxDuration: Self.diarizationWindow)
        let hints = recognitionHints(for: conversation)
        var heard: [Retranscription.NewLine] = []
        var usedWhisper = false
        retranscribing?.parts = windows.count
        do {
            for (number, window) in windows.enumerated() {
                try Task.checkCancellation()
                let store = deps.audioStore
                let (samples, offsets) = try await Task.detached(priority: .utility) {
                    try store.loadSamples(of: window)
                }.value
                guard !samples.isEmpty else { continue }
                var presence: [String: SpeechPresence] = [:]
                if let check = deps.speechCheck {
                    for clip in window {
                        presence[clip.fileName] = try? await check.check(fileURL: store.url(for: clip.fileName))
                    }
                }
                let speech = Self.joined(presence, offsets: offsets, clips: window)
                let raw = try await hear(samples, hints: hints, presence: speech)   // cut off: throws, old transcript stays
                let lines = Self.withoutNoise(raw, presence: speech)
                let timeline = ClipTimeline(window.compactMap { clip in
                    offsets[clip.fileName].map { ClipTimeline.Clip(id: clip.fileName, offset: $0, startedAt: clip.startedAt) }
                })
                for line in lines.flatMap({ $0.sentences() }) {
                    guard let placed = timeline.place(line) else { continue }
                    heard.append(.init(start: placed.start, end: placed.end, text: line.text, words: placed.words))
                    usedWhisper = usedWhisper || line.engine == .whisper
                }
                retranscribing?.part = number + 1
                retranscribing?.parts = windows.count
            }
        } catch {
            log.error("Re-transcribe failed: \(error.localizedDescription)")
            return false
        }
        // A clip shared with the next or previous conversation (meeting split) also holds
        // that conversation's speech: keep only lines inside this one.
        let lower = conversation.startedAt.addingTimeInterval(-1), upper = conversation.endedAt.addingTimeInterval(1)
        if clips.contains(where: { $0.startedAt < lower || $0.endedAt > upper }) {
            heard.removeAll { $0.start < lower || $0.start > upper }
        }
        guard !conversation.isGone,
              Chunker.wordCount(heard.map(\.text).joined(separator: " ")) >= Self.minimumWords else { return false }

        let old = conversation.orderedSegments
        let snapshot = RetranscribeUndo(engine: conversation.transcriptionEngine, lines: old.map {
            .init(start: $0.startedAt, end: $0.endedAt, text: $0.text, speakerKey: $0.speakerKey,
                  originalText: $0.originalText, cleanedByOpenMic: $0.cleanedByOpenMic,
                  keepAsHeard: $0.keepAsHeard, recordedOnWatch: $0.recordedOnWatch)
        })
        let oldLines: [Retranscription.OldLine] = old.map {
            .init(start: $0.startedAt, end: $0.endedAt, text: $0.text, speakerKey: $0.speakerKey,
                  isUserEdited: $0.isUserEdited, heard: $0.originalText)
        }
        // Old Whisper times can be seconds off: carry speakers and edits over by words instead.
        let merged = needsRetime(conversation) ? Retranscription.mergeByWords(old: oldLines, new: heard)
                                               : Retranscription.merge(old: oldLines, new: heard)
        old.forEach { context.delete($0) }
        save()
        for line in merged {
            let segment = TranscriptSegment(startedAt: line.start, endedAt: line.end, text: line.text,
                                            speakerKey: line.speakerKey)
            segment.wordTimes = line.words
            if let index = line.keptOldIndex {
                let kept = snapshot.lines[index]
                segment.originalText = kept.originalText
                segment.keepAsHeard = kept.keepAsHeard
            }
            segment.recordedOnWatch = clips.first { line.start >= $0.startedAt.addingTimeInterval(-0.5) && line.start <= $0.endedAt }
                .map { WatchClip.isWatchFile($0.fileName) } ?? false
            segment.conversation = conversation
            context.insert(segment)
        }
        conversation.previousTranscript = snapshot.encoded()
        conversation.transcriptionEngineRaw = (usedWhisper ? TranscriptionEngine.whisper : .apple).rawValue
        conversation.retranscribeFinishPending = true
        save()
        return true
    }

    /// Puts back the transcript from before the last Re-transcribe, then re-summarizes.
    func undoRetranscribe(_ conversation: Conversation) async {
        guard !conversation.isGone, let snapshot = RetranscribeUndo.decode(conversation.previousTranscript) else { return }
        conversation.segments.forEach { context.delete($0) }
        save()
        for line in snapshot.lines {
            let segment = TranscriptSegment(startedAt: line.start, endedAt: line.end, text: line.text,
                                            speakerKey: line.speakerKey)
            segment.originalText = line.originalText
            segment.cleanedByOpenMic = line.cleanedByOpenMic
            segment.keepAsHeard = line.keepAsHeard
            segment.recordedOnWatch = line.recordedOnWatch
            segment.conversation = conversation
            context.insert(segment)
        }
        conversation.transcriptionEngineRaw = snapshot.engine.rawValue
        conversation.previousTranscript = nil
        conversation.retranscribeFinishPending = false
        conversation.retranscribeRequestedAt = nil
        save()
        await summarize(conversation)
        save()
    }

    // MARK: Transcript cleanup

    /// Tidies the transcript with the surrounding lines as context (Settings › Transcripts).
    /// What was heard is kept in `originalText`; lines the user edited or restored are left alone.
    /// Each result must pass `TranscriptCleanup.accept`, so cleanup can't rewrite a line.
    /// `progress` gets (windows done, windows) as it goes.
    func cleanTranscript(of conversation: Conversation, progress: (Int, Int) -> Void = { _, _ in }) async {
        let mode = deps.settings.transcriptCleanup
        guard mode != .asHeard, let cleaner = deps.cleaner, deps.summarizer.isAvailable else { return }
        let segments = conversation.orderedSegments
        var bySegment: [Int: TranscriptSegment] = [:]
        var lines: [TranscriptCleanup.Line] = []
        for (index, segment) in segments.enumerated() {
            let heard = segment.cleanedByOpenMic ? (segment.originalText ?? segment.text) : segment.text
            bySegment[index + 1] = segment
            lines.append(.init(number: index + 1,
                               speaker: segment.speakerKey.map(conversation.speakerName(for:)) ?? "Someone",
                               text: heard))
        }
        let hints = recognitionHints(for: conversation)
        let windows = TranscriptCleanup.windows(lines)
        for (done, window) in windows.enumerated() {
            guard !Task.isCancelled, !conversation.isGone else { return }
            progress(done, windows.count)
            let results: [Int: String]
            do {
                results = try await cleaner.clean(window, mode: mode, hints: hints)
            } catch {
                log.info("Cleanup stopped: \(error.localizedDescription)")
                return
            }
            for line in window.lines {
                guard let segment = bySegment[line.number], !segment.isUserEdited, !segment.keepAsHeard,
                      let result = results[line.number] else { continue }
                if let cleaned = TranscriptCleanup.accept(original: line.text, cleaned: result, mode: mode) {
                    segment.originalText = line.text
                    segment.text = cleaned
                    segment.cleanedByOpenMic = true
                } else if segment.cleanedByOpenMic {
                    segment.text = line.text          // a redo in a stricter mode: back to what was heard
                    segment.originalText = nil
                    segment.cleanedByOpenMic = false
                }
            }
        }
    }

    /// Older conversations whose transcript hasn't been cleaned and checked yet.
    func accuracyRedoCount() -> Int {
        (try? context.fetchCount(accuracyRedoDescriptor())) ?? 0
    }

    /// Cleans up and re-summarizes older conversations, newest first. Pins, edits and to-dos are kept.
    /// Conversations waiting for Re-transcribe are left to it, since it does the same steps on the
    /// new transcript (bug 2026-12-13: both jobs worked on the same conversation at once).
    func redoAccuracy(progress: (ReprocessProgress) -> Void) async {
        let conversations = ((try? context.fetch(accuracyRedoDescriptor())) ?? [])
            .filter { !$0.segments.isEmpty && $0.retranscribeRequestedAt == nil }
        defer { redoingID = nil }
        for (index, conversation) in conversations.enumerated() {
            guard !Task.isCancelled, deps.summarizer.isAvailable else {
                return announce(ProcessingNotice(job: .redoAccuracy, total: conversations.count, done: index, paused: true))
            }
            guard !conversation.isGone, conversation.retranscribeRequestedAt == nil else { continue }
            redoingID = conversation.id
            var step = ReprocessProgress(id: conversation.id, number: index + 1, total: conversations.count, step: .cleanup)
            progress(step)
            await cleanTranscript(of: conversation) { part, parts in
                step.part = part
                step.parts = parts
                progress(step)
            }
            step.step = .summary
            step.part = 0
            step.parts = 0
            progress(step)
            await summarize(conversation)
            save()
        }
        announce(ProcessingNotice(job: .redoAccuracy, total: conversations.count, done: conversations.count))
    }

    private func accuracyRedoDescriptor() -> FetchDescriptor<Conversation> {
        let summarized = ConversationStatus.summarized.rawValue
        return FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.statusRaw == summarized && !$0.isArchived && $0.summaryCheckedAt == nil },
            sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
    }

    /// Conversations summarized before meeting minutes / the Gist that still have a transcript.
    func olderSummaryCount() -> Int {
        (try? context.fetchCount(olderSummariesDescriptor())) ?? 0
    }

    /// Rewrites older summaries in the new formats, newest first. Pins, edits and to-dos are kept.
    func updateOlderSummaries(progress: (Int, Int) -> Void) async {
        let conversations = (try? context.fetch(olderSummariesDescriptor())) ?? []
        for (index, conversation) in conversations.enumerated() {
            guard !Task.isCancelled, deps.summarizer.isAvailable else {
                return announce(ProcessingNotice(job: .olderSummaries, total: conversations.count, done: index, paused: true))
            }
            progress(index + 1, conversations.count)
            await summarize(conversation)
            save()
        }
        announce(ProcessingNotice(job: .olderSummaries, total: conversations.count, done: conversations.count))
    }

    private func olderSummariesDescriptor() -> FetchDescriptor<Conversation> {
        let summarized = ConversationStatus.summarized.rawValue
        return FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.statusRaw == summarized && $0.kindRaw == nil && !$0.isArchived },
            sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
    }

    /// The user picked a type from the badge: keep it and rewrite the summary in that format.
    func setKind(_ kind: ConversationKind, for conversation: Conversation) async {
        conversation.kind = kind
        conversation.kindIsUserSet = true
        conversation.kindReason = "you chose"
        await resummarize(conversation)
    }

    /// Meeting or everyday: the calendar first (opt-in), then length, speakers, phrases and place.
    /// A type the user picked is kept.
    private func classify(_ conversation: Conversation) -> SummaryContext {
        let event = deps.calendar?.event(overlapping: conversation.startedAt, conversation.endedAt)
        if let event {
            conversation.calendarTitle = event.title
            conversation.calendarAttendees = event.attendees
            conversation.calendarLocation = event.location
            conversation.calendarStart = event.start
            conversation.calendarEnd = event.end
        }
        if !conversation.kindIsUserSet, event == nil, let meeting = conversation.detectedMeeting {
            conversation.kind = .meeting
            conversation.kindReason = meeting.confidence == .high ? "detected" : "probably a meeting"
        } else if !conversation.kindIsUserSet {
            let lines = conversation.orderedSegments
            let result = ConversationKindDetector.detect(
                start: conversation.startedAt, end: conversation.endedAt,
                speakerCount: conversation.speakerKeys.count,
                transcript: lines.map(\.text).joined(separator: " "),
                placeName: conversation.placeName, event: event)
            conversation.kind = result.kind
            conversation.kindReason = result.reason
        }
        let kind = conversation.kind ?? .everyday
        return SummaryContext(kind: kind,
                              calendarTitle: kind == .meeting ? conversation.calendarTitle : nil,
                              attendees: kind == .meeting ? conversation.calendarAttendees : [],
                              nextMeeting: kind == .meeting ? event?.nextOccurrence : nil,
                              ownerName: ownerName)
    }

    /// The user's first name from Settings, if set.
    /// People the user added (Add Person). A coworker owning a to-do counts as work context.
    private var peopleBook: PeopleBook {
        guard let data = deps.settings.defaults.data(forKey: SettingsKey.peopleBook),
              let book = try? JSONDecoder().decode(PeopleBook.self, from: data) else { return PeopleBook() }
        return book
    }

    private var dismissedTasks: DismissedTasks {
        guard let data = deps.settings.defaults.data(forKey: SettingsKey.dismissedTasks),
              let list = try? JSONDecoder().decode(DismissedTasks.self, from: data) else { return DismissedTasks() }
        return list
    }

    private var ownerName: String? {
        let name = deps.settings.defaults.string(forKey: SettingsKey.ownerName)?.trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty ? nil : name
    }

    func summarize(_ conversation: Conversation) async {
        if deps.summarizer.isAvailable {
            do {
                let numbered = NumberedTranscript(lines: conversation.transcriptLines, speakerName: conversation.speakerName(for:))
                var context = classify(conversation)
                context.checkAgainstTranscript = deps.settings.checkSummaries
                let digest = try await deps.summarizer.digest(for: numbered.text, date: conversation.startedAt, context: context)
                apply(digest, from: numbered, to: conversation, nextMeeting: context.nextMeeting)
                conversation.summaryCheckedAt = digest.check == nil ? nil : deps.now()
                conversation.summaryCorrections = digest.check.map { $0.corrections + $0.removed } ?? 0
                // It works now. A Settings problem (off, downloading) clears here; the waiting banner's
                // reason clears once no conversation is waiting (refreshSummariesWaiting), so one
                // success doesn't hide the banner while another conversation still has no summary.
                if let error = lastError, Self.isSummaryAvailabilityError(error), SummaryBanner.reason(for: error) == nil {
                    lastError = nil
                }
            } catch {
                // Keep the transcript searchable even when summaries fail.
                let problem = (error as? OpenMicError)
                    ?? (error is ModelGate.ModelTimeout ? .summaryTimedOut : .intelligenceUnavailable(error.localizedDescription))
                report(problem)
                applyFallbackTitle(to: conversation)
                // Summarize it later, once Apple Intelligence is ready (not for content it declined).
                if Self.isSummaryAvailabilityError(problem) { conversation.needsSummaryUpdate = true }
            }
        } else {
            if let reason = deps.summarizer.unavailableError { report(reason) }
            applyFallbackTitle(to: conversation)
            conversation.needsSummaryUpdate = true
        }
        conversation.title = MeetingTitle.titled(conversation.title, isSureMeeting: conversation.isSureMeeting)   // "Meeting: …"
        await indexInBackground(conversation)
        conversation.status = .summarized
        refreshSummariesWaiting()
    }

    private func apply(_ digest: SummaryDigest, from numbered: NumberedTranscript, to conversation: Conversation,
                       nextMeeting: Date? = nil) {
        conversation.backfillSourcedItems()     // older conversations: keep the user's state when merging
        let ownerName = ownerName
        let people = peopleBook
        let workContext = TaskTagRules.isWorkContext(placeName: conversation.placeName,
                                                     hasCalendarEvent: conversation.calendarTitle != nil)
        func sourced(_ line: SourcedLine) -> SourcedText {
            SourcedText(text: OwnerVoice.rewrite(line.text, ownerName: ownerName), sourceIDs: numbered.sourceIDs(for: line.lines))
        }
        conversation.title = digest.title
        // Lists of 3+ things become bullets in code, whatever the model wrote.
        conversation.summaryItems = SummaryMerge.mergeTexts(existing: conversation.summaryItems, fresh: SummaryCleanup.expandLists(digest.summary.map {
            var item = sourced($0)
            item.group = $0.group
            item.label = $0.label
            return item
        }))
        conversation.keyPointItems = SummaryMerge.mergeTexts(existing: conversation.keyPointItems, fresh: digest.keyPoints.map(sourced))
        var notes = digest.notes
        // A repeating calendar meeting gives the next date when nobody said it.
        if let next = nextMeeting, !notes.contains(where: { $0.section == .nextMeeting }) {
            notes.append(SourcedLine(text: next.formatted(.dateTime.weekday(.abbreviated).month().day().hour().minute()),
                                     section: .nextMeeting, date: next))
        }
        let freshNotes = notes.map {
            var item = sourced($0)
            item.section = $0.section
            item.category = $0.category
            item.date = $0.date
            return item
        }
        // "Worth remembering" shouldn't repeat what the gist already says.
        let remember = SummaryCleanup.removeRepeats(freshNotes.filter { $0.section == .remember }, of: conversation.summaryItems)
        conversation.noteItems = SummaryMerge.mergeTexts(existing: conversation.noteItems,
                                                         fresh: freshNotes.filter { $0.section != .remember || remember.contains($0) })
        // Skip anything like a to-do the user already marked "Not a to-do".
        let dismissed = dismissedTasks
        let actionItems = digest.actionItems.filter { !dismissed.matches($0.task) }
        let lineText = Dictionary(conversation.segments.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
        conversation.taskItems = SummaryMerge.mergeTasks(existing: conversation.taskItems, fresh: actionItems.map {
            // The owner's own first name means "Me". Raw labels like "Speaker 2" are kept as written,
            // so naming that speaker later moves the to-do to them; until then it shows as Unassigned.
            let owner = TaskOwner.normalize($0.owner, ownerName: ownerName) == TaskOwner.me ? TaskOwner.me : $0.owner
            return TaskItem(task: OwnerVoice.rewrite($0.task, ownerName: ownerName), owner: owner, sourceIDs: numbered.sourceIDs(for: $0.lines),
                            dueDate: $0.dueDate,
                            tags: TaskTagRules.adjust($0.tags, kind: conversation.kind,
                                                      isWorkContext: workContext || people.isCoworker(owner)),
                            // Sure ones go straight to To-dos; unsure ones wait in Review To-dos.
                            needsReview: TaskConfidence.needsReview(
                                task: $0.task, hasDueDate: $0.dueDate != nil,
                                sourceText: numbered.sourceIDs(for: $0.lines).compactMap { lineText[$0] }.joined(separator: " ")))
        })
        conversation.topics = digest.topics
        conversation.needsSummaryUpdate = false
        conversation.syncMirrors()
        pushReminders(for: conversation)
    }

    // MARK: Editing (the transcript is the source of truth)

    /// Corrects a transcript line. Keeps what speech recognition heard, learns
    /// repeated corrections as vocabulary, and flags the summary as out of date.
    func editSegment(_ segment: TranscriptSegment, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != segment.text, let conversation = segment.conversation else { return }
        var vocabulary = deps.settings.personalVocabulary
        vocabulary.learn(from: segment.text, to: trimmed)
        deps.settings.personalVocabulary = vocabulary
        if segment.originalText == nil { segment.originalText = segment.text }
        segment.cleanedByOpenMic = false     // now the user's edit; what was heard stays in originalText
        segment.text = trimmed
        if segment.originalText == trimmed { segment.originalText = nil }
        transcriptChanged(conversation)
    }

    /// Restores what speech recognition originally heard.
    func revertSegment(_ segment: TranscriptSegment) {
        guard let original = segment.originalText, let conversation = segment.conversation else { return }
        segment.text = original
        segment.originalText = nil
        if segment.cleanedByOpenMic { segment.keepAsHeard = true }    // don't clean it up again
        segment.cleanedByOpenMic = false
        transcriptChanged(conversation)
    }

    /// Fixes who said a line (diarization mistakes).
    func reassignSpeaker(of segment: TranscriptSegment, to key: String) {
        reassignSpeaker(of: [segment], to: key)
    }

    /// A whole paragraph moves in one change: one save and one search-index refresh,
    /// not one per line (that froze a long conversation after a speaker change).
    func reassignSpeaker(of segments: [TranscriptSegment], to key: String) {
        let moving = segments.filter { !$0.isDeleted && $0.modelContext != nil && $0.speakerKey != key }
        guard let conversation = moving.first?.conversation, !conversation.isGone else { return }
        moving.forEach { $0.speakerKey = key }
        transcriptChanged(conversation)
    }

    /// A speaker was named: Ask's passages carry names ("Juan: …"), so rebuild them.
    func speakerNamesChanged(in conversation: Conversation) {
        save()
        reindexSoon(conversation)
    }

    /// Saves direct edits to summary items and to-dos (no regeneration needed).
    func commitEdits(to conversation: Conversation) {
        conversation.syncMirrors()
        pushReminders(for: conversation)
        indexSummary(conversation)
        save()
    }

    /// Changes one to-do (complete, reassign, snooze, delete…) and syncs it everywhere.
    func updateTask(_ id: UUID, in conversation: Conversation, _ change: (inout TaskItem) -> Void) {
        guard let index = conversation.taskItems.firstIndex(where: { $0.id == id }) else { return }
        var item = conversation.taskItems[index]
        let wasDone = item.isDone
        change(&item)
        if item.isDone != wasDone { item.completedAt = item.isDone ? deps.now() : nil }
        conversation.taskItems[index] = item
        commitEdits(to: conversation)
    }

    // MARK: Upgrades

    /// Conversations summarized by an earlier build only have plain summary fields;
    /// give them editable, source-linked items so their to-dos show up everywhere.
    /// Runs once per app launch (it used to run on every return to the app, which
    /// re-read every conversation on the main thread and made scrolling stutter).
    private var didUpgradeThisLaunch = false

    func upgradeLegacySummaries() async {
        guard !didUpgradeThisLaunch else { return }
        didUpgradeThisLaunch = true
        let summarized = ConversationStatus.summarized.rawValue
        let all = (try? context.fetch(FetchDescriptor<Conversation>(predicate: #Predicate { $0.statusRaw == summarized }))) ?? []
        var changed = false
        for conversation in all where conversation.taskItems.isEmpty && conversation.summaryItems.isEmpty
            && (!conversation.actionItems.isEmpty || !conversation.summary.isEmpty) {
            conversation.backfillSourcedItems()
            changed = true
        }
        // Meetings are named "Meeting: …" (2026-12-12), older ones included; Everyday never is.
        for conversation in all {
            let titled = MeetingTitle.titled(conversation.title, isSureMeeting: conversation.isSureMeeting)
            guard !titled.isEmpty, titled != conversation.title else { continue }
            conversation.title = titled
            changed = true
        }
        // Conversations left without a summary because one part was declined or the notes of a long
        // conversation were too long (fixed 2026-12-13): try each once more.
        let summaryRetryKey = "summaryRetryV1"
        if !deps.settings.defaults.bool(forKey: summaryRetryKey) {
            for conversation in all where !conversation.isArchived && conversation.summary.isEmpty
                && conversation.summaryItems.isEmpty && !conversation.segments.isEmpty {
                conversation.needsSummaryUpdate = true
                changed = true
            }
            deps.settings.defaults.set(true, forKey: summaryRetryKey)
        }
        // Summaries became searchable in this build.
        for conversation in all where !conversation.chunks.contains(where: { $0.kind == .summary }) {
            indexSummary(conversation)
            changed = true
        }
        // Conversations that lost their passages (older builds skipped a chunk when the
        // embedding model returned nothing), so Ask searched 0 conversations.
        for conversation in all where !conversation.isArchived && !conversation.segments.isEmpty
            && !conversation.chunks.contains(where: { $0.kind == .transcript }) {
            await indexInBackground(conversation)
            changed = true
        }
        // Add vectors to keyword-only chunks once the embedding model is available, and
        // re-embed chunks from an older model (Apple's sentence model → MiniLM, 2026-12-08).
        let currentModel = deps.embedder.modelID
        let keywordOnly = (try? context.fetch(FetchDescriptor<MemoryChunk>(
            predicate: #Predicate { $0.embeddingModel != currentModel }))) ?? []
        let vectors = await Self.embedOffMain(keywordOnly.map(\.text), with: deps.embedder)
        for (chunk, vector) in zip(keywordOnly, vectors) where !vector.isEmpty && !chunk.isDeleted {
            chunk.embeddingInt8 = Data(VectorMath.quantize(vector))
            chunk.embeddingModel = deps.embedder.modelID
            changed = true
        }
        // Earlier summaries called the owner "Me" ("Me is reminded…"); say "you".
        let voiceKey = "ownerVoiceV1"
        if !deps.settings.defaults.bool(forKey: voiceKey) {
            for conversation in all where Self.applyOwnerVoice(to: conversation) {
                indexSummary(conversation)
                changed = true
            }
            deps.settings.defaults.set(true, forKey: voiceKey)
        }
        // Compact older Float32 vectors to int8 (4× smaller, same ranking).
        let compactedKey = "compactIndexV1"
        if !deps.settings.defaults.bool(forKey: compactedKey) {
            for chunk in (try? context.fetch(FetchDescriptor<MemoryChunk>())) ?? []
            where chunk.embeddingInt8.isEmpty && !chunk.embeddingData.isEmpty {
                chunk.embeddingInt8 = Data(VectorMath.quantize(VectorMath.decode([UInt8](chunk.embeddingData))))
                chunk.embeddingData = Data()
                changed = true
            }
            deps.settings.defaults.set(true, forKey: compactedKey)
        }
        if changed { save() }
    }

    // MARK: Talk time

    func recordTalkTime(of conversations: [Conversation]) {
        var ledger = deps.settings.talkTimeLedger
        for conversation in conversations {
            ledger.record(conversation.id, start: conversation.startedAt, duration: conversation.duration)
        }
        deps.settings.talkTimeLedger = ledger
    }

    /// First launch with the ledger: count conversations already on this iPhone.
    func seedTalkTimeIfNeeded() {
        guard !deps.settings.talkTimeLedger.isSeeded else { return }
        let summarized = ConversationStatus.summarized.rawValue
        let existing = (try? context.fetch(FetchDescriptor<Conversation>(predicate: #Predicate { $0.statusRaw == summarized }))) ?? []
        recordTalkTime(of: existing)
        var ledger = deps.settings.talkTimeLedger
        ledger.isSeeded = true
        deps.settings.talkTimeLedger = ledger
    }

    // MARK: Reminders

    /// Mirrors this conversation's to-dos into Reminders (only "Me" items are kept there).
    private func pushReminders(for conversation: Conversation) {
        guard let reminders = deps.reminders, reminders.isEnabled else { return }
        let notes = "From \"\(conversation.title)\" · \(conversation.startedAt.formatted(date: .abbreviated, time: .shortened))"
        var items = conversation.taskItems
        var changed = false
        for index in items.indices {
            guard items[index].isMine || items[index].reminderID != nil else { continue }
            let id = reminders.push(items[index], notes: notes)
            if id != items[index].reminderID {
                items[index].reminderID = id
                changed = true
            }
        }
        if changed { conversation.taskItems = items }
    }

    /// After turning sync on: push every conversation.
    func syncAllReminders() {
        for conversation in (try? context.fetch(FetchDescriptor<Conversation>())) ?? [] {
            pushReminders(for: conversation)
        }
        save()
    }

    /// Picks up to-dos completed (or reopened) in the Reminders app.
    private var lastReminderPull: Date?

    func pullReminderChanges() {
        guard let reminders = deps.reminders, reminders.isEnabled else { return }
        // Reads every conversation: at most every 5 minutes, not on every return to the app.
        if let lastReminderPull, deps.now().timeIntervalSince(lastReminderPull) < 5 * 60 { return }
        lastReminderPull = deps.now()
        var dirty = false
        for conversation in (try? context.fetch(FetchDescriptor<Conversation>())) ?? [] {
            var items = conversation.taskItems
            var changed = false
            for index in items.indices {
                guard let reminderID = items[index].reminderID, !items[index].isDeleted else { continue }
                guard let completed = reminders.isCompleted(reminderID: reminderID) else {
                    items[index].reminderID = nil      // deleted in Reminders: stop syncing, keep the to-do
                    changed = true
                    continue
                }
                if completed != items[index].isDone {
                    items[index].setDone(completed, at: deps.now())
                    changed = true
                }
            }
            if changed {
                conversation.taskItems = items
                conversation.syncMirrors()
                dirty = true
            }
        }
        if dirty { save() }
    }

    private func transcriptChanged(_ conversation: Conversation) {
        conversation.needsSummaryUpdate = !conversation.summaryItems.isEmpty || !conversation.summary.isEmpty
        save()
        reindexSoon(conversation)     // Ask uses the corrected text a moment later
    }

    /// Pending search-index refreshes after an edit, one per conversation.
    @ObservationIgnored private var reindexTasks: [PersistentIdentifier: Task<Void, Never>] = [:]

    /// Waits for search-index refreshes started by edits (tests, and before a full re-index).
    func waitForReindex() async {
        while let task = reindexTasks.values.first {
            await task.value
            if let id = reindexTasks.first(where: { $0.value == task })?.key { reindexTasks[id] = nil }
        }
    }

    /// Refreshes Ask's passages for a conversation shortly after an edit, with the
    /// embeddings off the main thread. Edits in quick succession (a speaker change,
    /// then lines that follow by voice) share one refresh. Rebuilding a long
    /// conversation's index on the main thread for every line froze the app.
    private func reindexSoon(_ conversation: Conversation) {
        let id = conversation.persistentModelID
        reindexTasks[id]?.cancel()
        reindexTasks[id] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, !Task.isCancelled, !conversation.isGone else { return }
            await self.indexInBackground(conversation)
            guard !Task.isCancelled else { return }
            self.reindexTasks[id] = nil
            self.save()
        }
    }

    /// A title from the first words, for a conversation that has never been summarized.
    /// A redo that fails (Re-transcribe, Redo, a timed-out request) keeps the summary's title.
    private func applyFallbackTitle(to conversation: Conversation) {
        guard conversation.summaryItems.isEmpty, conversation.summary.isEmpty else { return }
        let words = conversation.plainTranscript.split(whereSeparator: \.isWhitespace).prefix(6)
        conversation.title = words.joined(separator: " ") + (words.count == 6 ? "…" : "")
    }

    // MARK: Speakers

    /// Runs on the whole conversation so "Speaker 2" means the same person throughout.
    /// Failure is non-fatal: the conversation keeps going without labels, and
    /// `speakerIssue` records why so the People row can say so and offer a retry.
    private func labelSpeakers(in conversation: Conversation) async {
        var issue: SpeakerIssue?
        var heardAudio = false
        do {
            // Windows of ≤10 minutes keep memory flat however long the conversation is;
            // voices are matched across windows so "Speaker 2" stays the same person.
            let clips = conversation.audioClips.sorted { $0.startedAt < $1.startedAt }
            let windows = SpeakerWindows.plan(clips.map { (id: $0, duration: $0.endedAt.timeIntervalSince($0.startedAt)) },
                                              maxDuration: Self.diarizationWindow)
            var stitcher = SpeakerWindows.Stitcher()
            defer { recognizeSpeakers(in: conversation, voices: stitcher.speakerVoices) }
            for window in windows {
                // Reading up to 10 min of audio takes a moment: do it off the main thread
                // so scrolling and taps stay responsive while a conversation is processed.
                let store = deps.audioStore
                let (samples, offsets) = try await Task.detached(priority: .utility) {
                    try store.loadSamples(of: window)
                }.value
                guard !samples.isEmpty else { continue }
                heardAudio = true
                // Speech-to-text and speaker models together are the app's biggest memory peak.
                await deps.transcriber.releaseMemory()
                let diarized = try await deps.diarizer.diarizeWithVoices(samples: samples)
                guard !diarized.turns.isEmpty else { continue }
                let turns = stitcher.add(diarized.turns, voices: diarized.voices)
                let names = Set(window.map(\.fileName))
                for segment in Array(conversation.segments) {
                    guard let clip = window.first(where: {
                        segment.startedAt >= $0.startedAt.addingTimeInterval(-0.5) && segment.startedAt <= $0.endedAt
                    }), names.contains(clip.fileName), let offset = offsets[clip.fileName] else { continue }
                    let start = offset + segment.startedAt.timeIntervalSince(clip.startedAt)
                    let end = offset + segment.endedAt.timeIntervalSince(clip.startedAt)
                    if splitWhereVoiceChanges(segment, lineStart: start, turns: turns, in: conversation) { continue }
                    segment.speakerKey = SpeakerTurns.speaker(from: start, to: end, in: turns)
                }
                await labelUnknownLinesByVoice(in: conversation, window: window, samples: samples,
                                               offsets: offsets, speakers: stitcher.speakerVoices)
            }
            if !heardAudio {
                // Only say the audio is gone when the files really are. Clips that exist but
                // gave no samples are a read failure, which "Find Speakers Again" can retry.
                let store = deps.audioStore
                let onDisk = clips.filter { FileManager.default.fileExists(atPath: store.url(for: $0.fileName).path(percentEncoded: false)) }.count
                log.error("No audio read for speakers: \(onDisk) of \(clips.count) clip files on disk")
                issue = onDisk == 0 ? .noAudio : .failed
            }
        } catch OpenMicError.diarizationUnavailable {
            log.error("Diarization models unavailable")
            issue = .modelsUnavailable
        } catch {
            log.error("Diarization failed: \(error.localizedDescription)")
            issue = .failed
        }
        let labeled = conversation.segments.contains { $0.speakerKey != nil }
        conversation.speakerIssue = labeled ? nil : (issue ?? .noVoices)
    }

    /// A line that holds two voices is cut where the voice changes (word timings), and each
    /// piece gets its own speaker. Lines the user edited, or with no word times, stay whole.
    /// Returns true when the line was split (speakers already set).
    private func splitWhereVoiceChanges(_ segment: TranscriptSegment, lineStart: Double, turns: [SpeakerTurn],
                                        in conversation: Conversation) -> Bool {
        guard !segment.isEdited,
              let pieces = LineSplit.split(text: segment.text, words: segment.wordTimes, lineStart: lineStart, turns: turns)
        else { return false }
        let origin = segment.startedAt, lineEnd = segment.endedAt
        for (index, piece) in pieces.enumerated() {
            let line = index == 0 ? segment : TranscriptSegment(startedAt: origin, endedAt: origin, text: "")
            line.startedAt = index == 0 ? origin : origin.addingTimeInterval(piece.start)
            line.endedAt = index == pieces.count - 1 ? lineEnd : min(lineEnd, origin.addingTimeInterval(piece.end))
            line.text = piece.text
            line.speakerKey = piece.speakerKey
            // The first piece keeps the line's start, so its word times stay measured from there.
            line.wordTimes = index > 0 ? piece.words : piece.words.map {
                WordTime(text: $0.text, start: $0.start + piece.start, end: $0.end + piece.start)
            }
            if index > 0 {
                line.recordedOnWatch = segment.recordedOnWatch
                line.conversation = conversation
                context.insert(line)
            }
        }
        log.info("Split a line with \(pieces.count) voices")
        return true
    }

    /// Lines no diarizer turn covered are sampled on their own and compared with this
    /// conversation's voices. Only a strong match labels them; the rest stay Unknown
    /// (never guessed from the neighbouring line).
    private func labelUnknownLinesByVoice(in conversation: Conversation, window: [AudioClipRef], samples: [Float],
                                          offsets: [String: TimeInterval], speakers: [String: [Float]]) async {
        guard !speakers.isEmpty else { return }
        let rate = AudioFormat.sampleRate
        var lines: [(id: UUID, start: Double, end: Double, labeled: Bool)] = []
        for segment in conversation.orderedSegments {
            guard let clip = window.first(where: {
                segment.startedAt >= $0.startedAt.addingTimeInterval(-0.5) && segment.startedAt <= $0.endedAt
            }), let offset = offsets[clip.fileName] else { continue }
            lines.append((segment.id, offset + segment.startedAt.timeIntervalSince(clip.startedAt),
                          offset + segment.endedAt.timeIntervalSince(clip.startedAt), segment.speakerKey != nil))
        }
        let byID = Dictionary(conversation.segments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for span in VoiceByLine.longest(VoiceByLine.spans(lines)) {     // capped: see maximumChecks
            let from = max(0, Int(span.start * rate)), to = min(samples.count, Int(span.end * rate))
            guard to - from >= Int(VoiceByLine.minimumDuration * rate) else { continue }
            guard let voice = try? await dominantVoice(in: Array(samples[from..<to])),
                  let match = VoiceByLine.match(voice, among: speakers) else { continue }
            span.lineIDs.forEach { byID[$0]?.speakerKey = match.key }
        }
    }

    enum TeachResult: Equatable {
        /// Saved to your voice or to a person who agreed to be recognized.
        case learned
        /// Someone new: ask once for consent (Who Is This? with Remember voice).
        case needsConsent
        /// "Recognize people I name" is off.
        case recognitionOff
        /// The audio is already deleted, so there's nothing to learn from.
        case noAudio
        /// The audio is kept, but this person's lines don't hold enough clear speech yet
        /// (under about 3 s, or no single voice found). Tagging more of their lines retries.
        case notEnoughVoice
    }

    /// You said who spoke some lines: learn that voice for next time. Your own voice
    /// always learns; another person only after they've been remembered with consent.
    func teachVoice(of key: String, in conversation: Conversation) async -> TeachResult {
        guard let name = conversation.speakerNames[key], !name.isEmpty else { return .needsConsent }
        guard !conversation.audioClips.isEmpty else { return .noAudio }
        if name == TaskOwner.me {
            return await learnOwnerVoice(from: conversation, speakerKey: key) ? .learned : .notEnoughVoice
        }
        guard deps.settings.recognizeOthers else { return .recognitionOff }
        let known = deps.voiceProfiles?.loadPeople() ?? []
        let consented = peopleBook.person(named: name)?.voiceConsentAt != nil      // asked once, kept on their profile
        guard consented || known.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            return .needsConsent
        }
        switch await rememberVoice(of: name, from: conversation, speakerKey: key) {
        case .remembered, .updated: return .learned
        case .noAudio: return .noAudio
        case .notEnoughVoice: return .notEnoughVoice
        }
    }

    /// One line moved to a new speaker, with the speaker it had before (for Undo).
    struct Relabel: Equatable, Sendable {
        let lineID: UUID
        let previousKey: String?
    }

    /// After you name a speaker (Harvey 2026-12-08): the rest of this conversation
    /// follows right away, but only by voice. Unnamed speakers and runs of Unknown lines
    /// whose voice is a strong match (≥ 0.72, the same bar as "Me") for this speaker,
    /// and closer to them than to anyone else named here, take the name. Never by position.
    func relabelByVoice(toward key: String, in conversation: Conversation,
                        threshold: Float? = nil) async -> [Relabel] {
        let bar = threshold ?? deps.settings.voiceMatch.threshold
        guard !conversation.isGone, let name = conversation.speakerNames[key], !name.isEmpty,
              !conversation.audioClips.isEmpty, let target = await voice(of: key, in: conversation) else { return [] }
        let present = Set(conversation.segments.compactMap(\.speakerKey))
        let named = present.filter { !(conversation.speakerNames[$0] ?? "").isEmpty }
        var namedVoices: [String: [Float]] = [key: target]
        for other in named.sorted() where other != key {
            if let voice = await voice(of: other, in: conversation) { namedVoices[other] = voice }
        }
        func belongs(_ voice: [Float]) -> Bool {
            VoiceByLine.match(voice, among: namedVoices, threshold: bar)?.key == key
        }

        var changes: [Relabel] = []
        // Whole unnamed speakers ("Speaker 2") with the same voice.
        for other in present.subtracting(named).sorted() {
            guard !conversation.isGone else { return [] }
            let lines = conversation.segments.filter { $0.speakerKey == other }
            guard let voice = await voice(ofLines: lines, in: conversation, minimumSeconds: VoiceByLine.minimumDuration),
                  belongs(voice), !conversation.isGone else { continue }
            for segment in conversation.segments where segment.speakerKey == other {
                changes.append(Relabel(lineID: segment.id, previousKey: other))
                segment.speakerKey = key
            }
        }
        // Runs of Unknown lines, each judged by its own voice.
        let ordered = conversation.orderedSegments
        let origin = conversation.startedAt
        let lines = ordered.map { (id: $0.id, start: $0.startedAt.timeIntervalSince(origin),
                                   end: $0.endedAt.timeIntervalSince(origin), labeled: $0.speakerKey != nil) }
        let byID = Dictionary(ordered.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for span in VoiceByLine.longest(VoiceByLine.spans(lines)) {     // capped: see maximumChecks
            // Lines can be replaced while voices are read (Re-transcribe, Undo): skip those.
            guard !conversation.isGone else { break }
            let members = span.lineIDs.compactMap { byID[$0] }.filter { !$0.isDeleted && $0.modelContext != nil }
            guard !members.isEmpty,
                  let voice = await voice(ofLines: members, in: conversation, minimumSeconds: VoiceByLine.minimumDuration),
                  belongs(voice), !conversation.isGone else { continue }
            for segment in members where !segment.isDeleted && segment.modelContext != nil && segment.speakerKey == nil {
                changes.append(Relabel(lineID: segment.id, previousKey: nil))
                segment.speakerKey = key
            }
        }
        if !changes.isEmpty, !conversation.isGone {
            conversation.speakerIssue = nil
            transcriptChanged(conversation)
        }
        return changes
    }

    /// Undo for `relabelByVoice`: puts the lines back with their previous speakers.
    func undoRelabel(_ changes: [Relabel], in conversation: Conversation) {
        guard !changes.isEmpty, !conversation.isGone else { return }
        let previous = Dictionary(changes.map { ($0.lineID, $0.previousKey) }, uniquingKeysWith: { first, _ in first })
        for segment in conversation.segments {
            if let key = previous[segment.id] { segment.speakerKey = key }
        }
        transcriptChanged(conversation)
    }

    /// "Find Speakers Again": separates voices again while the audio is still held,
    /// keeping any names already given. Returns the issue left, if any.
    @discardableResult
    func findSpeakersAgain(in conversation: Conversation) async -> SpeakerIssue? {
        guard !conversation.isGone else { return nil }
        await labelSpeakers(in: conversation)
        if conversation.speakerIssue == nil {
            if !deps.settings.keepsAudio, !deps.settings.voiceLearning { deleteAudio(of: conversation) }
            transcriptChanged(conversation)     // offers "Update summary" with who said what
        } else {
            save()
        }
        return conversation.speakerIssue
    }

    /// Gives a paragraph (or line) to a person chosen by name, reusing their key in
    /// this conversation or adding one. `name: nil` makes a new, unnamed speaker.
    @discardableResult
    func assignSpeaker(_ segments: [TranscriptSegment], toName name: String?, in conversation: Conversation) -> String {
        let keys = Array(Set(conversation.segments.compactMap(\.speakerKey)))
        let key = SpeakerAssignment.key(for: name, names: conversation.speakerNames, existingKeys: keys)
        if let name, conversation.speakerNames[key] == nil { conversation.speakerNames[key] = name }
        for segment in segments { segment.speakerKey = key }
        conversation.speakerIssue = nil
        transcriptChanged(conversation)
        return key
    }

    // MARK: Voices ("Me" and people you chose to remember)

    /// Names speakers whose voice matches you ("Me") or someone you remembered with
    /// their consent. Fairly-sure matches become suggestions ("Maya?") for you to confirm.
    /// Very close matches refine that profile. Other voices are compared in memory only.
    private func recognizeSpeakers(in conversation: Conversation, voices: [String: [Float]]) {
        guard let store = deps.voiceProfiles, !voices.isEmpty else { return }
        let owner = store.load().flatMap { $0.isUsable ? $0 : nil }
        var people = deps.settings.recognizeOthers ? store.loadPeople() : []
        guard owner != nil || !people.isEmpty else {
            log.info("Voice check: no Your Voice profile and no remembered people, so no names applied")
            return
        }
        let present = Set(conversation.segments.compactMap(\.speakerKey))
        if let owner {
            // Closest any speaker came to "Me", so a miss (e.g. 0.65 vs the 0.72 bar) shows in the log.
            let best = voices.filter { present.contains($0.key) }.values.map { owner.similarity($0) }.max() ?? 0
            log.info("Voice check: \(present.count) speakers, closest to Me \(best, format: .fixed(precision: 2))")
        }
        let matches = VoiceMatcher.assign(speakers: voices.filter { present.contains($0.key) }, owner: owner,
                                          people: people, taken: conversation.speakerNames)
        var ownerProfile = owner
        var peopleChanged = false
        for (key, match) in matches {
            if match.isSuggestion {
                conversation.speakerSuggestions[key] = match.name
                continue
            }
            conversation.speakerNames[key] = match.name
            log.info("Recognized a voice (score \(match.score, format: .fixed(precision: 2)))")
            guard match.score >= VoiceProfile.learnThreshold, let voice = voices[key] else { continue }
            if let id = match.personID, let index = people.firstIndex(where: { $0.id == id }) {
                people[index].profile.add(voice, at: deps.now())
                peopleChanged = true
            } else if match.personID == nil {
                ownerProfile?.add(voice, at: deps.now())
            }
        }
        if let ownerProfile, ownerProfile != owner { try? store.save(ownerProfile) }
        if peopleChanged { try? store.savePeople(people) }
    }

    /// Sets up the profile from a ~30 s reading. Uses the longest talker in the
    /// recording, so a short background voice doesn't become "you".
    func enrollOwnerVoice(samples: [Float]) async throws -> VoiceProfile {
        guard let store = deps.voiceProfiles else { throw OpenMicError.diarizationUnavailable }
        guard let voice = try await dominantVoice(in: samples) else { throw OpenMicError.voiceNotHeard }
        let profile = VoiceProfile(voice: voice, at: deps.now())
        try store.save(profile)
        return profile
    }

    /// Learns from the user marking a speaker as "Me". Returns whether the profile was updated.
    @discardableResult
    func learnOwnerVoice(from conversation: Conversation, speakerKey key: String) async -> Bool {
        guard let store = deps.voiceProfiles, let voice = await voice(of: key, in: conversation) else { return false }
        var profile = store.load() ?? VoiceProfile(voice: [])
        profile.add(voice, at: deps.now())
        do { try store.save(profile) } catch { return false }
        return true
    }

    /// noAudio = the audio is gone; notEnoughVoice = audio kept, but too little clear speech from this person.
    enum RememberResult: Equatable { case remembered, updated, noAudio, notEnoughVoice }

    /// Remembers (or refines) a person's voice. Call only after the user confirmed
    /// that person agreed to be recognized. Without audio, nothing is stored.
    func rememberVoice(of name: String, from conversation: Conversation, speakerKey key: String) async -> RememberResult {
        guard let store = deps.voiceProfiles, !conversation.audioClips.isEmpty else { return .noAudio }
        guard let voice = await voice(of: key, in: conversation) else { return .notEnoughVoice }
        var people = store.loadPeople()
        let result: RememberResult
        let profile = peopleBook.person(named: name)
        if let index = people.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            people[index].profile.add(voice, at: deps.now())
            if people[index].personID == nil { people[index].personID = profile?.id }
            result = .updated
        } else {
            people.append(KnownVoice(name: name, profile: VoiceProfile(voice: voice, at: deps.now()),
                                     consentedAt: profile?.voiceConsentAt ?? deps.now(), personID: profile?.id))
            result = .remembered
        }
        do { try store.savePeople(people) } catch {
            log.error("Couldn't save a remembered voice: \(error.localizedDescription)")
            return .notEnoughVoice
        }
        return result
    }

    /// One speaker's average voice, from this conversation's audio (only while it still
    /// exists). Uses that speaker's lines only, capped at 2 minutes.
    private func voice(of key: String, in conversation: Conversation) async -> [Float]? {
        await voice(ofLines: conversation.segments.filter { $0.speakerKey == key }, in: conversation)
    }

    /// The main voice heard in these lines, if there's at least `minimumSeconds` of audio.
    private func voice(ofLines segments: [TranscriptSegment], in conversation: Conversation,
                       minimumSeconds: Double = 3) async -> [Float]? {
        guard !conversation.isGone else { return nil }
        // Copy the times now: the lines may be replaced while audio loads.
        let lines = segments.filter { !$0.isDeleted && $0.modelContext != nil }
            .map { (startedAt: $0.startedAt, endedAt: $0.endedAt) }
        let clips = conversation.audioClips.filter { clip in
            lines.contains { $0.startedAt >= clip.startedAt.addingTimeInterval(-0.5) && $0.startedAt <= clip.endedAt }
        }.sorted { $0.startedAt < $1.startedAt }
        guard !clips.isEmpty else { return nil }
        do {
            var window: [AudioClipRef] = []
            var length: TimeInterval = 0
            for clip in clips where length < 120 {
                window.append(clip)
                length += clip.endedAt.timeIntervalSince(clip.startedAt)
            }
            // Up to 2 min of audio: read it off the main thread so the screen stays responsive.
            let store = deps.audioStore
            let (all, offsets) = try await Task.detached(priority: .userInitiated) {
                try store.loadSamples(of: window)
            }.value
            var samples: [Float] = []
            for line in lines {
                guard let clip = window.first(where: {
                    line.startedAt >= $0.startedAt.addingTimeInterval(-0.5) && line.startedAt <= $0.endedAt
                }), let offset = offsets[clip.fileName] else { continue }
                let rate = AudioFormat.sampleRate
                let from = max(0, Int((offset + line.startedAt.timeIntervalSince(clip.startedAt)) * rate))
                let to = min(all.count, Int((offset + line.endedAt.timeIntervalSince(clip.startedAt)) * rate))
                if from < to { samples.append(contentsOf: all[from..<to]) }
            }
            let seconds = Int(Double(samples.count) / AudioFormat.sampleRate)
            guard samples.count >= Int(AudioFormat.sampleRate * minimumSeconds) else {   // too little to go on
                log.info("Voice sample too short: \(seconds) s from \(lines.count) lines")
                return nil
            }
            guard let voice = try await dominantVoice(in: samples) else {
                log.info("No single voice found in \(seconds) s from \(lines.count) lines")
                return nil
            }
            return voice
        } catch {
            log.error("Couldn't read a voice: \(error.localizedDescription)")
            return nil
        }
    }

    private func dominantVoice(in samples: [Float]) async throws -> [Float]? {
        await deps.transcriber.releaseMemory()
        let result = try await deps.diarizer.diarizeWithVoices(samples: samples)
        let talk = Dictionary(result.turns.map { ($0.speakerKey, $0.end - $0.start) }, uniquingKeysWith: +)
        // Only speakers the diarizer returned a voice for; ties go to the lower key so the pick is repeatable.
        let voiced = talk.filter { !(result.voices[$0.key] ?? []).isEmpty }
        guard let main = voiced.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key else { return nil }
        return result.voices[main]
    }

    // MARK: Index

    /// For a single edited conversation (user-initiated, small).
    private func index(_ conversation: Conversation) {
        let chunks = Chunker.chunks(from: conversation.transcriptLines, speakerName: conversation.speakerName(for:))
        insertChunks(chunks, vectors: chunks.map { deps.embedder.embed($0.text) ?? [] }, into: conversation)
    }

    /// Same as `index`, but the embeddings (the slow part) run off the main thread,
    /// so processing a long conversation doesn't freeze the UI.
    private func indexInBackground(_ conversation: Conversation) async {
        let chunks = Chunker.chunks(from: conversation.transcriptLines, speakerName: conversation.speakerName(for:))
        let vectors = await Self.embedOffMain(chunks.map(\.text), with: deps.embedder)
        guard !conversation.isGone else { return }     // deleted while the vectors were made
        insertChunks(chunks, vectors: vectors, into: conversation)
    }

    private func insertChunks(_ chunks: [TextChunk], vectors: [[Float]], into conversation: Conversation) {
        conversation.chunks.filter { $0.kind == .transcript }.forEach { context.delete($0) }
        for (chunk, vector) in zip(chunks, vectors) {
            // Store the chunk even without a vector: Ask falls back to keyword matching.
            let memory = MemoryChunk(startedAt: chunk.start, text: chunk.text,
                                     embedding: vector, embeddingModel: vector.isEmpty ? "" : deps.embedder.modelID)
            memory.conversation = conversation
            context.insert(memory)
        }
        indexSummary(conversation)
    }

    nonisolated static func embedOffMain(_ texts: [String], with embedder: EmbeddingProviding) async -> [[Float]] {
        guard !texts.isEmpty else { return [] }
        return await Task.detached(priority: .utility) { texts.map { embedder.embed($0) ?? [] } }.value
    }

    /// One searchable chunk with the summary, key points and to-dos. It outlives the
    /// transcript when retention archives the conversation.
    func indexSummary(_ conversation: Conversation) {
        conversation.chunks.filter { $0.kind == .summary }.forEach { context.delete($0) }
        let text = Self.summaryText(conversation)
        guard !text.isEmpty else { return }
        let vector = deps.embedder.embed(text) ?? []   // keyword-only if no vector
        let memory = MemoryChunk(startedAt: conversation.startedAt, text: text, embedding: vector,
                                 embeddingModel: vector.isEmpty ? "" : deps.embedder.modelID, kind: .summary)
        memory.conversation = conversation
        context.insert(memory)
    }

    /// Rewrites "Me …" in generated text to "You …". Returns whether anything changed.
    private static func applyOwnerVoice(to conversation: Conversation) -> Bool {
        func fix(_ items: [SourcedText]) -> [SourcedText] {
            items.map { var item = $0; item.text = OwnerVoice.rewrite(item.text); return item }
        }
        let summary = fix(conversation.summaryItems), keyPoints = fix(conversation.keyPointItems)
        let tasks = conversation.taskItems.map { var item = $0; item.task = OwnerVoice.rewrite(item.task); return item }
        guard summary != conversation.summaryItems || keyPoints != conversation.keyPointItems
                || tasks != conversation.taskItems else { return false }
        conversation.summaryItems = summary
        conversation.keyPointItems = keyPoints
        conversation.taskItems = tasks
        conversation.syncMirrors()
        return true
    }

    static func summaryText(_ conversation: Conversation) -> String {
        guard !conversation.summary.isEmpty || !conversation.keyPoints.isEmpty || !conversation.actionItems.isEmpty else { return "" }
        var parts = ["Summary of \"\(conversation.title)\": \(conversation.summary)"]
        if !conversation.keyPoints.isEmpty { parts.append("Key points: " + conversation.keyPoints.joined(separator: "; ")) }
        for section in SummarySection.allCases where section != .decision && section != .remember {   // those are the key points
            let notes = conversation.notes(section)
            if !notes.isEmpty { parts.append("\(section.title): " + notes.map(\.text).joined(separator: "; ")) }
        }
        let tasks = conversation.visibleTasks.map { "\($0.owner): \($0.task)\($0.isDone ? " (done)" : "")" }
        if !tasks.isEmpty { parts.append("To-dos: " + tasks.joined(separator: "; ")) }
        return parts.joined(separator: "\n")
    }

    // MARK: Location

    private func tagLocation(of conversation: Conversation) {
        guard let location = deps.location, location.isEnabled else { return }
        Task {
            guard let fix = await location.fixForConversation() else { return }
            conversation.latitude = fix.latitude
            conversation.longitude = fix.longitude
            conversation.geocodedName = await location.placeName(for: fix)
            conversation.placeName = conversation.geocodedName
            save()
        }
    }

    // MARK: Retention

    /// Deletes audio past "Delete audio after" (Settings › Privacy). Audio never outlives
    /// its transcript; voice learning and "Find Speakers Again" keep it at least 24 h.
    func expireAudio() {
        let settings = deps.settings
        let summarized = ConversationStatus.summarized.rawValue
        let done = ((try? context.fetch(FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.statusRaw == summarized }))) ?? []).filter { !$0.audioClips.isEmpty }
        var changed = false
        for conversation in done {
            let needsDay = settings.voiceLearning || conversation.speakerIssue?.holdsAudio == true
            guard let hold = settings.audioRetention.hold(transcriptDays: settings.retentionDays,
                                                          minimumHold: needsDay ? Self.voiceLearningHold : 0)
            else { continue }                                   // kept forever
            guard conversation.endedAt < deps.now().addingTimeInterval(-hold) else { continue }
            deleteAudio(of: conversation)
            changed = true
        }
        if changed { save() }
    }

    /// Old name, kept for callers that changed voice learning.
    func expireLearningAudio() { expireAudio() }

    func purge(olderThanDays days: Int) {
        guard days > 0, let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: deps.now()) else { return }
        let old = (try? context.fetch(FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.endedAt < cutoff && !$0.isArchived }))) ?? []
        for conversation in old {
            if conversation === currentConversation { currentConversation = nil }
            deleteAudio(of: conversation)
            // Keep what was learned (summary, key points, to-dos); drop the transcript.
            guard conversation.status == .summarized,
                  !conversation.summary.isEmpty || !conversation.actionItems.isEmpty || !conversation.keyPoints.isEmpty else {
                context.delete(conversation)   // nothing worth keeping
                continue
            }
            if conversation.summaryItems.isEmpty { conversation.backfillSourcedItems() }
            conversation.segments.forEach { context.delete($0) }
            conversation.chunks.filter { $0.kind == .transcript }.forEach { context.delete($0) }
            if !conversation.chunks.contains(where: { $0.kind == .summary }) { indexSummary(conversation) }
            conversation.isArchived = true
        }
        for gap in (try? context.fetch(FetchDescriptor<ListeningGap>(predicate: #Predicate { $0.endedAt < cutoff }))) ?? [] {
            context.delete(gap)
        }
        save()
    }

    func deleteEverything() {
        currentConversation = nil
        for conversation in (try? context.fetch(FetchDescriptor<Conversation>())) ?? [] { context.delete(conversation) }
        for item in (try? context.fetch(FetchDescriptor<PendingAudio>())) ?? [] { context.delete(item) }
        save()
        deps.audioStore.deleteAll()
        deps.voiceProfiles?.delete()
        deps.voiceProfiles?.deletePeople()
        refreshPendingCount()
    }

    // MARK: Helpers

    /// Deletes this conversation's audio files, except clips another conversation still uses
    /// (a meeting split gives a clip that straddles the cut to both sides).
    private func deleteAudio(of conversation: Conversation) {
        guard !conversation.audioClips.isEmpty else { return }
        let id = conversation.id
        let others = (try? context.fetch(FetchDescriptor<Conversation>(predicate: #Predicate { $0.id != id }))) ?? []
        let shared = Set(others.flatMap { $0.audioClips.map(\.fileName) })
        conversation.audioClips.filter { !shared.contains($0.fileName) }.forEach { deps.audioStore.delete($0.fileName) }
        conversation.audioClips = []
    }

    private func hasPendingAudio(for conversationID: UUID, excluding excluded: [UUID] = []) -> Bool {
        let items = (try? context.fetch(FetchDescriptor<PendingAudio>(
            predicate: #Predicate { $0.conversationID == conversationID }))) ?? []
        let skip = Set(excluded)
        return items.contains { !skip.contains($0.id) && !$0.isDeleted }
    }

    private func refreshPendingCount() {
        let clips = (try? context.fetch(FetchDescriptor<PendingAudio>())) ?? []
        pendingCount = clips.filter { $0.failedAt == nil }.count
        waitingConversations = workList().count
        let failed = ConversationStatus.failed.rawValue
        failedCount = (try? context.fetchCount(FetchDescriptor<Conversation>(predicate: #Predicate { $0.statusRaw == failed }))) ?? 0
        refreshSummariesWaiting()
    }

    func save() {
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
