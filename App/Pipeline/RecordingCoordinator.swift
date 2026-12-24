import BackgroundTasks
import Foundation
import Observation
import OpenMicCore
import SwiftData
import WidgetKit

/// What the UI shows about the microphone.
enum ListeningStatus: Equatable {
    case idle, listening, capturingSpeech, recovering, interrupted
    case paused(ListeningSupervisor.PauseReason)
}

/// App-level façade the views talk to. It wires `ListeningController` (mic
/// lifecycle and recovery) to `ConversationProcessor` (transcribe → speakers →
/// summarize → index) and owns the long-lived services. Build it with
/// `AppServices.live(...)` in the app and `AppServices.preview` in previews/tests.
@MainActor
@Observable
final class RecordingCoordinator {
    static let processingTaskID = "app.openmic.process"

    let listening: ListeningController
    let processor: ConversationProcessor
    let batteryLogger: BatteryTestLogger
    let location: LocationService
    let places: PlaceStore
    /// People you can assign to-dos to (Add Person).
    let people: PeopleStore
    let route = AudioRouteMonitor()
    private let liveActivity = LiveActivityManager()
    let watchLink = PhoneWatchLink()
    private let voiceProfiles: VoiceProfileStoring = FileVoiceProfileStore()
    /// The enrolled "Me" voice, or nil before setup.
    private(set) var ownerVoice: VoiceProfile?
    /// People the user chose to remember, with their consent.
    private(set) var rememberedPeople: [KnownVoice] = []
    private let services: AppServices
    var settings: SettingsStore { services.settings }
    private var closeTimer: Timer?
    /// Summarizes a Watch backup-mic conversation once its clips stop arriving.
    @ObservationIgnored var watchFinishTask: Task<Void, Never>?
    /// App-open catch-up, held open with background time so iOS never suspends it mid-save.
    @ObservationIgnored private(set) lazy var catchUp: BackgroundSafeWork = {
        let work = BackgroundSafeWork(time: services.backgroundTime)
        work.onExpired = { [weak self] in self?.processor.save() }
        return work
    }()

    init(services: AppServices, context: ModelContext) {
        self.services = services
        self.location = services.locationService
        self.places = PlaceStore(defaults: services.settings.defaults)
        self.people = PeopleStore(defaults: services.settings.defaults)
        let calls = CallMonitor()
        self.listening = ListeningController(capture: services.capture,
                                             permissions: services.permissions,
                                             notifications: services.notifications,
                                             settings: services.settings,
                                             isOnCall: { calls.isOnCall })
        self.processor = ConversationProcessor(context: context, dependencies: .init(
            transcriber: services.transcriber,
            diarizer: services.diarizer,
            embedder: services.embedder,
            summarizer: services.summarizer,
            audioStore: services.audioStore,
            location: services.locationService,
            conditions: services.conditions,
            background: services.background,
            settings: services.settings,
            reminders: services.reminders,
            calendar: services.calendar,
            voiceProfiles: voiceProfiles,
            minutes: MinutesNotifier(),
            processingDone: ProcessingNotifier(),
            cleaner: FoundationModelsTranscriptCleaner(),
            speechCheck: SoundAnalysisSpeechCheck()))
        self.ownerVoice = voiceProfiles.load()
        self.rememberedPeople = voiceProfiles.loadPeople()
        self.batteryLogger = BatteryTestLogger(container: context.container)

        let location = services.locationService
        batteryLogger.locationStatus = {
            (location.isEnabled ? (location.canTagInBackground ? "Always" : "While Using") : "Off", location.fixCount)
        }
        listening.onSegment = { [weak self] segment in
            guard let self else { return }
            processor.enqueue(segment)
            Task { await self.processor.processIfAllowed() }
        }
        listening.onListeningChanged = { [weak self] isListening, userInitiated in
            guard let self else { return }
            batteryLogger.listeningChanged(isListening, userInitiated: userInitiated)
            recordListening(isListening)
            if isListening { startCloseTimer() } else { stopCloseTimer() }
            if !isListening, userInitiated {
                processor.closeConversationIfIdle(force: true)
                Task { await self.processor.processIfAllowed() }
            }
        }
        linkVoicesToPeople()
        listening.onStatusChanged = { [weak self] in self?.syncMicSurfaces() }
        listening.onHeartbeat = { [weak self] in self?.syncLiveActivity() }   // keeps the card's "Listening" confirmed
        route.onChange = { [weak self] in self?.listening.refreshActiveMic() }
        IntentBridge.setMic = { [weak self] title in
            guard let self, let choice = MicChoice.allCases.first(where: { $0.title == title }) else { return }
            switchMic(to: choice)
        }
        IntentBridge.setListening = { [weak self] on in
            guard let self else { return }
            if on { await listening.start() } else { listening.stop() }
        }
        observeMicRequests()
        listening.onGap = { [weak self] gap in
            guard let self else { return }
            processor.context.insert(ListeningGap(gap))
            try? processor.context.save()
        }
        services.notifications.registerCategories()
        watchLink.handle = { [weak self] command in
            guard let self else { return WatchReply(error: "OpenMic on iPhone isn't ready yet.") }
            return await handleWatch(command)
        }
        watchLink.onClip = { [weak self] clip, file in self?.receiveWatchClip(clip, file: file) }
        closeStaleListeningSpan()
        watchLink.activate()
    }

    // MARK: Microphone (listening bar, Live Activity, Control Center)

    var micChoice: MicChoice { listening.micChoice }
    /// What the bar shows: the mic actually in use.
    var activeMic: MicChoice { listening.activeMic }

    func switchMic(to choice: MicChoice) {
        listening.switchMic(to: choice)
    }

    private func syncMicSurfaces() {
        if SharedStore.micChoiceRaw != listening.micChoice.title {
            SharedStore.micChoiceRaw = listening.micChoice.title
            ControlCenter.shared.reloadControls(ofKind: "app.openmic.mic-control")
        }
        SharedStore.isListening = listening.isListening
        syncLiveActivity()
        publishToWatch()
    }

    /// The Lock Screen card follows the recorder's state, nothing else.
    private func syncLiveActivity() {
        liveActivity.sync(state: listening.state, listeningSince: listening.listeningSince,
                          mic: listening.activeMic.title, airPodsAvailable: route.headsetConnected)
    }

    /// The Control Center toggle can run outside the app; it writes the choice to
    /// the app group and pings us.
    private func observeMicRequests() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(center, observer, { _, observer, _, _, _ in
            guard let observer else { return }
            let coordinator = Unmanaged<RecordingCoordinator>.fromOpaque(observer).takeUnretainedValue()
            Task { @MainActor in
                if let choice = MicChoice.allCases.first(where: { $0.title == SharedStore.micChoiceRaw }),
                   choice != coordinator.micChoice {
                    coordinator.switchMic(to: choice)
                }
            }
        }, SharedStore.micRequestNotification as CFString, nil, .deliverImmediately)
    }

    // MARK: UI state

    var status: ListeningStatus {
        switch listening.state {
        case .idle: .idle
        case .listening: listening.isCapturingSpeech ? .capturingSpeech : .listening
        case .recovering: .recovering
        case .interrupted: .interrupted
        case .paused(let reason): .paused(reason)
        }
    }

    var isRecording: Bool { listening.wantsListening }
    var level: Float { listening.level }
    var listeningSince: Date? { listening.listeningSince }
    var isProcessing: Bool { processor.isProcessing }
    var pendingCount: Int { processor.pendingCount }
    var waitingConversations: Int { processor.waitingConversations }
    var failedCount: Int { processor.failedCount }
    var queue: ProcessingQueue { processor.queue }
    /// Opened from a "Minutes ready" notification: show the minutes (and the email sheet for Send).
    var minutesRequest: MinutesRequest?
    /// Opened from a "processing finished" notification: What's this? or Open Setting.
    var processingInfoRequest: ProcessingInfoRequest?
    /// Try Again on a failed conversation, then process (now, or while charging in Battery Saver).
    @discardableResult
    func retry(_ conversation: Conversation) -> Bool {
        guard processor.retry(conversation) else { return false }
        Task { await processor.processIfAllowed() }
        return true
    }
    /// Most recent user-facing problem, from either half of the pipeline.
    var currentError: OpenMicError? { listening.lastError ?? processor.lastError }

    func dismissError() {
        listening.dismissError()
        processor.dismissError()
    }

    // MARK: Summaries waiting (Today banner A–D)

    var summaryBanner: SummaryBanner? {
        SummaryBanner.current(waiting: processor.summariesWaiting, lastError: processor.lastError,
                              retried: processor.summaryRetried, run: processor.summaryRun,
                              justFinished: processor.summariesJustFinished)
    }
    /// The conversation being summarized now, for its "Summarizing…" label (even with the banner hidden).
    var summarizingID: UUID? { processor.summaryRunProgress?.id }
    func summarizeWaitingNow() { Task { await processor.summarizeWaitingNow() } }
    func dismissSummaryBanner() {
        switch summaryBanner {
        case .summarizing: processor.hideSummaryRun()
        case .done: processor.clearSummariesDoneNote()
        case .waiting: processor.dismissError()
        case nil: break
        }
    }
    func clearSummariesDoneNote() { processor.clearSummariesDoneNote() }

    // MARK: Intents

    func toggleRecording() async { await listening.toggle() }
    func startRecording() async { await listening.start() }
    func stopRecording() { listening.stop() }
    func processAll() async { await processor.processAll() }
    func processIfAllowed() async { await processor.processIfAllowed() }
    func resummarize(_ conversation: Conversation) async { await processor.resummarize(conversation) }
    func editSegment(_ segment: TranscriptSegment, text: String) { processor.editSegment(segment, text: text) }
    func revertSegment(_ segment: TranscriptSegment) { processor.revertSegment(segment) }
    func reassignSpeaker(of segment: TranscriptSegment, to key: String) { processor.reassignSpeaker(of: segment, to: key) }
    func reassignSpeaker(of segments: [TranscriptSegment], to key: String) { processor.reassignSpeaker(of: segments, to: key) }
    @discardableResult
    func assignSpeaker(_ segments: [TranscriptSegment], toName name: String?, in conversation: Conversation) -> String {
        processor.assignSpeaker(segments, toName: name, in: conversation)
    }
    @discardableResult
    func findSpeakersAgain(in conversation: Conversation) async -> SpeakerIssue? {
        await processor.findSpeakersAgain(in: conversation)
    }
    func commitEdits(to conversation: Conversation) { processor.commitEdits(to: conversation) }

    // Re-transcribe (Settings › Transcripts and the conversation ••• menu)
    var retranscribing: ReprocessProgress? { processor.retranscribing }
    func retranscribeCandidates() -> [Conversation] { processor.retranscribeCandidates() }
    func retranscribeQueueCount() -> Int { processor.retranscribeQueueCount() }
    func requestRetranscribe(_ conversation: Conversation) { processor.requestRetranscribe(conversation) }
    @discardableResult
    func requestRetranscribeAll() -> Int { processor.requestRetranscribeAll() }
    func cancelRetranscribe(_ conversation: Conversation) { processor.cancelRetranscribe(conversation) }
    func cancelAllRetranscribes() { processor.cancelAllRetranscribes() }
    func undoRetranscribe(_ conversation: Conversation) async { await processor.undoRetranscribe(conversation) }
    /// Plugging in starts waiting Re-transcribes while the app is open.
    func chargerChanged() {
        guard services.conditions.isCharging else { return }
        // Also here, not only when new audio is processed: with listening off, the one-time
        // queue of older Whisper conversations never ran (Javier 2026-12-17, build 202612161556).
        processor.retimeWhisperConversationsOnce()
        if processor.summariesWaiting > 0 { Task { await processor.retryWaitingSummaries() } }   // "finishes them while charging"
        guard processor.retranscribeQueueCount() > 0 else { return }
        Task { await processor.runRetranscribeQueue() }
    }
    func speakerNamesChanged(in conversation: Conversation) { processor.speakerNamesChanged(in: conversation) }
    func updateTask(_ id: UUID, in conversation: Conversation, _ change: (inout TaskItem) -> Void) {
        processor.updateTask(id, in: conversation, change)
        publishToWatch()
    }
    func syncAllReminders() { processor.syncAllReminders() }
    var talkTimeLedger: TalkTimeLedger { services.settings.talkTimeLedger }

    /// Learned words plus people's names, to help dictation hear them.
    var vocabularyHints: [String] {
        let names = ((try? processor.context.fetch(FetchDescriptor<Conversation>())) ?? [])
            .flatMap { $0.speakerNames.values }
            .filter { $0 != "Me" }
        return Array(Set(services.settings.personalVocabulary.terms + names)).sorted().prefix(100).map { $0 }
    }

    /// Groups located conversations into Places and syncs their names.
    func refreshPlaces() {
        let located = (try? processor.context.fetch(FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.latitude != nil }))) ?? []
        places.refresh(located)
        try? processor.context.save()
    }

    /// Turns Reminders sync on (asking for access the first time) or off.
    /// Returns whether sync is on afterwards.
    func setRemindersSync(_ on: Bool) async -> Bool {
        let defaults = services.settings.defaults
        guard on else {
            defaults.set(false, forKey: SettingsKey.remindersSync)
            return false
        }
        guard let service = services.reminders as? RemindersSyncService, await service.requestAccess() else {
            defaults.set(false, forKey: SettingsKey.remindersSync)
            return false
        }
        defaults.set(true, forKey: SettingsKey.remindersSync)
        processor.syncAllReminders()
        return true
    }
    /// Turns calendar meeting detection on (asks for calendar access) or off.
    func setCalendarMeetings(_ on: Bool) async -> Bool {
        let defaults = services.settings.defaults
        guard on, let service = services.calendar as? CalendarService, await service.requestAccess() else {
            defaults.set(false, forKey: SettingsKey.calendarMeetings)
            return false
        }
        defaults.set(true, forKey: SettingsKey.calendarMeetings)
        return true
    }
    func olderSummaryCount() -> Int { processor.olderSummaryCount() }
    func accuracyRedoCount() -> Int { processor.accuracyRedoCount() }
    func redoAccuracy(progress: (ReprocessProgress) -> Void) async { await processor.redoAccuracy(progress: progress) }
    func updateOlderSummaries(progress: (Int, Int) -> Void) async { await processor.updateOlderSummaries(progress: progress) }
    /// The user picked a type from the badge: rewrite the summary in that format.
    func setKind(_ kind: ConversationKind, for conversation: Conversation) async {
        await processor.setKind(kind, for: conversation)
    }
    // Unscheduled meetings (Settings › Meetings)
    func meetingBackfillCount() -> Int { processor.meetingBackfillCount() }
    func findMeetingsInOlderConversations(progress: (Int, Int) -> Void) async {
        await processor.findMeetingsInOlderConversations(progress: progress)
        publishToWatch()
    }
    /// One-tap Split on a meeting band.
    func splitOutMeeting(_ span: MeetingSpan, from conversation: Conversation) async {
        await processor.splitOutMeeting(span, from: conversation)
        publishToWatch()
    }
    /// "Not a meeting".
    func dismissMeetings(in conversation: Conversation) async {
        await processor.dismissMeetings(in: conversation)
    }
    func purge(olderThanDays days: Int) { processor.purge(olderThanDays: days) }
    /// Call after "Use voice to learn who's speaking" or "Keep audio" changes.
    func expireLearningAudio() { processor.expireAudio() }
    func expireAudio() { processor.expireAudio() }

    /// A clip's file while it's still on this iPhone (for tap-to-play).
    func audioURL(for fileName: String) -> URL? {
        let url = services.audioStore.url(for: fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: "Not a to-do"

    /// Remembers a to-do the user rejected, so summaries skip similar ones.
    func learnNotATodo(_ text: String) { updateDismissed { $0.add(text) } }
    /// Undo of "Not a to-do".
    func forgetNotATodo(_ text: String) { updateDismissed { $0.remove(text) } }

    private func updateDismissed(_ change: (inout DismissedTasks) -> Void) {
        let defaults = services.settings.defaults
        var list = defaults.data(forKey: SettingsKey.dismissedTasks)
            .flatMap { try? JSONDecoder().decode(DismissedTasks.self, from: $0) } ?? DismissedTasks()
        change(&list)
        defaults.set(try? JSONEncoder().encode(list), forKey: SettingsKey.dismissedTasks)
    }

    func deleteEverything() {
        listening.stop()
        processor.deleteEverything()
        ownerVoice = nil
        rememberedPeople = []
        people.removeAll()
        services.settings.defaults.removeObject(forKey: SettingsKey.dismissedTasks)
    }

    // MARK: Your voice ("Me")

    /// Saves the owner's voice from the ~30 s setup recording.
    func enrollVoice(samples: [Float]) async throws {
        ownerVoice = try await processor.enrollOwnerVoice(samples: samples)
    }

    /// The user marked a speaker as "Me": learn from it while the audio still exists.
    func learnVoice(from conversation: Conversation, speakerKey: String) {
        Task {
            if await processor.learnOwnerVoice(from: conversation, speakerKey: speakerKey) {
                ownerVoice = voiceProfiles.load()
            }
        }
    }

    func refreshOwnerVoice() {
        ownerVoice = voiceProfiles.load()
        rememberedPeople = voiceProfiles.loadPeople()
    }

    /// Saves, once, on the person's profile that they agreed to be recognized (Harvey 2026-12-09).
    func recordConsent(for name: String) {
        people.recordVoiceConsent(name: name)
    }

    /// Whether consent is on file for this name (their profile or an older saved voice).
    func hasVoiceConsent(_ name: String) -> Bool {
        people.book.person(named: name)?.voiceConsentAt != nil
            || rememberedPeople.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Profiles hold consent: link voices saved before that to a person profile (once, at launch).
    func linkVoicesToPeople() {
        var voices = voiceProfiles.loadPeople()
        var changed = false
        for index in voices.indices where voices[index].personID == nil {
            guard let person = people.recordVoiceConsent(name: voices[index].name, at: voices[index].consentedAt) else { continue }
            voices[index].personID = person.id
            changed = true
        }
        if changed { try? voiceProfiles.savePeople(voices) }
        rememberedPeople = voices
    }

    /// Removing someone from People also deletes their voiceprint (no voice without a profile).
    func removePerson(_ person: Person) {
        let voices = voiceProfiles.loadPeople().filter {
            $0.personID == person.id || $0.name.caseInsensitiveCompare(person.name) == .orderedSame
        }
        voices.forEach { forgetPerson($0.id) }
        people.remove(person.id)
    }

    /// Remembers a person's voice. Only call after the user confirmed they agreed.
    func rememberVoice(of name: String, from conversation: Conversation, speakerKey: String) async
        -> ConversationProcessor.RememberResult {
        let result = await processor.rememberVoice(of: name, from: conversation, speakerKey: speakerKey)
        rememberedPeople = voiceProfiles.loadPeople()
        return result
    }

    /// After naming a speaker: lines with the same voice follow (see ConversationProcessor.relabelByVoice).
    func relabelByVoice(toward key: String, in conversation: Conversation) async -> [ConversationProcessor.Relabel] {
        await processor.relabelByVoice(toward: key, in: conversation)
    }

    func undoRelabel(_ changes: [ConversationProcessor.Relabel], in conversation: Conversation) {
        processor.undoRelabel(changes, in: conversation)
    }

    /// Learns the voice behind lines you labeled by hand (see ConversationProcessor.teachVoice).
    func teachVoice(of key: String, in conversation: Conversation) async -> ConversationProcessor.TeachResult {
        let result = await processor.teachVoice(of: key, in: conversation)
        ownerVoice = voiceProfiles.load()
        rememberedPeople = voiceProfiles.loadPeople()
        return result
    }

    func forgetPerson(_ id: UUID) {
        var voices = voiceProfiles.loadPeople()
        let gone = voices.first { $0.id == id }
        voices.removeAll { $0.id == id }
        try? voiceProfiles.savePeople(voices)
        rememberedPeople = voices
        // Forgetting a voice withdraws the consent on their profile too.
        if let gone, let person = gone.personID.flatMap({ id in people.book.people.first { $0.id == id } })
            ?? people.book.person(named: gone.name) {
            people.clearVoiceConsent(person.id)
        }
    }

    func deleteVoice() {
        voiceProfiles.delete()
        ownerVoice = nil
    }

    func makeRecallEngine() -> RecallEngine {
        RecallEngine(context: processor.context, embedder: services.embedder, answerer: services.answerer,
                     flags: services.settings.flagLedger.moments)
    }

    // MARK: Lifecycle

    /// Launch: resume listening if iOS closed the app while it was listening.
    /// Brings back conversations from a database that an earlier build set aside
    /// (see StoreRecovery). Runs before unclaimed audio is turned into conversations.
    func recoverSetAsideStores() async {
        let store = services.audioStore
        let result = await StoreRecovery.recoverIfNeeded(into: processor.context, defaults: services.settings.defaults) {
            FileManager.default.fileExists(atPath: store.url(for: $0).path)
        }
        if result.conversations > 0 { refreshPlaces() }
    }

    /// `isForeground` is asked after the wait: the app may have been opened meanwhile, and a
    /// stale "background" would leave listening paused on screen.
    func appLaunched(isForeground: () -> Bool) async {
        await processor.recoverInterruptedClips()      // before listening resumes
        listening.restore(isForeground: isForeground())
    }

    func sceneBecameActive() {
        listening.appBecameActive()
        processor.purge(olderThanDays: services.settings.retentionDays)
        processor.expireAudio()
        processor.pullReminderChanges()
        refreshPlaces()
        processor.seedTalkTimeIfNeeded()
        publishToWatch()
        processor.queueRetimesForCharging()
        let shouldProcess = processor.closeConversationIfIdle() || processor.pendingCount > 0
        catchUp.run("OpenMic catch-up") { [weak self] in
            guard let self else { return }
            await processor.upgradeLegacySummaries()      // once per launch, embeddings off the main thread
            if Task.isCancelled { return }
            if shouldProcess { await processor.processIfAllowed() }
            else { await processor.catchUpOlderConversations() }   // missing summaries, then "Meeting: …" by themselves
            if Task.isCancelled { return }
            chargerChanged()      // on the charger: carry on with waiting Re-transcribes after a relaunch
        }
    }

    /// The app left the screen. When it isn't listening iOS will suspend it soon, so stop
    /// catch-up after the item it is on (it keeps its background time until then).
    func sceneMovedToBackground() {
        guard !listening.isListening else { return }
        catchUp.cancelAll()
    }

    func handleBackgroundTask(_ task: BGProcessingTask) {
        let work = Task { @MainActor in
            processor.closeConversationIfIdle()
            await processor.processAll()
            await processor.waitForRetranscribes()
            task.setTaskCompleted(success: !Task.isCancelled)
        }
        // Called on a background queue: must not inherit main-actor isolation.
        task.expirationHandler = { @Sendable in work.cancel() }
    }

    // Closes a conversation after the silence gap while the app keeps listening.
    private func startCloseTimer() {
        guard closeTimer == nil else { return }
        closeTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.processor.closeConversationIfIdle() else { return }
                await self.processor.processIfAllowed()
            }
        }
    }

    private func stopCloseTimer() {
        closeTimer?.invalidate()
        closeTimer = nil
    }
}
