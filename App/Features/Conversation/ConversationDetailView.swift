import OpenMicCore
import SwiftData
import SwiftUI
import UIKit

/// One conversation: summary, key points, to-dos, then the transcript.
///
/// The transcript is the single source of truth. Every summary sentence, key point
/// and to-do links to the lines it came from: tap it to jump there, see the lines
/// highlighted, fix them inline, then "Back to summary".
struct ConversationDetailView: View {
    @Query(sort: \ListeningGap.startedAt) private var allGaps: [ListeningGap]
    @Bindable var conversation: Conversation
    /// Opened from the To-dos tab: jump to this to-do's source lines.
    var focusTaskID: UUID?
    @Environment(RecordingCoordinator.self) private var coordinator
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false
    @State private var renamingKey: String?
    @State private var voiceNotice: String?
    @AppStorage(SettingsKey.recognizeOthers) private var recognizeOthers = false
    /// Tap-to-play is off until the user keeps audio (Harvey 2026-12-08): with "Delete audio
    /// after: Right away" no Play option or hint shows, even while audio is held for voice learning.
    @AppStorage(SettingsKey.audioRetention) private var audioRetentionRaw = ""
    @AppStorage(SettingsKey.keepAudio) private var legacyKeepAudio = false
    @State private var isUpdating = false
    @State private var findingSpeakers = false
    /// Settings › Transcripts › Transcription engine (also used by Re-transcribe).
    @AppStorage(SettingsKey.transcriptionEngine) private var engineSetting: TranscriptionEngine = .default
    @State private var undoingRetranscribe = false
    /// Learning notices already shown on this screen (so tagging isn't interrupted twice).
    @State private var teachNotices: Set<String> = []
    @State private var offeringRemember = false

    // Source links
    @State private var highlighted: Set<UUID> = []
    @State private var returnAnchor: UUID?

    // Edit sheets
    @State private var editingSegment: TranscriptSegment?
    /// Tapped sentence in Paragraphs view: stays highlighted with its buttons at the thumb.
    @State private var selectedSegment: TranscriptSegment?
    /// Where the sentence was tapped (window coordinates), so the buttons open right there.
    @State private var sentenceTap: CGPoint?
    /// New on every sentence tap, so tapping the same sentence again re-opens its buttons.
    @State private var sentenceToken = UUID()
    /// Tap-to-play: plays the audio behind lines and follows along.
    @State private var player = TranscriptPlayer()
    @AppStorage(SettingsKey.transcriptStyle) private var transcriptStyle: TranscriptStyle = .paragraphs
    @State private var editingTask: TaskItem?
    @State private var editingKeyPoint: SourcedText?
    @State private var editingSummary = false
    @State private var emailingMinutes = false
    /// Meeting row tapped: why, Split, Not a meeting.
    @State private var meetingDetails: MeetingSpan?

    // To-dos
    @State private var completion = CompletionController()
    @State private var showCompleted = false

    // Flag this moment (from the Watch)
    @State private var flags: [FlaggedMoment] = []

    private static let summaryAnchor = UUID()
    /// The transcript's order, speakers, pauses and paragraphs. Rebuilt only when a line is
    /// added, removed, moved or changes speaker, not on every tap or highlight. (Rebuilding it
    /// on each screen update re-read all ~1,400 lines of a 1-hour conversation per tap.)
    @State private var cache = TranscriptCache()
    private var transcript: TranscriptSnapshot { cache.transcript }

    var body: some View {
        if conversation.isGone {
            ContentUnavailableView("Conversation Removed", systemImage: "bubble.left.and.exclamationmark.bubble.right",
                                   description: Text("It was too short to keep, or it was deleted."))
        } else {
            detail
        }
    }

    private var detail: some View {
        cache.refresh(conversation: conversation, gaps: allGaps)
        return ScrollViewReader { proxy in
            List {
                headerSection
                outcomesSection(proxy)
                if conversation.needsSummaryUpdate { updateBanner }
                peopleSection
                keyPointsSection(proxy)
                flagSuggestionsSection
                if !showsOutcomes { tasksSection(proxy) }
                transcriptSection
            }
            .onAppear(perform: loadFlags)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == SourceLink.scheme, let id = SourceLink.id(from: url),
                      let item = (conversation.summaryItems + conversation.noteItems).first(where: { $0.id == id })
                else { return .systemAction }
                jump(to: item.sourceIDs, from: Self.summaryAnchor, proxy: proxy)
                return .handled
            })
            .task {
                guard let focusTaskID, let item = conversation.taskItems.first(where: { $0.id == focusTaskID }) else { return }
                try? await Task.sleep(for: .milliseconds(350))      // let the list lay out first
                jump(to: item.sourceIDs, from: item.id, proxy: proxy)
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 8) {
                    // One floating control at a time so they don't cover the transcript.
                    if let undo = completion.undo {
                        UndoToast(item: undo) { completion.performUndo() }
                            .padding(.bottom, 12)
                    } else if player.isActive {
                        PlayerBar(player: player)
                            .padding(.horizontal, 12)
                            .padding(.bottom, 8)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else {
                        backButton(proxy)
                    }
                }
                .animation(.snappy, value: player.isActive)
            }
            .onChange(of: player.current?.id) { _, id in
                guard let id else { return }
                withAnimation(.snappy) { proxy.scrollTo(scrollTarget(for: id), anchor: .center) }
            }
            .overlay {
                SentenceActionsOverlay(request: sentenceRequest) {
                    withAnimation(.snappy) { selectedSegment = nil }
                }
            }
            .onDisappear { player.stop() }
        }
        .navigationTitle(conversation.title)
        .navigationBarTitleDisplayMode(.inline)
        .emailMinutes(conversation, isPresented: $emailingMinutes)
        .sheet(item: $meetingDetails) { span in
            MeetingDetailsSheet(span: span,
                                canSplit: conversation.meetingBands.contains(span) && !conversation.isArchived,
                                onSplit: { splitOut(span) },
                                onNotMeeting: { notAMeeting() })
        }
        .toolbar {
            if conversation.kind == .meeting, !conversation.summary.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Email Minutes", systemImage: "envelope") { emailingMinutes = true }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: shareText) { Image(systemName: "square.and.arrow.up") }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") {
                    Button("Update Summary", systemImage: "arrow.triangle.2.circlepath") { updateSummary() }
                        .disabled(isUpdating || !canUpdateSummary)
                    retranscribeMenuItems
                    Divider()
                    Button("Copy Audio Timing", systemImage: "waveform.badge.magnifyingglass") { copyAudioTiming() }
                    Divider()
                    Button("Delete Conversation", systemImage: "trash", role: .destructive) { confirmDelete = true }
                }
            }
        }
        .onAppear {
            if conversation.status == .summarized { conversation.backfillSourcedItems() }
        }
        .sheet(item: $editingSegment) { segment in
            SegmentEditSheet(segment: segment, speaker: segment.speakerKey.map(conversation.speakerName(for:))) { text in
                coordinator.editSegment(segment, text: text)
            } onRevert: {
                coordinator.revertSegment(segment)
            }
        }
        .sheet(item: $editingTask) { task in
            TaskEditSheet(task: task, owners: ownerChoices) { updated in
                replaceTask(updated)
            }
        }
        .sheet(item: $editingKeyPoint) { point in
            TextEditSheet(title: "Key point", text: point.text) { text in
                guard let index = conversation.keyPointItems.firstIndex(where: { $0.id == point.id }) else { return }
                conversation.keyPointItems[index].text = text
                conversation.keyPointItems[index].isUserEdited = true
                coordinator.commitEdits(to: conversation)
            }
        }
        .sheet(isPresented: $editingSummary) {
            SummaryEditSheet(items: conversation.summaryItems + conversation.noteItems) { items in
                conversation.summaryItems = items.filter { $0.section == nil }
                conversation.noteItems = items.filter { $0.section != nil }
                coordinator.commitEdits(to: conversation)
            }
        }
        .sheet(isPresented: Binding(get: { renamingKey != nil }, set: { if !$0 { renamingKey = nil; offeringRemember = false } })) {
            if let key = renamingKey {
                SpeakerNameSheet(initialName: conversation.speakerNames[key] ?? "",
                                 suggestion: conversation.speakerNames[key] == nil ? conversation.speakerSuggestions[key] : nil,
                                 canRemember: recognizeOthers,
                                 hasAudio: !conversation.audioClips.isEmpty,
                                 remembered: coordinator.rememberedPeople.map(\.name)
                                     + coordinator.people.book.consented.map(\.name),
                                 consentOnly: coordinator.people.book.consented.map(\.name).filter { name in
                                     !coordinator.rememberedPeople.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
                                 },
                                 people: coordinator.people.people,
                                 offerRemember: offeringRemember) { name, remember in
                    saveName(name, remember: remember)
                }
            }
        }
        .alert(voiceNotice ?? "", isPresented: Binding(get: { voiceNotice != nil }, set: { if !$0 { voiceNotice = nil } })) {
            Button("OK", role: .cancel) { voiceNotice = nil }
        }
        .confirmationDialog("Delete this conversation?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                context.delete(conversation)
                dismiss()
            }
        } message: {
            Text("The transcript and summary will be permanently removed from this iPhone.")
        }
    }

    // MARK: Sections

    private var headerSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                retranscribeStatus
                if let kind = conversation.kind {
                    ConversationKindBadge(kind: kind, reason: conversation.kindReason, isUpdating: isUpdating) { newKind in
                        isUpdating = true
                        Task {
                            await coordinator.setKind(newKind, for: conversation)
                            isUpdating = false
                        }
                    }
                    .padding(.bottom, 4)
                }
                if let meeting = conversation.detectedMeeting {
                    MeetingTimesRow(span: meeting, isBand: false) { meetingDetails = meeting }
                }
                ForEach(conversation.meetingBands) { band in
                    MeetingTimesRow(span: band, isBand: true) { meetingDetails = band }
                }
                if conversation.kind != .meeting {
                    Text(conversation.startedAt.formatted(date: .abbreviated, time: .shortened)
                         + " · " + conversation.duration.compactDuration)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if let place = conversation.placeName {
                        Label(place, systemImage: "mappin.and.ellipse")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                switch conversation.kind {
                case .meeting:
                    if let sent = conversation.minutesSentAt {
                        Label("Minutes emailed · \(sent.formatted(date: .abbreviated, time: .shortened))", systemImage: "envelope.badge")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    MeetingMinutesView(conversation: conversation)
                case .everyday:
                    GistView(conversation: conversation, showsFollowUps: !showsOutcomes)
                case nil:
                    if !conversation.summaryItems.isEmpty {
                        SummaryBlocksView(items: conversation.summaryItems)
                    } else if !conversation.summary.isEmpty {
                        Text(conversation.summary).font(.body)
                    }
                }
                if !conversation.topics.isEmpty {
                    HStack { ForEach(conversation.topics, id: \.self) { TopicChip(text: $0) } }
                }
            }
            .padding(.vertical, 4)
            .id(Self.summaryAnchor)
            .contextMenu {
                if !conversation.summaryItems.isEmpty {
                    Button("Edit summary", systemImage: "pencil") { editingSummary = true }
                }
                if canUpdateSummary {
                    Button("Update summary", systemImage: "arrow.triangle.2.circlepath") { updateSummary() }
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if conversation.summaryCheckedAt != nil {
                    Label(conversation.summaryCorrections == 0
                          ? "Checked against transcript"
                          : "Checked against transcript · \(conversation.summaryCorrections) \(conversation.summaryCorrections == 1 ? "sentence" : "sentences") fixed",
                          systemImage: "checkmark")
                        .foregroundStyle(.green)
                }
                if conversation.summaryItems.contains(where: { !$0.sourceIDs.isEmpty }) {
                    Text("Tap a sentence to see where it was said. Touch and hold to edit or pin.")
                }
            }
        }
    }

    private var updateBanner: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.title3)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Transcript changed").font(.subheadline.weight(.semibold))
                    Text("Your pins, edits and checked-off to-dos are kept.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button(isUpdating ? "Updating…" : "Update summary") {
                    isUpdating = true
                    Task {
                        await coordinator.resummarize(conversation)
                        isUpdating = false
                    }
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
                .disabled(isUpdating)
            }
        }
    }

    /// Why there are no speaker labels, if there aren't any.
    private var speakerIssue: SpeakerIssue? {
        SpeakerIssue.resolve(stored: conversation.speakerIssue, hasSpeakers: !transcript.speakerKeys.isEmpty,
                             hasAudio: !conversation.audioClips.isEmpty)
    }

    @ViewBuilder private var peopleSection: some View {
        if !transcript.speakerKeys.isEmpty {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(transcript.speakerKeys, id: \.self) { key in
                            Button {
                                renamingKey = key
                            } label: {
                                Label(conversation.displayName(for: key), systemImage: SpeakerStyle.symbol(for: conversation.speakerName(for: key)))
                            }
                            .buttonStyle(.glass)
                            .tint(SpeakerStyle.color(for: key))
                        }
                    }
                }
            } header: {
                Text("People")
            } footer: {
                Text("Tap a speaker to name them. OpenMic only remembers someone's voice when you confirm they agreed.")
            }
        } else if !transcript.segments.isEmpty, !conversation.isArchived, [.summarized, .failed].contains(conversation.status),
                  let issue = speakerIssue {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label(issue.title, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                    Text(issue.detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if issue.canRetry {
                        Button(findingSpeakers ? "Finding Speakers…" : "Find Speakers Again") { findSpeakersAgain() }
                            .buttonStyle(.glass)
                            .disabled(findingSpeakers)
                            .padding(.top, 2)
                    }
                }
                .padding(.vertical, 2)
            } header: {
                Text("People")
            }
        }
    }

    private func findSpeakersAgain() {
        findingSpeakers = true
        Task {
            let left = await coordinator.findSpeakersAgain(in: conversation)
            findingSpeakers = false
            if let left { voiceNotice = left.detail }
        }
    }

    @ViewBuilder private func keyPointsSection(_ proxy: ScrollViewProxy) -> some View {
        // Minutes and the Gist already show decisions / things worth remembering,
        // so they skip the generated key points; Watch flags always show.
        let showKeyPoints = !conversation.keyPointItems.isEmpty && conversation.kind == nil
        if showKeyPoints || !flagDigests.isEmpty {
            Section("Key points") {
                ForEach(flagDigests) { digest in
                    Button {
                        jump(to: digest.lineIDs, from: digest.id, proxy: proxy)
                    } label: {
                        HStack(alignment: .firstTextBaseline) {
                            Label {
                                Text(digest.excerpt).foregroundStyle(.primary)
                            } icon: {
                                Image(systemName: "flag.fill").foregroundStyle(.yellow)
                            }
                            Spacer(minLength: 4)
                            SourceChevron()
                        }
                    }
                    .id(digest.id)
                    .listRowBackground(Color.yellow.opacity(0.14))
                    .accessibilityLabel("Flagged: \(digest.excerpt)")
                    .swipeActions(edge: .trailing) {
                        Button("Remove Flag", systemImage: "flag.slash", role: .destructive) { removeFlag(digest.moment) }
                    }
                    .contextMenu {
                        Button("Remove Flag", systemImage: "flag.slash", role: .destructive) { removeFlag(digest.moment) }
                    }
                }
                ForEach(showKeyPoints ? conversation.keyPointItems : []) { point in
                    Button {
                        jump(to: point.sourceIDs, from: point.id, proxy: proxy)
                    } label: {
                        HStack(alignment: .firstTextBaseline) {
                            Label(point.text, systemImage: point.isPinned ? "pin.fill" : "sparkle")
                                .foregroundStyle(.primary)
                            Spacer(minLength: 4)
                            if !point.sourceIDs.isEmpty { SourceChevron() }
                        }
                    }
                    .id(point.id)
                    .contextMenu {
                        Button("Edit", systemImage: "pencil") { editingKeyPoint = point }
                        Button(point.isPinned ? "Unpin" : "Pin", systemImage: point.isPinned ? "pin.slash" : "pin") {
                            togglePin(point.id)
                        }
                    }
                }
            }
        }
    }

    /// "Suggested from your flag": one to-do per flag that has none yet.
    @ViewBuilder private var flagSuggestionsSection: some View {
        let suggestions = flagDigests.filter { digest in
            !conversation.taskItems.contains { !Set($0.sourceIDs).isDisjoint(with: digest.lineIDs) }
        }
        if !suggestions.isEmpty {
            Section("Suggested from your flag") {
                ForEach(suggestions) { digest in
                    HStack {
                        Image(systemName: "circle").foregroundStyle(.secondary)
                        Text(digest.suggestedTask)
                        Spacer(minLength: 8)
                        Button("Add") { addTask(from: digest) }
                            .buttonStyle(.borderless)
                            .fontWeight(.semibold)
                            .accessibilityLabel("Add to-do: \(digest.suggestedTask)")
                    }
                }
            }
        }
    }

    private var flagDigests: [FlagDigest<UUID>] {
        guard !flags.isEmpty else { return [] }
        return FlagDigest.make(moments: flags, lines: transcript.segments.map {
            FlagLine(id: $0.id, start: $0.startedAt, end: $0.endedAt, text: $0.text,
                     speaker: $0.speakerKey.map(conversation.speakerName(for:)) ?? "Someone")
        })
    }

    private func loadFlags() {
        flags = coordinator.flags(in: conversation)
    }

    private func removeFlag(_ moment: FlaggedMoment) {
        coordinator.removeFlag(moment.id)
        withAnimation { loadFlags() }
    }

    private func addTask(from digest: FlagDigest<UUID>) {
        withAnimation {
            conversation.taskItems.append(TaskItem(task: digest.suggestedTask, owner: "Me", sourceIDs: digest.lineIDs,
                                                   isUserEdited: true, tags: [.followUp]))
            coordinator.commitEdits(to: conversation)
            coordinator.publishToWatch()
        }
    }

    @ViewBuilder private func tasksSection(_ proxy: ScrollViewProxy) -> some View {
        let open = conversation.visibleTasks.filter { !$0.isDone || completion.pending.contains($0.id) }
        let done = conversation.visibleTasks.filter { $0.isDone }
        if !open.isEmpty || !done.isEmpty {
            Section(tasksTitle) {
                ForEach(open) { item in
                    taskRow(item, proxy: proxy)
                }
                if !done.isEmpty {
                    DisclosureGroup("Completed (\(done.count))", isExpanded: $showCompleted) {
                        ForEach(done) { item in
                            taskRow(item, proxy: proxy)
                        }
                    }
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Rewriting needs the transcript (archived conversations only keep the summary).
    private var canUpdateSummary: Bool { !conversation.isArchived && conversation.status == .summarized }

    /// Regenerates the summary in the current format. Pins, edits and to-do state are kept.
    // MARK: Re-transcribe (mockups 2 and 3, approved 2026-12-09)

    /// The engine a Re-transcribe would use now (Apple until Whisper is downloaded).
    private var retranscribeEngine: TranscriptionEngine {
        TranscriptionEngine.resolve(chosen: engineSetting, whisperReady: WhisperModelStore.shared.isReady)
    }

    private var isRetranscribingNow: Bool { coordinator.retranscribing?.id == conversation.id }

    @ViewBuilder private var retranscribeMenuItems: some View {
        if conversation.retranscribeRequestedAt != nil, !isRetranscribingNow {
            Button("Cancel Re-transcribe", systemImage: "xmark.circle") { coordinator.cancelRetranscribe(conversation) }
        } else if conversation.canRetranscribe {
            Button("Re-transcribe with \(retranscribeEngine.shortName)", systemImage: "waveform.badge.magnifyingglass") {
                coordinator.requestRetranscribe(conversation)
            }
            .disabled(isRetranscribingNow)
        }
        if conversation.previousTranscript != nil, !isRetranscribingNow {
            Button("Undo Re-transcribe", systemImage: "arrow.uturn.backward") { undoRetranscribe() }
                .disabled(undoingRetranscribe)
        }
    }

    /// Progress while it runs or waits for the charger; afterwards, which engine wrote it and Undo.
    @ViewBuilder private var retranscribeStatus: some View {
        if let running = coordinator.retranscribing, running.id == conversation.id {
            VStack(alignment: .leading, spacing: 6) {
                Text("Re-transcribing with \(retranscribeEngine.shortName)…").font(.subheadline.weight(.semibold))
                Text("\(running.detail) · \(Int(running.fraction * 100))%")
                    .font(.caption).foregroundStyle(.secondary)
                Text("The current transcript stays until it's finished").font(.caption2).foregroundStyle(.secondary)
                ProgressView(value: running.fraction)
            }
            .padding(.bottom, 4)
        } else if conversation.retranscribeRequestedAt != nil {
            VStack(alignment: .leading, spacing: 6) {
                Text("Re-transcribe with \(retranscribeEngine.shortName)").font(.subheadline.weight(.semibold))
                Text("Waiting in line · runs while charging").font(.caption).foregroundStyle(.secondary)
                Button("Cancel") { coordinator.cancelRetranscribe(conversation) }
                    .buttonStyle(.glass)
                    .font(.caption)
            }
            .padding(.bottom, 4)
        } else if conversation.previousTranscript != nil || conversation.transcriptionEngine == .whisper {
            HStack(spacing: 8) {
                Label(conversation.transcriptionEngine.shortName, systemImage: "checkmark")
                    .font(.caption)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.quaternary, in: .capsule)
                    .accessibilityLabel("Transcribed with \(conversation.transcriptionEngine.shortName)")
                if conversation.previousTranscript != nil {
                    Button(undoingRetranscribe ? "Undoing…" : "Undo") { undoRetranscribe() }
                        .font(.caption)
                        .buttonStyle(.borderless)
                        .disabled(undoingRetranscribe)
                }
            }
        }
    }

    private func undoRetranscribe() {
        undoingRetranscribe = true
        Task {
            await coordinator.undoRetranscribe(conversation)
            undoingRetranscribe = false
        }
    }

    private func updateSummary() {
        isUpdating = true
        Task {
            await coordinator.resummarize(conversation)
            isUpdating = false
        }
    }

    // MARK: Outcomes (decisions, action items, follow-ups)

    private var showsOutcomes: Bool {
        OutcomesCard.shows(kind: conversation.kind, tasks: conversation.visibleTasks,
                           decisions: conversation.notes(.decision).count, followUps: conversation.notes(.followUp).count)
    }

    /// Its own card above the discussion: always on meetings, on everyday chats only with a clear commitment.
    @ViewBuilder private func outcomesSection(_ proxy: ScrollViewProxy) -> some View {
        if showsOutcomes {
            let decisions = conversation.kind == .meeting ? conversation.notes(.decision) : []
            let followUps = conversation.notes(.followUp)
            let open = conversation.visibleTasks.filter { !$0.isDone || completion.pending.contains($0.id) }
            let done = conversation.visibleTasks.filter { $0.isDone }
            Section {
                if !decisions.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        OutcomesPartTitle(title: "Decisions", symbol: "checkmark.seal")
                        SourcedBullets(items: decisions)
                    }
                    .tint(.primary)
                }
                if !open.isEmpty || !done.isEmpty {
                    OutcomesPartTitle(title: tasksTitle, symbol: "checklist")
                    ForEach(open) { item in
                        taskRow(item, proxy: proxy)
                    }
                    if !done.isEmpty {
                        DisclosureGroup("Completed (\(done.count))", isExpanded: $showCompleted) {
                            ForEach(done) { item in
                                taskRow(item, proxy: proxy)
                            }
                        }
                        .foregroundStyle(.secondary)
                    }
                }
                if !followUps.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        OutcomesPartTitle(title: SummarySection.followUp.title, symbol: "arrow.uturn.forward")
                        SourcedBullets(items: followUps) { item in
                            item.date.map { "around " + $0.formatted(.dateTime.month(.abbreviated).day()) }
                        }
                    }
                    .tint(.primary)
                }
            } header: {
                Text("Outcomes")
            } footer: {
                if open.contains(where: \.needsReview) {
                    Text("Items marked Check wait in To-dos › Review until you keep or assign them.")
                }
            }
        }
    }

    private func splitOut(_ span: MeetingSpan) {
        isUpdating = true
        Task {
            await coordinator.splitOutMeeting(span, from: conversation)
            isUpdating = false
        }
    }

    private func notAMeeting() {
        isUpdating = true
        Task {
            await coordinator.dismissMeetings(in: conversation)
            isUpdating = false
        }
    }

    private var tasksTitle: String {
        switch conversation.kind {
        case .meeting: "Action items"
        case .everyday: "Promises"
        case nil: "To-dos"
        }
    }

    private func taskRow(_ item: TaskItem, proxy: ScrollViewProxy) -> some View {
        TaskRowView(item: item, isChecked: completion.isChecked(item)) {
            completion.toggle(item) { done in updateTask(item.id) { $0.isDone = done } }
        } onOpen: {
            jump(to: item.sourceIDs, from: item.id, proxy: proxy)
        }
        .id(item.id)
        .swipeActions(edge: .trailing) {
            Button("Delete", systemImage: "trash", role: .destructive) { deleteTask(item) }
            Button("Edit", systemImage: "pencil") { editingTask = item }
        }
        .contextMenu {
            Button("Edit", systemImage: "pencil") { editingTask = item }
            Button("Delete", systemImage: "trash", role: .destructive) { deleteTask(item) }
        }
    }

    @ViewBuilder private func backButton(_ proxy: ScrollViewProxy) -> some View {
        if let anchor = returnAnchor {
            Button {
                withAnimation { proxy.scrollTo(anchor, anchor: .center) }
                withAnimation(.easeOut.delay(0.4)) { highlighted = []; returnAnchor = nil }
            } label: {
                Label("Back to summary", systemImage: "arrow.up")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// A listening pause that ended right before this line (within the conversation).
    private func gapBefore(_ segment: TranscriptSegment) -> ListeningGap? { transcript.gapBefore[segment.id] }

    private var transcriptSection: some View {
        Section {
            if transcript.segments.isEmpty {
                Text(conversation.isArchived
                     ? "The transcript was removed on your retention schedule. The summary, key points and to-dos are kept."
                     : "Transcript is being prepared on device.")
                    .foregroundStyle(.secondary)
            } else {
                Picker("Transcript view", selection: $transcriptStyle.animation()) {
                    ForEach(TranscriptStyle.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            if transcriptStyle == .paragraphs {
                paragraphRows
            } else {
                lineRows
            }
        } header: {
            Text("Transcript")
        } footer: {
            if !transcript.segments.isEmpty {
                Text(transcriptStyle == .paragraphs
                     ? (playEnabled
                        ? "Tap a sentence to play from there. Touch and hold it to edit, copy or change who said it. Tap a name to change the whole paragraph."
                        : "Touch and hold a sentence to edit, copy or change who said it. Tap a name to change the whole paragraph.")
                     : (playEnabled
                        ? "Tap a line to fix what was heard, or swipe right to play it. Tap a name to change who said it."
                        : "Tap a line to fix what was heard. Tap a name to change who said it."))
            }
        }
    }

    @ViewBuilder private var lineRows: some View {
        let digests = flagDigests
        let flagged = Set(digests.flatMap(\.lineIDs))
        ForEach(transcript.segments) { segment in
            if let gap = gapBefore(segment) {
                GapMarker(gap: gap.record, filledByWatch: segment.recordedOnWatch)
                    .listRowBackground(Color.clear)
            }
            if let digest = digests.first(where: { $0.lineIDs.first == segment.id }) {
                FlagMarker(moment: digest.moment)
                    .listRowBackground(Color.clear)
            }
            TranscriptRow(segment: segment,
                          conversation: conversation,
                          speakerKeys: transcript.speakerKeys,
                          isHighlighted: highlighted.contains(segment.id),
                          peopleNames: peopleNames,
                          onEdit: { editingSegment = segment },
                          onReassign: { reassign([segment], to: $0) },
                          onAssignName: { assign([segment], toName: $0) },
                          onRename: { renamingKey = $0 })
                .id(segment.id)
                .swipeActions(edge: .leading) {
                    if canPlay(segment) {
                        Button("Play", systemImage: "play.fill") { play(from: segment) }
                            .tint(.accentColor)
                    }
                }
                .listRowBackground(player.current?.id == segment.id ? Color.accentColor.opacity(0.15)
                                   : highlighted.contains(segment.id) ? Color.yellow.opacity(0.18)
                                   : flagged.contains(segment.id) ? Color.yellow.opacity(0.12) : nil)
        }
    }

    @ViewBuilder private var paragraphRows: some View {
        let byID = transcript.byID
        let digests = flagDigests
        let flagged = Set(digests.flatMap(\.lineIDs))
        ForEach(transcript.paragraphs) { paragraph in
            let members = paragraph.segmentIDs.compactMap { byID[$0] }
            if let first = members.first, let gap = gapBefore(first) {
                GapMarker(gap: gap.record, filledByWatch: first.recordedOnWatch)
                    .listRowBackground(Color.clear)
            }
            if let digest = digests.first(where: { digest in
                digest.lineIDs.first.map(paragraph.segmentIDs.contains) ?? false
            }) {
                FlagMarker(moment: digest.moment)
                    .listRowBackground(Color.clear)
            }
            TranscriptParagraphRow(paragraph: paragraph, segments: members, conversation: conversation,
                                   speakerKeys: transcript.speakerKeys,
                                   highlighted: highlighted, flagged: flagged, selected: player.current?.id ?? selectedSegment?.id,
                                   peopleNames: peopleNames,
                                   onReassign: { reassign(members, to: $0) },
                                   onAssignName: { assign(members, toName: $0) },
                                   onRename: { renamingKey = $0 },
                                   onTapSentence: { tapSentence($0, at: $1) },
                                   onHoldSentence: { showSentenceActions($0, at: $1) })
                .id(paragraph.id)
        }
    }

    /// Where to scroll for a segment: its paragraph in Paragraphs view, else the line itself.
    private func scrollTarget(for segmentID: UUID) -> UUID {
        guard transcriptStyle == .paragraphs else { return segmentID }
        return TranscriptParagraphs.paragraphID(containing: segmentID, in: transcript.paragraphs) ?? segmentID
    }

    // MARK: Tap-to-play

    private var playbackClips: [PlaybackPlan.Clip] {
        conversation.audioClips.map { .init(fileName: $0.fileName, startedAt: $0.startedAt, endedAt: $0.endedAt) }
    }

    /// Play shows only when this line's audio is still kept.
    /// True once the user keeps audio for 7 days or longer in Settings › Privacy.
    private var playEnabled: Bool {
        AudioRetention.stored(audioRetentionRaw.isEmpty ? nil : audioRetentionRaw,
                              legacyKeepAudio: legacyKeepAudio) != .rightAway
    }

    private func canPlay(_ segment: TranscriptSegment) -> Bool {
        playEnabled && !PlaybackPlan.pieces(from: segment.startedAt, to: segment.endedAt, clips: playbackClips).isEmpty
    }

    /// Plays from this line on; stops at the end of its paragraph unless Keep Playing is on.
    private func play(from segment: TranscriptSegment) {
        let segments = transcript.segments
        guard let start = segments.firstIndex(where: { $0.id == segment.id }) else { return }
        let clips = playbackClips
        let lines = segments[start...].map { seg in
            TranscriptPlayer.Line(id: seg.id,
                                  speaker: seg.speakerKey.map(conversation.speakerName(for:)) ?? "Unknown",
                                  startedAt: seg.startedAt,
                                  pieces: PlaybackPlan.pieces(from: seg.startedAt, to: seg.endedAt, clips: clips))
        }
        var paragraphEnd = 1
        if let pid = TranscriptParagraphs.paragraphID(containing: segment.id, in: transcript.paragraphs),
           let paragraph = transcript.paragraphs.first(where: { $0.id == pid }),
           let at = paragraph.segmentIDs.firstIndex(of: segment.id) {
            paragraphEnd = paragraph.segmentIDs.count - at
        }
        selectedSegment = nil
        player.play(lines, paragraphEnd: paragraphEnd,
                    audioURL: { coordinator.audioURL(for: $0) },
                    pauseListening: { coordinator.listening.suspendForDictation() },
                    resumeListening: { coordinator.listening.resumeAfterDictation() })
    }

    /// More › Copy Audio Timing: where each line sits against the saved clips, to send when
    /// a line won't play (Javier 2026-12-16).
    private func copyAudioTiming() {
        let clips = conversation.audioClips.map {
            AudioTimingReport.Clip(fileName: $0.fileName, startedAt: $0.startedAt, endedAt: $0.endedAt,
                                   url: coordinator.audioURL(for: $0.fileName))
        }
        let lines = transcript.segments.map { segment in
            AudioTimingReport.Line(startedAt: segment.startedAt, endedAt: segment.endedAt,
                                   speaker: segment.speakerKey.map(conversation.speakerName(for:)) ?? "Unknown",
                                   words: segment.text.split(separator: " ").prefix(5).joined(separator: " "))
        }
        let title = conversation.title
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let retention = AudioRetention.stored(audioRetentionRaw.isEmpty ? nil : audioRetentionRaw,
                                              legacyKeepAudio: legacyKeepAudio).title
        let engine = conversation.transcriptionEngineRaw ?? "?"
        Task {
            let report = await Task.detached(priority: .userInitiated) {
                AudioTimingReport.make(title: title, build: build, retention: retention, engine: engine,
                                       clips: clips, lines: lines)
            }.value
            UIPasteboard.general.string = report
        }
    }

    // MARK: Tapped sentence buttons

    /// Tap a sentence: it highlights and plays from there (Javier 2026-12-12).
    /// With no audio kept there is nothing to play, so the tap opens its buttons instead.
    private func tapSentence(_ id: UUID, at point: CGPoint) {
        guard let segment = transcript.segment(id) else { return }
        if canPlay(segment) {
            selectedSegment = nil
            play(from: segment)
        } else {
            showSentenceActions(id, at: point)
        }
    }

    /// Touch and hold a sentence: it highlights and Edit Line / Copy open at the thumb.
    private func showSentenceActions(_ id: UUID, at point: CGPoint) {
        guard let segment = transcript.segment(id) else { return }
        sentenceTap = point
        sentenceToken = UUID()
        withAnimation(.snappy) { selectedSegment = segment }
    }

    private var sentenceRequest: SentenceActionsRequest? {
        guard let segment = selectedSegment, let point = sentenceTap else { return nil }
        return SentenceActionsRequest(token: sentenceToken, point: point, actions: sentenceActions(for: segment))
    }

    /// Edit Line, Copy, then Revert (edited lines) and "Said by…". A tap already plays.
    private func sentenceActions(for segment: TranscriptSegment) -> [SentenceAction] {
        var actions: [SentenceAction] = []
        actions.append(SentenceAction(title: "Edit Line", systemImage: "pencil") { editingSegment = segment })
        actions.append(SentenceAction(title: "Copy", systemImage: "doc.on.doc") {
            UIPasteboard.general.string = segment.text
        })
        if segment.isEdited {
            actions.append(SentenceAction(title: segment.cleanedByOpenMic ? "Restore What Was Heard" : "Revert to What Was Heard") {
                coordinator.revertSegment(segment)
            })
        }
        actions.append(SentenceAction(title: "Said by…", systemImage: "person.2", children: saidBy(segment)))
        return actions
    }

    /// Who said one line (Javier 2026-12-13, option A). Always offered, even when OpenMic
    /// heard one voice or none: this conversation's other speakers, You, your People, Someone New.
    /// Giving a line to someone else splits its paragraph there and teaches that voice.
    private func saidBy(_ segment: TranscriptSegment) -> [SentenceAction] {
        let others = transcript.speakerKeys.filter { $0 != segment.speakerKey }
        let used = Set(transcript.speakerKeys.compactMap { conversation.speakerNames[$0]?.lowercased() })
        let names = ([TaskOwner.me] + peopleNames).filter { !used.contains($0.lowercased()) }
        func title(_ name: String) -> String { name == TaskOwner.me ? "You" : name }
        var items = others.map { key in
            SentenceAction(title: title(conversation.speakerName(for: key))) { giveLine(segment) { reassign([segment], to: key) } }
        }
        items += names.map { name in
            SentenceAction(title: title(name)) { giveLine(segment) { assign([segment], toName: name) } }
        }
        items.append(SentenceAction(title: "Someone New…", systemImage: "person.badge.plus") {
            giveLine(segment) { assign([segment], toName: nil) }
        })
        return items
    }

    /// Moves one line, then offers Undo (back to who OpenMic had, or Unknown).
    private func giveLine(_ segment: TranscriptSegment, _ change: () -> Void) {
        let before = ConversationProcessor.Relabel(lineID: segment.id, previousKey: segment.speakerKey)
        change()
        guard segment.speakerKey != before.previousKey, let key = segment.speakerKey else { return }
        let name = conversation.speakerName(for: key)
        withAnimation(.snappy) { highlighted.insert(segment.id) }
        completion.showUndo(message: "Line moved to \(name == TaskOwner.me ? "you" : name)", symbol: "person.2.fill") {
            coordinator.undoRelabel([before], in: conversation)
            withAnimation(.snappy) { highlighted.remove(segment.id) }
        }
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation(.smooth) { highlighted.remove(segment.id) }
        }
    }

    /// Your People, for "Who said this?" when a voice wasn't recognized.
    private var peopleNames: [String] { coordinator.people.people.map(\.name) }

    /// Gives lines to You, a person, or (nil) someone new, who is then named in "Who Is This?".
    private func assign(_ segments: [TranscriptSegment], toName name: String?) {
        let key = coordinator.assignSpeaker(segments, toName: name, in: conversation)
        if name == nil { renamingKey = key } else { teach(key) }
    }

    private func reassign(_ segments: [TranscriptSegment], to key: String) {
        coordinator.reassignSpeaker(of: segments, to: key)     // one change for the whole paragraph
        if conversation.speakerNames[key] != nil { teach(key) }
    }

    /// Tagging lines teaches that voice for next time (Harvey 2026-12-08).
    /// Someone new is asked about once, because their voice needs their consent.
    /// Audio is kept, but there isn't enough clear speech from this person yet.
    static func notEnoughVoice(_ name: String) -> String {
        name == TaskOwner.me
            ? "Not enough of your voice here yet to learn it. Tag a few more of your lines and OpenMic will try again."
            : "Not enough of \(name)'s voice here yet to learn it. Your OK is saved: name a few more of their lines, "
                + "here or in another conversation, and OpenMic will try again."
    }

    private func teach(_ key: String) {
        let name = conversation.speakerName(for: key)
        relabel(toward: key)
        Task {
            switch await coordinator.teachVoice(of: key, in: conversation) {
            case .learned:
                if teachNotices.insert("learned-\(name)").inserted {
                    voiceNotice = name == TaskOwner.me
                        ? "Got it. OpenMic will recognize your voice better from now on."
                        : "Got it. OpenMic will recognize \(name) better from now on."
                }
            case .needsConsent:
                if teachNotices.insert("consent-\(name)").inserted {
                    offeringRemember = true
                    renamingKey = key
                }
            case .recognitionOff:
                if teachNotices.insert("off").inserted {
                    voiceNotice = "To learn \(name)'s voice, turn on Settings › Other People › Recognize people I name."
                }
            case .noAudio:
                if teachNotices.insert("noAudio").inserted {
                    voiceNotice = "This conversation's audio is already deleted, so the voice wasn't learned. "
                        + "Turn on Settings › Learning Voices to keep audio for 24 hours."
                }
            case .notEnoughVoice:
                if teachNotices.insert("short-\(name)").inserted {
                    voiceNotice = Self.notEnoughVoice(name)
                }
            }
        }
    }

    /// The rest of the conversation follows a name by voice only: matching lines take it,
    /// flash briefly, and an Undo toast says how many (Harvey chose this 2026-12-09).
    private func relabel(toward key: String) {
        let name = conversation.speakerName(for: key)
        let shown = name == TaskOwner.me ? "you" : name
        Task {
            let changes = await coordinator.relabelByVoice(toward: key, in: conversation)
            guard !changes.isEmpty else { return }
            let ids = Set(changes.map(\.lineID))
            withAnimation(.snappy) { highlighted.formUnion(ids) }
            let count = changes.count == 1 ? "1 line" : "\(changes.count) lines"
            completion.showUndo(message: "Also labeled \(count) as \(shown) by voice", symbol: "person.wave.2.fill") {
                coordinator.undoRelabel(changes, in: conversation)
                withAnimation(.snappy) { highlighted.subtract(ids) }
            }
            try? await Task.sleep(for: .seconds(2))
            withAnimation(.smooth) { highlighted.subtract(ids) }
        }
    }

    // MARK: Actions

    private func jump(to sources: [UUID], from anchor: UUID, proxy: ScrollViewProxy) {
        guard let first = sources.first else { return }
        withAnimation(.snappy) {
            highlighted = Set(sources)
            returnAnchor = anchor
        }
        withAnimation(.smooth) { proxy.scrollTo(scrollTarget(for: first), anchor: .center) }
    }

    private func togglePin(_ id: UUID) {
        guard let index = conversation.keyPointItems.firstIndex(where: { $0.id == id }) else { return }
        conversation.keyPointItems[index].isPinned.toggle()
        coordinator.commitEdits(to: conversation)
    }

    private func updateTask(_ id: UUID, _ change: (inout TaskItem) -> Void) {
        coordinator.updateTask(id, in: conversation, change)
    }

    private func deleteTask(_ item: TaskItem) {
        withAnimation { updateTask(item.id) { $0.isDeleted = true } }
        completion.showUndo(message: "Deleted “\(item.task)”", symbol: "trash") { withAnimation { updateTask(item.id) { $0.isDeleted = false } } }
    }

    private func replaceTask(_ updated: TaskItem) {
        updateTask(updated.id) { $0 = updated }
    }

    /// People for the owner menu: your people plus names used in this conversation.
    private var ownerChoices: [String] { coordinator.people.ownerChoices(for: [conversation]) }

    /// - Parameter remember: the user checked "I confirm … agreed to be recognized".
    private func saveName(_ name: String, remember: Bool = false) {
        guard let key = renamingKey else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let oldName = conversation.speakerName(for: key)
        conversation.speakerNames[key] = trimmed.isEmpty ? nil : trimmed
        conversation.speakerSuggestions[key] = nil
        renamingKey = nil
        offeringRemember = false
        let isMe = trimmed.caseInsensitiveCompare("Me") == .orderedSame
        // Someone already remembered (consent on file) keeps improving when confirmed.
        let alreadyRemembered = coordinator.hasVoiceConsent(trimmed)
        if !trimmed.isEmpty, !isMe, remember || (recognizeOthers && alreadyRemembered) {
            if remember { coordinator.recordConsent(for: trimmed) }     // asked once per person, kept even if no voice yet
            Task {
                let result = await coordinator.rememberVoice(of: trimmed, from: conversation, speakerKey: key)
                switch result {
                case .remembered: voiceNotice = "OpenMic will recognize \(trimmed) from now on."
                case .updated: break
                case .noAudio where remember:
                    voiceNotice = "This conversation's audio is already deleted, so \(trimmed)'s voice wasn't learned yet. "
                        + "Your OK is saved: OpenMic will learn it when you name them in a newer conversation."
                case .notEnoughVoice where remember:
                    voiceNotice = Self.notEnoughVoice(trimmed)
                case .noAudio, .notEnoughVoice: break
                }
            }
        }
        // To-dos attributed to "Speaker 1" follow the new name (so naming yourself "Me" makes them yours).
        let newName = conversation.speakerName(for: key)
        if newName != oldName {
            conversation.taskItems = conversation.taskItems.map { item in
                var item = item
                if item.owner.caseInsensitiveCompare(oldName) == .orderedSame { item.owner = newName }
                return item
            }
            coordinator.commitEdits(to: conversation)
            coordinator.speakerNamesChanged(in: conversation)     // Ask searches by the new name
            // Marking yourself teaches OpenMic your voice (while this conversation's audio exists).
            if isMe { coordinator.learnVoice(from: conversation, speakerKey: key) }
            if !trimmed.isEmpty { relabel(toward: key) }     // same voice elsewhere follows the name
        }
        if !conversation.summary.isEmpty { conversation.needsSummaryUpdate = true }
    }

    private var shareText: String {
        var text = "\(conversation.title)\n\n\(SummaryLayout.shareText(for: conversation))\n"
        if conversation.kind == nil, !conversation.keyPoints.isEmpty {
            text += "\nKey points:\n" + conversation.keyPoints.map { "• \($0)" }.joined(separator: "\n")
        }
        if !conversation.actionItems.isEmpty {
            text += "\n\n\(tasksTitle):\n" + conversation.actionItems.map { "• \(TaskOwner.normalize($0.owner)): \($0.task)" }.joined(separator: "\n")
        }
        return text
    }
}

// MARK: - Rows

private struct SourceChevron: View {
    var body: some View {
        Image(systemName: "text.line.first.and.arrowtriangle.forward")
            .font(.caption)
            .foregroundStyle(.tertiary)
            .accessibilityLabel("Show in transcript")
    }
}

/// "Flagged on Watch · 11:42 AM" above the first line a flag covers.
private struct FlagMarker: View {
    let moment: FlaggedMoment

    var body: some View {
        Label("Flagged on Watch · \(moment.at.formatted(date: .omitted, time: .shortened))", systemImage: "flag.fill")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.yellow.mix(with: .primary, by: 0.35))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(.yellow.opacity(0.2), in: Capsule())
    }
}

/// Links each sentence in a paragraph to its segment (tap to edit it).
/// One speaker turn: name and start time once, then the segments as flowing sentences.
/// Each sentence stays its own segment: tap it to edit, re-attribute or copy; summary jumps
/// highlight just the source sentences.
private struct TranscriptParagraphRow: View {
    let paragraph: TranscriptParagraphs.Paragraph
    let segments: [TranscriptSegment]
    let conversation: Conversation
    let speakerKeys: [String]
    let highlighted: Set<UUID>
    let flagged: Set<UUID>
    let selected: UUID?
    let peopleNames: [String]
    let onReassign: (String) -> Void
    let onAssignName: (String?) -> Void
    let onRename: (String) -> Void
    /// Tap: play from this sentence. Hold: its Edit Line / Copy buttons. Points are window coordinates.
    let onTapSentence: (UUID, CGPoint) -> Void
    let onHoldSentence: (UUID, CGPoint) -> Void
    @State private var hits = SentenceHitMap()

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                speakerMenu
                Text(paragraph.startedAt, format: .dateTime.hour().minute().second())
                    .foregroundStyle(.secondary)
                if segments.contains(where: \.isUserEdited) {
                    Text("Edited").foregroundStyle(.secondary)
                } else if segments.contains(where: \.cleanedByOpenMic) {
                    Text("Cleaned up").foregroundStyle(.secondary)
                }
                if segments.contains(where: \.recordedOnWatch) { WatchSourceBadge() }
            }
            .font(.caption.monospacedDigit())
            text
                .textRenderer(SentenceHitRenderer(map: hits))
                .frame(maxWidth: .infinity, alignment: .leading)
                // The touch's window position is read when it happens. Tracking each row's frame
                // in @State redrew every visible paragraph on every scroll frame (slow scrolling).
                .sentenceGestures(hits: hits, onTap: onTapSentence, onHold: onHoldSentence)
                .accessibilityHint("Tap a sentence to play it. Touch and hold for Edit Line and Copy.")
        }
        .listRowBackground(segments.contains { highlighted.contains($0.id) } ? Color.yellow.opacity(0.08) : nil)
    }

    private var text: Text {
        var result = Text(verbatim: "")
        for (index, segment) in segments.enumerated() {
            var sentence = AttributedString(segment.text.trimmingCharacters(in: .whitespacesAndNewlines))
            if segment.id == selected {
                sentence.backgroundColor = Color.accentColor.opacity(0.3)
            } else if highlighted.contains(segment.id) {
                sentence.backgroundColor = Color.yellow.opacity(0.35)
            } else if flagged.contains(segment.id) {
                sentence.backgroundColor = Color.yellow.opacity(0.18)
            }
            let piece = Text(sentence).customAttribute(SentenceID(id: segment.id))
            result = index == 0 ? piece : Text("\(result) \(piece)")
        }
        return result
    }

    private var speakerMenu: some View {
        SpeakerMenu(conversation: conversation, speakerKeys: speakerKeys, currentKey: paragraph.speakerKey,
                    peopleNames: peopleNames, question: "Who said this paragraph?",
                    onReassign: onReassign, onAssignName: onAssignName, onRename: onRename)
    }
}

/// "Watch": this line was heard by the Apple Watch backup mic while the iPhone wasn't listening.
private struct WatchSourceBadge: View {
    var body: some View {
        Label("Watch", systemImage: "applewatch")
            .foregroundStyle(.orange)
            .accessibilityLabel("Recorded on Apple Watch")
    }
}

private struct TranscriptRow: View {
    let segment: TranscriptSegment
    let conversation: Conversation
    let speakerKeys: [String]
    let isHighlighted: Bool
    let peopleNames: [String]
    let onEdit: () -> Void
    let onReassign: (String) -> Void
    let onAssignName: (String?) -> Void
    let onRename: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                speakerMenu
                Text(segment.startedAt, format: .dateTime.hour().minute().second())
                    .foregroundStyle(.secondary)
                if segment.isUserEdited {
                    Text("Edited").foregroundStyle(.secondary)
                } else if segment.cleanedByOpenMic {
                    Text("Cleaned up").foregroundStyle(.secondary)
                }
                if segment.recordedOnWatch { WatchSourceBadge() }
                Spacer(minLength: 0)
                if isHighlighted {
                    Button("Edit", systemImage: "pencil", action: onEdit)
                        .buttonStyle(.glass)
                        .controlSize(.mini)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .font(.caption.monospacedDigit())
            Text(segment.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(perform: onEdit)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Edit this line")
        }
    }

    private var speakerMenu: some View {
        SpeakerMenu(conversation: conversation, speakerKeys: speakerKeys, currentKey: segment.speakerKey,
                    peopleNames: peopleNames, question: "Who said this?",
                    onReassign: onReassign, onAssignName: onAssignName, onRename: onRename)
    }
}

/// The speaker name above a paragraph or line. Always shown, so a voice can be named
/// even when OpenMic couldn't separate voices ("Unknown").
private struct SpeakerMenu: View {
    let conversation: Conversation
    let speakerKeys: [String]
    let currentKey: String?
    let peopleNames: [String]
    let question: String
    let onReassign: (String) -> Void
    let onAssignName: (String?) -> Void
    let onRename: (String) -> Void

    /// You and your People who aren't a speaker in this conversation yet.
    private var otherNames: [String] {
        let used = Set(speakerKeys.compactMap { conversation.speakerNames[$0]?.lowercased() })
        return ([TaskOwner.me] + peopleNames).filter { !used.contains($0.lowercased()) }
    }

    var body: some View {
        Menu {
            Section(question) {
                ForEach(speakerKeys, id: \.self) { key in
                    Button {
                        onReassign(key)
                    } label: {
                        if key == currentKey {
                            Label(title(conversation.speakerName(for: key)), systemImage: "checkmark")
                        } else {
                            Text(title(conversation.speakerName(for: key)))
                        }
                    }
                }
                ForEach(otherNames, id: \.self) { name in
                    Button(title(name)) { onAssignName(name) }
                }
                Button("Someone New…", systemImage: "person.badge.plus") { onAssignName(nil) }
            }
            if let currentKey {
                Button("Rename Speaker…", systemImage: "pencil") { onRename(currentKey) }
            }
        } label: {
            if let currentKey {
                Text(conversation.displayName(for: currentKey))
                    .fontWeight(.semibold)
                    .foregroundStyle(SpeakerStyle.color(for: currentKey))
            } else {
                HStack(spacing: 2) {
                    Text("Unknown").fontWeight(.semibold)
                    Image(systemName: "chevron.down").imageScale(.small)
                }
                .foregroundStyle(.secondary)
                .accessibilityLabel("Unknown speaker")
                .accessibilityHint("Say who said this")
            }
        }
        .buttonStyle(.borderless)
    }

    private func title(_ name: String) -> String { name == TaskOwner.me ? "You" : name }
}

// MARK: - Summary sentence links

/// Each summary sentence is a link to its source lines, drawn with a subtle
/// dotted underline (not a blue link) so the summary still reads as prose.
enum SourceLink {
    static let scheme = "openmic-source"

    static func url(for id: UUID) -> URL? { URL(string: "\(scheme)://\(id.uuidString)") }

    static func id(from url: URL) -> UUID? { url.host().flatMap(UUID.init(uuidString:)) }

    static func sentence(_ item: SourcedText) -> AttributedString {
        var sentence = AttributedString(item.text)
        if !item.sourceIDs.isEmpty, let url = url(for: item.id) {
            sentence.link = url
            sentence.underlineStyle = Text.LineStyle(pattern: .dot, color: .secondary)
        }
        return sentence
    }
}

/// Summary format A: one idea per line, a blank line between topics, and a bold
/// label with bullets when 2+ points belong together. Every line keeps its source link.
struct SummaryBlocksView: View {
    let items: [SourcedText]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(SummaryLayout.blocks(items)) { block in
                if block.isList, let label = block.label {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(label)
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(block.items) { item in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(verbatim: "•").accessibilityHidden(true)
                                Text(SourceLink.sentence(item))
                            }
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(block.items) { item in Text(SourceLink.sentence(item)) }
                    }
                }
            }
        }
        .font(.body)
        .tint(.primary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Consistent per-speaker colors and symbols across the app.
enum SpeakerStyle {
    private static let palette: [Color] = [.blue, .orange, .green, .purple, .pink, .teal]

    static func color(for key: String) -> Color {
        palette[max(0, (Int(key) ?? 1) - 1) % palette.count]
    }

    static func symbol(for name: String) -> String {
        name == "Me" ? "person.crop.circle.fill" : "person.crop.circle"
    }
}

/// Keeps the transcript snapshot between screen updates and rebuilds it only when what it
/// was built from changes.
///
/// The snapshot is built inside `withObservationTracking`, so SwiftData reports a change to
/// any value it read (the line list, a line's times or speaker). That marks it stale and bumps
/// `revision`, which the screen reads, so the screen still updates. Edits to a line's text
/// don't touch the snapshot: each row reads its own text.
@MainActor
@Observable
final class TranscriptCache {
    /// Read during `refresh`, so a change here re-renders the screen.
    private(set) var revision = 0
    @ObservationIgnored private(set) var transcript = TranscriptSnapshot()
    @ObservationIgnored private var isStale = true
    @ObservationIgnored private var conversationID: PersistentIdentifier?
    @ObservationIgnored private var gapIDs: [PersistentIdentifier] = []
    /// How many times the snapshot was built (for tests).
    @ObservationIgnored private(set) var builds = 0

    func refresh(conversation: Conversation, gaps: [ListeningGap]) {
        _ = revision
        let ids = gaps.map(\.persistentModelID)
        guard isStale || conversation.persistentModelID != conversationID || ids != gapIDs else { return }
        isStale = false
        conversationID = conversation.persistentModelID
        gapIDs = ids
        builds += 1
        transcript = withObservationTracking {
            TranscriptSnapshot(conversation: conversation, gaps: gaps)
        } onChange: { [weak self] in
            // Called just before the value changes: rebuild on the next update, after it has.
            Task { @MainActor in
                guard let self, !self.isStale else { return }
                self.isStale = true
                self.revision += 1
            }
        }
    }
}

/// Everything the transcript list needs, computed in one pass: segments in order,
/// speakers in order of appearance, listening pauses before lines, and paragraphs.
struct TranscriptSnapshot {
    private(set) var segments: [TranscriptSegment] = []
    private(set) var byID: [UUID: TranscriptSegment] = [:]
    private(set) var speakerKeys: [String] = []
    private(set) var gapBefore: [UUID: ListeningGap] = [:]
    private(set) var paragraphs: [TranscriptParagraphs.Paragraph] = []

    init() {}

    init(conversation: Conversation, gaps: [ListeningGap]) {
        // Read each stored value once: SwiftData property reads aren't free.
        let rows = conversation.segments.map {
            (segment: $0, id: $0.id, start: $0.startedAt, end: $0.endedAt, key: $0.speakerKey, watch: $0.recordedOnWatch)
        }
            .sorted { $0.start < $1.start }
        segments = rows.map(\.segment)
        byID = Dictionary(rows.map { ($0.id, $0.segment) }, uniquingKeysWith: { first, _ in first })

        var seen = Set<String>()
        for key in rows.compactMap(\.key) where seen.insert(key).inserted { speakerKeys.append(key) }

        let start = conversation.startedAt, end = conversation.endedAt
        let pauses = gaps.map { (gap: $0, start: $0.startedAt, end: $0.endedAt) }
            .filter { $0.start >= start && $0.end <= end }
        if !pauses.isEmpty {
            for index in rows.indices.dropFirst() {
                let previousEnd = rows[index - 1].end.addingTimeInterval(-1)
                let lineStart = rows[index].start.addingTimeInterval(1)
                if let pause = pauses.first(where: { $0.start >= previousEnd && $0.end <= lineStart }) {
                    gapBefore[rows[index].id] = pause.gap
                } else if rows[index].watch, !rows[index - 1].watch,
                          let pause = pauses.first(where: { $0.start >= previousEnd && $0.start <= lineStart }) {
                    // The Watch backup mic filled this pause: mark it where the Watch lines begin.
                    gapBefore[rows[index].id] = pause.gap
                }
            }
        }

        paragraphs = TranscriptParagraphs.group(rows.map {
            .init(id: $0.id, speakerKey: $0.key, startedAt: $0.start, endedAt: $0.end)
        }, breakBefore: Set(gapBefore.keys))
    }

    func segment(_ id: UUID) -> TranscriptSegment? { byID[id] }
}
