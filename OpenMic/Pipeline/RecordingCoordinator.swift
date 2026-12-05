import AVFoundation
import BackgroundTasks
import Foundation
import Observation
import SwiftData
import UIKit
import UserNotifications
import os

/// Orchestrates the whole pipeline:
///
///   AudioCaptureEngine ──segment files──▶ PendingAudio queue
///        │                                     │  (live: now / battery saver: while charging)
///        ▼                                     ▼
///   level meter, state            TranscriptionService ─▶ TranscriptSegment
///                                                          │ conversation closes after N s of silence
///                                                          ▼
///                                 SpeakerDiarizer ─▶ "who said what" (Speaker 1/2/Me)
///                                                          ▼
///                                 Summarizer (Foundation Models) + Chunker + Embeddings ─▶ Ask
@MainActor
@Observable
final class RecordingCoordinator {
    static let processingTaskID = "app.openmic.process"

    // UI state
    private(set) var captureState: AudioCaptureEngine.State = .idle
    private(set) var level: Float = 0
    private(set) var isProcessing = false
    private(set) var pendingCount = 0
    private(set) var lastError: String?
    private(set) var listeningSince: Date?

    var isRecording: Bool {
        switch captureState {
        case .listening, .capturingSpeech, .interrupted: true
        default: false
        }
    }

    /// Phase 0 battery & uptime logging (Settings › Battery test).
    let batteryLogger: BatteryTestLogger
    /// Optional "where did this happen" tagging (Settings › Location).
    let location = LocationService()
    /// True while a user-initiated start/stop is in flight, so the logger can tell
    /// "you paused" apart from "iOS interrupted".
    private var userAction = false

    private let container: ModelContainer
    private var context: ModelContext { container.mainContext }
    private let capture = AudioCaptureEngine()
    private let transcriber: TranscriptionProviding = AppleSpeechTranscriptionService()
    private let diarizer: SpeakerDiarizing = Diarization.makeDefault()
    private let embedder: EmbeddingProviding = AppleSentenceEmbedding()
    private let summarizer = Summarizer()
    private let log = Logger(subsystem: "app.openmic", category: "pipeline")

    private var currentConversation: Conversation?
    private var closeTimer: Timer?

    init(container: ModelContainer) {
        self.container = container
        self.batteryLogger = BatteryTestLogger(container: container)
        let location = self.location
        batteryLogger.locationStatus = {
            (location.isEnabled ? (location.canTagInBackground ? "Always" : "While Using") : "Off", location.fixCount)
        }
        UIDevice.current.isBatteryMonitoringEnabled = true

        capture.onStateChange = { [weak self] state in self?.handle(state) }
        capture.onLevel = { [weak self] level in self?.level = level }
        capture.onSegment = { [weak self] segment in self?.enqueue(segment) }
        refreshPendingCount()
    }

    // MARK: Settings

    private var mode: ProcessingMode {
        ProcessingMode(rawValue: UserDefaults.standard.string(forKey: SettingsKey.processingMode) ?? "") ?? .live
    }
    private var keepAudio: Bool { UserDefaults.standard.bool(forKey: SettingsKey.keepAudio) }
    private var conversationGap: TimeInterval {
        let v = UserDefaults.standard.double(forKey: SettingsKey.conversationGapSeconds)
        return v > 0 ? v : 120
    }

    func makeRecallEngine() -> RecallEngine { RecallEngine(context: context, embedder: embedder) }

    // MARK: Recording control (must be called from the foreground)

    func toggleRecording() async {
        isRecording ? stopRecording() : await startRecording()
    }

    func startRecording() async {
        lastError = nil
        guard await AVAudioApplication.requestRecordPermission() else {
            lastError = "Microphone access is off. Turn it on in Settings › Privacy › Microphone."
            return
        }
        userAction = true
        capture.setSensitivity(UserDefaults.standard.object(forKey: SettingsKey.vadSensitivity) as? Double ?? 0.5)
        do {
            try capture.start()
            listeningSince = .now
            startCloseTimer()
            // Warm up the on-device speech model so the first transcription is fast.
            Task { try? await transcriber.prepare() }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func stopRecording() {
        userAction = true
        capture.stop()
        listeningSince = nil
        closeTimer?.invalidate()
        closeCurrentConversation()
        Task { await processIfAllowed() }
    }

    private func handle(_ state: AudioCaptureEngine.State) {
        let wasListening = isRecording && captureState != .interrupted
        captureState = state
        if state == .interrupted { notifyPaused() }

        let listening = state == .listening || state == .capturingSpeech
        if listening != wasListening || state == .interrupted {
            batteryLogger.listeningChanged(listening, userInitiated: userAction)
        }
        if state != .capturingSpeech { userAction = false }
    }

    // MARK: Segment → conversation assignment

    private func enqueue(_ segment: CapturedSegment) {
        let conversation: Conversation
        if let current = currentConversation,
           segment.startedAt.timeIntervalSince(current.endedAt) < conversationGap {
            conversation = current
        } else {
            closeCurrentConversation()
            conversation = Conversation(startedAt: segment.startedAt)
            context.insert(conversation)
            currentConversation = conversation
            tagLocation(of: conversation)
        }
        conversation.endedAt = segment.endedAt
        conversation.status = .pending
        conversation.audioClips.append(AudioClipRef(fileName: segment.fileURL.lastPathComponent,
                                                    startedAt: segment.startedAt,
                                                    endedAt: segment.endedAt))

        context.insert(PendingAudio(fileName: segment.fileURL.lastPathComponent,
                                    startedAt: segment.startedAt,
                                    endedAt: segment.endedAt,
                                    conversationID: conversation.id))
        try? context.save()
        refreshPendingCount()

        Task { await processIfAllowed() }
    }

    private func startCloseTimer() {
        closeTimer?.invalidate()
        closeTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let current = self.currentConversation else { return }
                if Date.now.timeIntervalSince(current.endedAt) > self.conversationGap {
                    self.closeCurrentConversation()
                    await self.processIfAllowed()
                }
            }
        }
    }

    private func closeCurrentConversation() {
        currentConversation = nil
    }

    // MARK: Location

    private func tagLocation(of conversation: Conversation) {
        guard location.isEnabled else { return }
        Task {
            guard let fix = await location.currentFix() else { return }
            conversation.latitude = fix.latitude
            conversation.longitude = fix.longitude
            conversation.placeName = await location.placeName(for: fix)
            try? context.save()
        }
    }

    // MARK: Processing

    /// Live mode: process now. Battery saver: only while charging (else schedule a BG task).
    func processIfAllowed() async {
        let battery = UIDevice.current.batteryState
        let charging = battery == .charging || battery == .full
        let hot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        if hot || (mode == .batterySaver && !charging) {
            scheduleBackgroundProcessing()
            return
        }
        await processAll()
    }

    /// Transcribe queued audio, then summarise + index conversations that have closed.
    func processAll() async {
        guard !isProcessing else { return }
        isProcessing = true
        defer { isProcessing = false; refreshPendingCount() }

        do {
            try await transcribePending()
            try await summarizeClosedConversations()
        } catch is CancellationError {
            log.info("Processing cancelled")
        } catch {
            lastError = error.localizedDescription
            log.error("Processing failed: \(error.localizedDescription)")
        }
    }

    private func transcribePending() async throws {
        let queue = try context.fetch(FetchDescriptor<PendingAudio>(sortBy: [SortDescriptor(\.startedAt)]))
        for item in queue {
            try Task.checkCancellation()
            let url = Storage.audioDirectory.appending(path: item.fileName)
            let conversationID = item.conversationID
            guard let conversation = try context.fetch(
                FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == conversationID })).first
            else { context.delete(item); continue }

            do {
                let lines = try await transcriber.transcribe(fileURL: url)
                for line in lines {
                    let segment = TranscriptSegment(startedAt: item.startedAt.addingTimeInterval(line.start),
                                                    endedAt: item.startedAt.addingTimeInterval(line.end),
                                                    text: line.text)
                    segment.conversation = conversation
                    context.insert(segment)
                }
                // Audio is kept until the conversation is diarized, then deleted (unless the user opts in).
                context.delete(item)
                if conversation !== currentConversation { conversation.status = .transcribed }
            } catch {
                item.attempts += 1
                if item.attempts >= 3 { context.delete(item); conversation.status = .failed }
                throw error
            }
            try context.save()
        }
    }

    private func summarizeClosedConversations() async throws {
        let transcribed = ConversationStatus.transcribed.rawValue
        let ready = try context.fetch(FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.statusRaw == transcribed }))

        for conversation in ready where conversation !== currentConversation {
            try Task.checkCancellation()
            guard conversation.plainTranscript.split(separator: " ").count >= 8 else {
                // Too short to be meaningful ("ok", "thanks"): drop it to keep the timeline clean.
                deleteAudio(of: conversation)
                context.delete(conversation); continue
            }

            await labelSpeakers(in: conversation)
            if !keepAudio { deleteAudio(of: conversation) }
            try await summarize(conversation)
            try context.save()
        }
    }

    /// Re-run after the user renames speakers, so action items use real names.
    func resummarize(_ conversation: Conversation) async {
        do { try await summarize(conversation); try context.save() }
        catch { lastError = error.localizedDescription }
    }

    private func summarize(_ conversation: Conversation) async throws {
        if Summarizer.isAvailable {
            let digest = try await summarizer.digest(for: conversation.labeledTranscript)
            conversation.title = digest.title
            conversation.summary = digest.summary
            conversation.keyPoints = digest.keyPoints
            conversation.actionItems = digest.actionItems.map { ActionItem(owner: $0.owner, task: $0.task) }
            conversation.topics = digest.topics
        } else {
            conversation.title = String(conversation.plainTranscript.prefix(40)) + "…"
        }
        index(conversation)
        conversation.status = .summarized
    }

    // MARK: Speaker diarization

    /// Runs on the whole conversation so "Speaker 2" means the same person throughout.
    private func labelSpeakers(in conversation: Conversation) async {
        do {
            let (samples, offsets) = try Diarization.loadSamples(clips: conversation.audioClips)
            // Prototype guard: ~1 h of 16 kHz audio ≈ 230 MB in memory. Production streams
            // long sessions through FluidAudio's online (LS-EEND) diarizer instead.
            guard !samples.isEmpty, samples.count < 16_000 * 3_600 else { return }
            let turns = try await diarizer.diarize(samples: samples)
            guard !turns.isEmpty else { return }

            for segment in conversation.segments {
                guard let clip = conversation.audioClips.first(where: {
                    segment.startedAt >= $0.startedAt.addingTimeInterval(-0.5) && segment.startedAt <= $0.endedAt
                }), let offset = offsets[clip.fileName] else { continue }
                let start = offset + segment.startedAt.timeIntervalSince(clip.startedAt)
                let end = offset + segment.endedAt.timeIntervalSince(clip.startedAt)
                segment.speakerKey = Diarization.speaker(for: start, end, in: turns)
            }
        } catch {
            log.error("Diarization failed: \(error.localizedDescription)")   // keep going without labels
        }
    }

    private func deleteAudio(of conversation: Conversation) {
        for clip in conversation.audioClips {
            try? FileManager.default.removeItem(at: Storage.audioDirectory.appending(path: clip.fileName))
        }
        conversation.audioClips = []
    }

    private func index(_ conversation: Conversation) {
        conversation.chunks.forEach { context.delete($0) }
        for chunk in Chunker.chunks(from: conversation.orderedSegments, speakerName: conversation.speakerName(for:)) {
            guard let vector = embedder.embed(chunk.text) else { continue }
            let memory = MemoryChunk(startedAt: chunk.start, text: chunk.text,
                                     embedding: vector, embeddingModel: embedder.modelID)
            memory.conversation = conversation
            context.insert(memory)
        }
    }

    private func refreshPendingCount() {
        pendingCount = (try? context.fetchCount(FetchDescriptor<PendingAudio>())) ?? 0
    }

    // MARK: Background processing (Battery saver)

    func scheduleBackgroundProcessing() {
        let request = BGProcessingTaskRequest(identifier: Self.processingTaskID)
        request.requiresExternalPower = true       // only while charging
        request.requiresNetworkConnectivity = false // everything is on device
        do { try BGTaskScheduler.shared.submit(request) }
        catch { log.debug("BG submit skipped: \(error.localizedDescription)") }
    }

    func handleBackgroundTask(_ task: BGProcessingTask) {
        let work = Task { @MainActor in
            await processAll()
            task.setTaskCompleted(success: !Task.isCancelled)
        }
        task.expirationHandler = { work.cancel() }
    }

    // MARK: Retention

    func purge(olderThanDays days: Int) {
        guard days > 0, let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: .now) else { return }
        let old = (try? context.fetch(FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.endedAt < cutoff }))) ?? []
        old.forEach { context.delete($0) }   // per-object delete so cascade rules apply
        try? context.save()
    }

    func deleteEverything() {
        stopRecording()
        ((try? context.fetch(FetchDescriptor<Conversation>())) ?? []).forEach { context.delete($0) }
        ((try? context.fetch(FetchDescriptor<PendingAudio>())) ?? []).forEach { context.delete($0) }
        try? context.save()
        try? FileManager.default.removeItem(at: Storage.audioDirectory)
        refreshPendingCount()
    }

    // MARK: Notifications

    private func notifyPaused() {
        let content = UNMutableNotificationContent()
        content.title = "Listening paused"
        content.body = "Another app or a call is using the microphone. Tap to resume."
        content.interruptionLevel = .timeSensitive
        let request = UNNotificationRequest(identifier: "paused", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
