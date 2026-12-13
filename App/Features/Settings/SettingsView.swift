import OpenMicCore
import SwiftUI

struct SettingsView: View {
    @Environment(RecordingCoordinator.self) private var coordinator
    @Environment(MetricKitCollector.self) private var health: MetricKitCollector?
    @AppStorage(SettingsKey.processingMode) private var mode: ProcessingMode = .live
    @AppStorage(SettingsKey.keepAudio) private var keepAudio = false
    @AppStorage(SettingsKey.audioRetention) private var audioRetentionRaw = ""
    @AppStorage(SettingsKey.retentionDays) private var retentionDays = 30
    /// Settings › Meetings (JSON); shown as "Balanced" / "Off" on the row.
    @AppStorage(SettingsKey.meetingSettings) private var meetingSettingsData = Data()
    private var meetingSettings: MeetingSettings {
        (try? JSONDecoder().decode(MeetingSettings.self, from: meetingSettingsData)) ?? MeetingSettings()
    }
    @AppStorage(SettingsKey.conversationGapSeconds) private var gap = 120.0
    @AppStorage(SettingsKey.vadSensitivity) private var sensitivity = 0.5
    @AppStorage(SettingsKey.intelligenceProvider) private var provider: IntelligenceProvider = .onDevice
    @AppStorage(SettingsKey.locationTagging) private var locationOn = false
    @AppStorage(SettingsKey.remindersSync) private var remindersOn = false
    @AppStorage(SettingsKey.speakToAsk) private var speakToAsk = false
    @AppStorage(SettingsKey.askSendDelay) private var sendDelay: AskSendDelay = .fast
    @AppStorage(SettingsKey.askSuggestionStyle) private var suggestionStyle: AskSuggestionStyle = .list
    @AppStorage(SettingsKey.askFollowUps) private var followUps: AskFollowUpMode = .showTopic
    @AppStorage(SettingsKey.watchFlagStyle) private var watchFlagStyle: WatchFlagStyle = .default
    @AppStorage(SettingsKey.recognizeOthers) private var recognizeOthers = false
    @AppStorage(SettingsKey.voiceLearning) private var voiceLearning = false
    @AppStorage(SettingsKey.voiceMatch) private var voiceMatch: VoiceMatchLevel = .default
    @State private var confirmDeleteAll = false
    @State private var remindersDenied = false
    @AppStorage(SettingsKey.calendarMeetings) private var calendarOn = false
    @AppStorage(SettingsKey.ownerName) private var ownerName = ""
    @State private var calendarDenied = false
    @AppStorage(SettingsKey.minutesEmail) private var minutesEmail = ""
    private var ownerEmailSummary: String { minutesEmail.isEmpty ? "Off" : minutesEmail }
    @State private var olderSummaries = 0
    @AppStorage(SettingsKey.transcriptCleanup) private var cleanup: TranscriptCleanupMode = .default
    @AppStorage(SettingsKey.checkSummaries) private var checkSummaries = true
    @State private var redoCount = 0
    @State private var redoing: ReprocessProgress?
    @State private var updatingOlder: (done: Int, total: Int)?
    @State private var settingUpVoice = false
    @State private var confirmDeleteVoice = false
    @Environment(\.dismiss) private var dismiss
    /// Opened from a "processing finished" notification: scroll to this section.
    private let scrollTo: SettingsAnchor?

    init(scrollTo: SettingsAnchor? = nil) { self.scrollTo = scrollTo }

    private var audioRetention: AudioRetention {
        AudioRetention.stored(audioRetentionRaw.isEmpty ? nil : audioRetentionRaw, legacyKeepAudio: keepAudio)
    }

    private var privacyFooter: String {
        var text = "Audio lets you tap a line to hear it and helps OpenMic learn voices. "
        if let estimate = audioRetention.storageEstimate(transcriptDays: retentionDays) {
            text += "\(estimate) at 3 hours a day. "
        } else {
            text += "No audio is stored. "
        }
        if audioRetention.isCapped(byTranscriptDays: retentionDays) {
            text += "Audio is deleted with its transcript, so it's kept for \(retentionDays) days. "
        }
        if voiceLearning, audioRetention == .rightAway {
            text += "While learning voices, audio is kept for 24 hours. "
        }
        return text + "Old transcripts are removed on schedule, but summaries, key points and to-dos stay so Ask can still find them. "
            + "Everything stays on this iPhone and isn't backed up."
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                Form {
                    Section {
                        Picker("Processing", selection: $mode) {
                            ForEach(ProcessingMode.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .listRowSeparator(.hidden)
                        Text(mode.detail).font(.footnote).foregroundStyle(.secondary)
                        NavigationLink {
                            BatteryTestView()
                        } label: {
                            LabeledContent("Battery test results",
                                           value: coordinator.batteryLogger.isRunning ? "Running" : "")
                        }
                        if let health {
                            NavigationLink {
                                AppHealthView(collector: health)
                            } label: {
                                LabeledContent("App health", value: health.log.headline)
                            }
                        }
                    } header: {
                        Text("Battery")
                    }
                    .id(SettingsAnchor.battery)

                    Section("Listening") {
                        VStack(alignment: .leading) {
                            Text("Voice sensitivity")
                            Slider(value: $sensitivity, in: 0...1) {
                                Text("Voice sensitivity")
                            } minimumValueLabel: {
                                Image(systemName: "speaker.wave.1")
                            } maximumValueLabel: {
                                Image(systemName: "speaker.wave.3")
                            }
                        }
                        Picker("New conversation after", selection: $gap) {
                            Text("1 min of silence").tag(60.0)
                            Text("2 min of silence").tag(120.0)
                            Text("5 min of silence").tag(300.0)
                        }
                    }

                    Section {
                        TextField("Your first name", text: $ownerName)
                            .textContentType(.givenName)
                            .autocorrectionDisabled()
                        if let voice = coordinator.ownerVoice, voice.isUsable {
                            LabeledContent("Recognize me", value: "On")
                            LabeledContent("Voice samples", value: "\(voice.samples)")
                            Button("Set Up Again") { settingUpVoice = true }
                            Button("Delete My Voice", role: .destructive) { confirmDeleteVoice = true }
                        } else {
                            Button {
                                settingUpVoice = true
                            } label: {
                                Label("Set Up Your Voice", systemImage: "person.wave.2")
                            }
                        }
                    } header: {
                        Text("Your Voice")
                    } footer: {
                        Text("""
                            Read for 30 seconds so OpenMic can label you as "Me" in new conversations. It keeps learning when \
                            you tap a speaker and choose "This is me". Your voice profile stays on this iPhone. \
                            With your first name, summaries say "you" when someone mentions you by name.
                            """)
                    }

                    Section {
                        Toggle("Use voice to learn who's speaking", isOn: Binding(
                            get: { voiceLearning },
                            set: { voiceLearning = $0; coordinator.expireLearningAudio() }))
                        Picker("Voice match", selection: $voiceMatch) {
                            ForEach(VoiceMatchLevel.allCases) { level in
                                Text(level.title).tag(level)
                            }
                        }
                    } header: {
                        Text("Learning Voices")
                    } footer: {
                        Text("""
                            Keeps each conversation's audio on this iPhone for 24 hours, so choosing "This is me" or \
                            naming someone can teach OpenMic that voice. Then the audio is deleted, unless you keep audio recordings.
                            Voice match: when you name someone, other lines that sound like them take the name too. \
                            Stricter changes fewer lines; More matches catches more but may mislabel. You can always undo.
                            """)
                    }

                    Section {
                        NavigationLink {
                            MeetingMinutesSettingsView()
                        } label: {
                            LabeledContent("Meeting Minutes", value: ownerEmailSummary)
                        }
                    } footer: {
                        Text("Email a meeting's minutes to your work address with one tap, or when they're ready.")
                    }

                    Section {
                        NavigationLink {
                            PeopleListView()
                        } label: {
                            LabeledContent("People", value: "\(coordinator.people.people.count)")
                        }
                        Toggle("Recognize people I name", isOn: $recognizeOthers)
                        if recognizeOthers || !coordinator.rememberedPeople.isEmpty {
                            NavigationLink {
                                RememberedVoicesView()
                            } label: {
                                LabeledContent("Remembered Voices", value: "\(coordinator.rememberedPeople.count)")
                            }
                        }
                    } header: {
                        Text("Other People")
                    } footer: {
                        Text("""
                            People are who you can assign to-dos to (name and relationship only). \
                            When Recognize is on, naming a speaker offers "Remember voice", only after you confirm that person agreed. \
                            OpenMic then labels them, or suggests "Maya?" when it isn't sure. Voices stay on this iPhone. \
                            Nobody else's voice is stored without that confirmation.
                            """)
                    }

                    Section {
                        Toggle("Tag conversations with location", isOn: Binding(
                            get: { locationOn },
                            set: { $0 ? coordinator.location.enable() : coordinator.location.disable() }))
                        if locationOn {
                            LabeledContent("Permission", value: coordinator.location.permissionLabel)
                            if coordinator.location.isDenied {
                                Button("Allow Location in Settings") {
                                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                                }
                            }
                        }
                    } header: {
                        Text("Location")
                    } footer: {
                        Text("Uses low-power place detection, not continuous GPS. Choose \"Always\" so places are noted while your iPhone is locked. Locations never leave this iPhone.")
                    }

                    Section {
                        NavigationLink {
                            WatchFlagStyleView()
                        } label: {
                            LabeledContent("Flag this moment",
                                           value: watchFlagStyle.effective(supportsDoubleTap: coordinator.watchSupportsDoubleTap).title)
                        }
                    } header: {
                        Text("Apple Watch")
                    } footer: {
                        Text("Flag a moment on your Watch when something important is said. "
                             + "Double Tap always flags; this picks which button the Watch shows.")
                    }

                    Section {
                        Toggle("Speak to ask by default", isOn: $speakToAsk)
                        NavigationLink {
                            AskSuggestionStyleView()
                        } label: {
                            LabeledContent("Suggestions", value: suggestionStyle.title)
                        }
                        Picker("Send after pause", selection: $sendDelay) {
                            ForEach(AskSendDelay.allCases) { delay in
                                Text("\(delay.title) (\(delay.detail))").tag(delay)
                            }
                        }
                        NavigationLink {
                            AskFollowUpsView()
                        } label: {
                            LabeledContent("Follow-ups", value: followUps.title)
                        }
                    } header: {
                        Text("Ask")
                    } footer: {
                        Text("""
                            Tap the Ask field and just talk. Your question is sent when you pause; choose how long a pause sends it. Speech is recognized on this \
                            iPhone, and background listening pauses while you ask so your question isn't saved as a conversation.
                            """)
                    }

                    TranscriptionEngineSection(keepsAudio: audioRetention != .rightAway)

                    Section {
                        Picker("Transcript cleanup", selection: $cleanup) {
                            ForEach(TranscriptCleanupMode.allCases) { mode in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mode == .default ? "\(mode.title) (default)" : mode.title)
                                    Text(mode.detail).font(.caption).foregroundStyle(.secondary)
                                }
                                .tag(mode)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                        Toggle(isOn: $checkSummaries) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Check summaries against transcript")
                                Text("Fixes or drops sentences the lines don't support").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if let redoing {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Redoing \(redoing.number) of \(redoing.total)")
                                    Text(redoing.detail).font(.caption)
                                }
                                Spacer()
                                ProgressView()
                            }
                            .foregroundStyle(.secondary)
                            .accessibilityElement(children: .combine)
                        } else if redoCount > 0 {
                            Button("Redo \(redoCount) Older \(redoCount == 1 ? "Conversation" : "Conversations")") {
                                Task {
                                    await coordinator.redoAccuracy { redoing = $0 }
                                    redoing = nil
                                    redoCount = coordinator.accuracyRedoCount()
                                }
                            }
                        }
                    } header: {
                        Text("Transcripts")
                    } footer: {
                        Text("""
                            After a conversation is transcribed, cleanup reads each part with the lines around it and fixes punctuation, \
                            fillers and repeats (Light), and clearly misheard words (Smart). It never adds facts, and what was heard is kept: \
                            tap a sentence to see or restore it. Everything runs on this iPhone. Redo cleans up and re-checks older \
                            conversations; your edits, pins and to-dos are kept.
                            """)
                    }
                    .id(SettingsAnchor.transcripts)
                    .task { redoCount = coordinator.accuracyRedoCount() }

                    Section {
                        NavigationLink {
                            MeetingSettingsView()
                        } label: {
                            LabeledContent("Meetings", value: meetingSettings.findMeetings ? meetingSettings.sensitivity.title : "Off")
                        }
                        Toggle("Use Calendar to spot meetings", isOn: Binding(
                            get: { calendarOn },
                            set: { wanted in
                                Task {
                                    let isOn = await coordinator.setCalendarMeetings(wanted)
                                    calendarDenied = wanted && !isOn
                                }
                            }))
                        if calendarDenied || (calendarOn && CalendarService.isDenied) {
                            Button("Allow Access in Settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                            }
                        }
                        if let updatingOlder {
                            HStack {
                                Text("Updating \(updatingOlder.done) of \(updatingOlder.total)…")
                                Spacer()
                                ProgressView()
                            }
                            .foregroundStyle(.secondary)
                        } else if olderSummaries > 0 {
                            Button("Update \(olderSummaries) Older \(olderSummaries == 1 ? "Summary" : "Summaries")") {
                                Task {
                                    await coordinator.updateOlderSummaries { done, total in updatingOlder = (done, total) }
                                    updatingOlder = nil
                                    olderSummaries = coordinator.olderSummaryCount()
                                }
                            }
                        }
                    } header: {
                        Text("Summaries")
                    } footer: {
                        Text("""
                            Meetings get minutes (attendees, decisions, action items, open questions); other conversations get the gist, \
                            what's worth remembering and who promised what. With Calendar on, a conversation during an event is a meeting, \
                            with its title and attendees. Your calendar is read on this iPhone only. Tap the type on a conversation to change it. \
                            Older conversations can be rewritten in the new formats; your pins, edits and checked-off to-dos are kept.
                            """)
                    }
                    .id(SettingsAnchor.summaries)
                    .task { olderSummaries = coordinator.olderSummaryCount() }

                    Section {
                        Toggle("Sync my to-dos to Reminders", isOn: Binding(
                            get: { remindersOn },
                            set: { wanted in
                                Task {
                                    let isOn = await coordinator.setRemindersSync(wanted)
                                    remindersDenied = wanted && !isOn
                                }
                            }))
                        if remindersDenied || (remindersOn && RemindersSyncService.isDenied) {
                            Button("Allow Access in Settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                            }
                        }
                        NavigationLink("Learned words") { VocabularyView() }
                    } header: {
                        Text("To-dos & Transcripts")
                    } footer: {
                        Text("""
                            Your own to-dos go to an "OpenMic" list in Reminders. Checking one off in either app syncs both ways. \
                            Learned words are names and terms you corrected twice; they help future transcripts.
                            """)
                    }

                    Section {
                        Picker("Delete audio after", selection: Binding(
                            get: { audioRetention },
                            set: { audioRetentionRaw = $0.rawValue; coordinator.expireAudio() })) {
                            ForEach(AudioRetention.allCases) { Text($0.title).tag($0) }
                        }
                        Picker("Delete transcripts after", selection: Binding(
                            get: { retentionDays },
                            set: { retentionDays = $0; coordinator.expireAudio() })) {
                            Text("7 days").tag(7)
                            Text("30 days").tag(30)
                            Text("1 year").tag(365)
                            Text("Never").tag(0)
                        }
                        Button("Delete everything", role: .destructive) { confirmDeleteAll = true }
                    } header: {
                        Text("Privacy")
                    } footer: {
                        Text(privacyFooter)
                    }

                    Section {
                        if ModelFactory.cloudChoiceEnabled {
                            Picker("Summaries & answers", selection: $provider) {
                                ForEach(IntelligenceProvider.allCases) { Text($0.title).tag($0) }
                            }
                        } else {
                            LabeledContent("Summaries & answers", value: ModelFactory.isAvailable ? "On device" : "Unavailable")
                        }
                        LabeledContent("Transcription", value: "On device")
                        LabeledContent("Speaker labels", value: "On device")
                        if ModelFactory.cloudChoiceEnabled {
                            LabeledContent("In use now", value: ModelFactory.isAvailable ? ModelFactory.effective.title : "Unavailable")
                        }
                        if let reason = ModelFactory.unavailableReason {
                            Text(reason).font(.footnote).foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("Intelligence")
                    } footer: {
                        Text(ModelFactory.cloudChoiceEnabled && provider == .privateCloud
                             ? "Transcript text is processed by Apple Private Cloud Compute for richer summaries. Audio never leaves this iPhone. Apple can't see or keep your data."
                             : "Everything is processed on this iPhone. Works offline.")
                    }

                    Section {
                        Text("""
                            Recording laws differ by place. Some US states and many countries require everyone's \
                            consent. Let people know when OpenMic is listening, and pause it where recording isn't appropriate.
                            """)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } header: {
                        Text("Your responsibility")
                    }

                    TestingSettingsSection()
                        .id(SettingsAnchor.testing)
                }
                .navigationTitle("Settings")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", systemImage: "checkmark") { dismiss() }
                    }
                }
                .confirmationDialog("Delete all conversations?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
                    Button("Delete Everything", role: .destructive) { coordinator.deleteEverything() }
                } message: {
                    Text("This permanently removes every transcript, summary, audio file and remembered voice. This can't be undone.")
                }
                .confirmationDialog("Delete your voice profile?", isPresented: $confirmDeleteVoice, titleVisibility: .visible) {
                    Button("Delete My Voice", role: .destructive) { coordinator.deleteVoice() }
                } message: {
                    Text("OpenMic will stop labeling you automatically. Names already in conversations stay.")
                }
                .sheet(isPresented: $settingUpVoice) { VoiceSetupView() }
                .onAppear { coordinator.refreshOwnerVoice() }
                .task(id: scrollTo) {
                    guard let scrollTo else { return }
                    try? await Task.sleep(for: .milliseconds(350))   // let the Form lay out first
                    withAnimation(.smooth) { proxy.scrollTo(scrollTo, anchor: .top) }
                }
            }
        }
    }
}

/// Settings › Ask › Suggestions: pick how suggested questions look, with a preview of each.
struct AskSuggestionStyleView: View {
    @AppStorage(SettingsKey.askSuggestionStyle) private var style: AskSuggestionStyle = .list

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 16)], spacing: 20) {
                ForEach(AskSuggestionStyle.allCases) { option in
                    Button {
                        withAnimation(.smooth) { style = option }
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            Image(option.previewImage)
                                .resizable()
                                .scaledToFit()
                                .clipShape(.rect(cornerRadius: 18))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 18)
                                        .strokeBorder(style == option ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary),
                                                      lineWidth: style == option ? 3 : 1)
                                }
                                .accessibilityHidden(true)
                            HStack(alignment: .firstTextBaseline) {
                                Image(systemName: style == option ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(style == option ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option == .list ? "\(option.title) (default)" : option.title).font(.headline)
                                    Text(option.detail).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(style == option ? .isSelected : [])
                }
            }
            .padding()
        }
        .navigationTitle("Suggestions")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Settings › Ask › Follow-ups: whether "What day?" continues the last question's topic.
struct AskFollowUpsView: View {
    @AppStorage(SettingsKey.askFollowUps) private var mode: AskFollowUpMode = .showTopic

    var body: some View {
        Form {
            Section {
                Picker("Follow-up questions", selection: $mode) {
                    ForEach(AskFollowUpMode.allCases) { option in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option == .showTopic ? "\(option.title) (default)" : option.title)
                            Text(option.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(option)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Follow-up questions")
            } footer: {
                Text("Runs on this iPhone. Ask remembers the last few questions until you start a new question.")
            }
        }
        .navigationTitle("Follow-ups")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Settings › Apple Watch › Flag this moment: pick where the flag goes, with a preview of each.
struct WatchFlagStyleView: View {
    @Environment(RecordingCoordinator.self) private var coordinator
    @AppStorage(SettingsKey.watchFlagStyle) private var style: WatchFlagStyle = .default

    private static let noDoubleTapNote = "Your Apple Watch doesn't have Double Tap (Series 9, Ultra 2, SE 3 or later), "
        + "so it shows the top-right button instead."

    /// What the Watch actually shows.
    private var current: WatchFlagStyle { style.effective(supportsDoubleTap: coordinator.watchSupportsDoubleTap) }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 16)], spacing: 20) {
                ForEach(WatchFlagStyle.allCases) { option in
                    let unavailable = option == .doubleTapOnly && coordinator.watchSupportsDoubleTap == false
                    Button {
                        withAnimation(.smooth) { style = option }
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            Image(option.previewImage)
                                .resizable()
                                .scaledToFit()
                                .clipShape(.rect(cornerRadius: 18))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 18)
                                        .strokeBorder(current == option ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary),
                                                      lineWidth: current == option ? 3 : 1)
                                }
                                .accessibilityHidden(true)
                            HStack(alignment: .firstTextBaseline) {
                                Image(systemName: current == option ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(current == option ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option == .default ? "\(option.title) (default)" : option.title).font(.headline)
                                    Text(unavailable ? Self.noDoubleTapNote : option.detail)
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                    .disabled(unavailable)
                    .opacity(unavailable ? 0.5 : 1)
                    .accessibilityAddTraits(current == option ? .isSelected : [])
                }
            }
            .padding()
        }
        .navigationTitle("Flag this moment")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: style) { coordinator.publishToWatch() }
    }
}

/// People whose voices the user chose to remember, with when they agreed.
struct RememberedVoicesView: View {
    @Environment(RecordingCoordinator.self) private var coordinator
    @State private var forgetting: KnownVoice?

    var body: some View {
        List {
            if coordinator.rememberedPeople.isEmpty {
                ContentUnavailableView("No Remembered Voices", systemImage: "person.2.wave.2",
                                       description: Text("Tap a speaker in a conversation, name them, and choose Remember voice."))
            }
            ForEach(coordinator.rememberedPeople) { person in
                VStack(alignment: .leading, spacing: 2) {
                    Text(person.name)
                    Text("Agreed \(person.consentedAt.formatted(date: .abbreviated, time: .omitted)) · \(person.profile.samples) samples")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .swipeActions {
                    Button("Forget", systemImage: "trash", role: .destructive) { forgetting = person }
                }
            }
        }
        .navigationTitle("Remembered Voices")
        .confirmationDialog("Forget \(forgetting?.name ?? "")'s voice?",
                            isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
                            titleVisibility: .visible) {
            Button("Forget Voice", role: .destructive) {
                if let forgetting { coordinator.forgetPerson(forgetting.id) }
                forgetting = nil
            }
        } message: {
            Text("Their voice profile is deleted from this iPhone and their OK is withdrawn. Names already in conversations stay.")
        }
    }
}

/// Names and terms learned from transcript corrections (on device only).
struct VocabularyView: View {
    @State private var vocabulary = SettingsStore().personalVocabulary

    var body: some View {
        List {
            ForEach(vocabulary.terms, id: \.self) { Text($0) }
                .onDelete { offsets in
                    let terms = vocabulary.terms
                    offsets.forEach { vocabulary.remove(terms[$0]) }
                    SettingsStore().personalVocabulary = vocabulary
                }
        }
        .overlay {
            if vocabulary.terms.isEmpty {
                ContentUnavailableView("No learned words yet", systemImage: "character.book.closed",
                                       description: Text("When you correct the same word twice in a transcript, OpenMic learns it."))
            }
        }
        .navigationTitle("Learned words")
    }
}
