import OpenMicCore
import SwiftData
import SwiftUI

/// Today's list: conversations with "Paused …" markers between them, newest first.
enum TimelineItem: Identifiable {
    case conversation(Conversation)
    case gap(ListeningGap)

    var id: PersistentIdentifier {
        switch self {
        case .conversation(let item): item.persistentModelID
        case .gap(let item): item.persistentModelID
        }
    }

    var date: Date {
        switch self {
        case .conversation(let item): item.startedAt
        case .gap(let item): item.startedAt
        }
    }
}

/// "Paused 2:14–2:31 PM (call)": a quiet divider where listening was interrupted.
struct GapMarker: View {
    let gap: ListeningGapRecord
    /// The Apple Watch backup mic recorded through this pause.
    var filledByWatch = false

    private var text: String { filledByWatch ? "iPhone \(gap.label().lowercased()) · Apple Watch recorded" : gap.label() }

    var body: some View {
        Label(text, systemImage: filledByWatch ? "applewatch" : "pause.circle")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .accessibilityLabel(filledByWatch ? text : "Listening \(gap.label().lowercased())")
    }
}

struct TodayView: View {
    @Environment(RecordingCoordinator.self) private var coordinator
    /// MetricKit reports, for the "OpenMic was closed for memory / froze" card.
    @Environment(MetricKitCollector.self) private var health: MetricKitCollector?
    @Environment(\.modelContext) private var context
    @Query(filter: Conversation.todayPredicate(), sort: \Conversation.startedAt, order: .reverse)
    private var storedConversations: [Conversation]
    /// Skips conversations deleted while on screen (reading one crashes SwiftData).
    private var conversations: [Conversation] { storedConversations.live }
    @Query(filter: ListeningGap.todayPredicate(), sort: \ListeningGap.startedAt, order: .reverse)
    private var gaps: [ListeningGap]

    private var timeline: [TimelineItem] {
        (conversations.map(TimelineItem.conversation) + gaps.map(TimelineItem.gap)).sorted { $0.date > $1.date }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    ListeningHero()

                    if let health, let alert = health.alert {
                        HealthAlertCard(collector: health, alert: alert)
                    }

                    StatsRow(conversations: conversations)

                    if coordinator.waitingConversations > 0 || coordinator.isProcessing || coordinator.failedCount > 0 {
                        ProcessingCard()
                    }

                    // Summaries that are waiting have their own banner (A–D); this one covers the rest.
                    if let error = coordinator.currentError, SummaryBanner.reason(for: error) == nil {
                        ErrorBanner(error: error,
                                    onRetry: { Task { await coordinator.processAll() } },
                                    onDismiss: coordinator.dismissError)
                    }

                    if let banner = coordinator.summaryBanner {
                        SummaryBannerView(banner: banner,
                                          onAction: coordinator.summarizeWaitingNow,
                                          onDismiss: coordinator.dismissSummaryBanner,
                                          onDoneNoteExpired: coordinator.clearSummariesDoneNote)
                            .transition(.opacity)
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Today's conversations")
                            .font(.title3.bold())
                        if conversations.isEmpty {
                            ContentUnavailableView("Nothing yet",
                                                   systemImage: "bubble.left.and.text.bubble.right",
                                                   description: Text("Start listening and your conversations will appear here, summarized."))
                        } else {
                            ForEach(timeline) { item in
                                switch item {
                                case .conversation(let conversation):
                                    NavigationLink(value: conversation) {
                                        ConversationCard(conversation: conversation)
                                    }
                                    .buttonStyle(.plain)
                                case .gap(let gap):
                                    GapMarker(gap: gap.record)
                                }
                            }
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("Today")
            .navigationDestination(for: Conversation.self) { ConversationDetailView(conversation: $0) }
            .settingsButton()
            .toolbar {
                #if DEBUG
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Load sample day", systemImage: "wand.and.stars") { DemoData.seed(into: context) }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                }
                #endif
            }
        }
    }
}

// MARK: - Hero: the one primary action on the screen, in Liquid Glass

struct ListeningHero: View {
    @Environment(RecordingCoordinator.self) private var coordinator
    @Namespace private var glass

    var body: some View {
        VStack(spacing: 16) {
            GlassEffectContainer(spacing: 24) {
                Button {
                    Task { await coordinator.toggleRecording() }
                } label: {
                    Image(systemName: coordinator.isRecording ? "waveform" : "mic.fill")
                        .font(.system(size: 44, weight: .semibold))
                        .symbolEffect(.variableColor.iterative, isActive: coordinator.status == .capturingSpeech)
                        .contentTransition(.symbolEffect(.replace))
                        .foregroundStyle(.white)
                        .frame(width: 128, height: 128)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.tint(coordinator.isRecording ? .red.opacity(0.75) : .accentColor).interactive(),
                             in: .circle)
                .glassEffectID("record", in: glass)
                .accessibilityLabel(coordinator.isRecording ? "Pause listening" : "Start listening")
                .sensoryFeedback(.impact, trigger: coordinator.isRecording)
            }

            LevelMeter(level: coordinator.isRecording ? coordinator.level : 0)
                .frame(height: 28)
                .padding(.horizontal, 48)
                .accessibilityHidden(true)

            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }

    private var subtitle: String {
        switch coordinator.status {
        case .idle: "Tap to start listening. Only speech is kept, never silence."
        case .listening: "Listening for conversation…"
        case .capturingSpeech: "Capturing conversation"
        case .recovering: "Reconnecting the microphone…"
        case .interrupted: "Paused while a call or another app uses the mic"
        case .paused(.permissionDenied): "Microphone access is off"
        case .paused: "Listening paused. Tap to resume."
        }
    }
}

struct LevelMeter: View {
    var level: Float
    private let bars = 24

    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(0..<bars, id: \.self) { i in
                let distance = abs(Float(i) - Float(bars) / 2) / Float(bars / 2)
                let height = max(0.08, CGFloat(level * (1 - distance * 0.7)))
                Capsule()
                    .fill(.tint.opacity(0.35 + Double(level) * 0.65))
                    .frame(maxWidth: .infinity)
                    .frame(height: 28 * height)
            }
        }
        .animation(.smooth(duration: 0.12), value: level)
    }
}

// MARK: - Stats & processing

struct StatsRow: View {
    /// Today's conversations.
    let conversations: [Conversation]
    @Environment(AppRouter.self) private var router
    /// Every conversation, for open to-dos (not just today's).
    @Query private var storedEverything: [Conversation]
    /// Skips conversations deleted while on screen (reading one crashes SwiftData).
    private var everything: [Conversation] { storedEverything.live }
    @State private var showInsights = false
    /// Counted once and kept until a to-do changes (not on every Today update or background save).
    @State private var todoCache = DerivedCache<[PersistentIdentifier], Int>()

    private var myOpenTodos: Int {
        let everything = everything
        return todoCache.value(for: everything.modelIDs) {
            everything.reduce(0) { $0 + $1.visibleTasks.filter { $0.isMine && !$0.isDone && !$0.needsReview }.count }
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Button { router.openTodaysConversations() } label: {
                StatTile(value: "\(conversations.count)", label: "Conversations today", symbol: "bubble.left.and.bubble.right")
            }
            Button { showInsights = true } label: {
                StatTile(value: conversations.reduce(0) { $0 + $1.duration }.compactDuration,
                         label: "Talk time today", symbol: "clock")
            }
            Button { router.openMyTodos() } label: {
                StatTile(value: "\(myOpenTodos)", label: "My open to-dos", symbol: "checklist")
            }
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showInsights) { InsightsView() }
    }
}

struct StatTile: View {
    let value: String
    let label: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol).foregroundStyle(.tint)
            Text(value).font(.title2.bold()).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.background.secondary, in: .rect(cornerRadius: 22))
        .contentShape(.rect(cornerRadius: 22))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// "Processing 2 of 4 · Now: Yesterday 2:35 PM · transcribing", or "3 conversations waiting",
/// plus how many couldn't be transcribed.
struct ProcessingCard: View {
    @Environment(RecordingCoordinator.self) private var coordinator
    @Query(sort: \Conversation.startedAt) private var all: [Conversation]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                if coordinator.isProcessing {
                    ProgressView()
                } else {
                    Image(systemName: coordinator.waitingConversations > 0 ? "bolt.batteryblock" : "exclamationmark.triangle.fill")
                        .foregroundStyle(coordinator.waitingConversations > 0 ? .green : .orange)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if !coordinator.isProcessing, coordinator.waitingConversations > 0 {
                    Button("Now") { Task { await coordinator.processAll() } }
                        .buttonStyle(.glass)
                }
            }
            if coordinator.isProcessing, !coordinator.queue.isEmpty {
                ProgressView(value: coordinator.queue.fraction)
                    .accessibilityLabel(coordinator.queue.title)
            }
            if coordinator.failedCount > 0 {
                Label(coordinator.failedCount == 1 ? "1 conversation couldn't be transcribed. Tap it to Try Again."
                      : "\(coordinator.failedCount) conversations couldn't be transcribed. Tap one to Try Again.",
                      systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding()
        .background(.background.secondary, in: .rect(cornerRadius: 22))
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        if coordinator.isProcessing, !coordinator.queue.isEmpty { return coordinator.queue.title }
        if coordinator.isProcessing { return "Processing on device…" }
        let waiting = coordinator.waitingConversations
        if waiting == 0 { return "Nothing waiting" }
        return waiting == 1 ? "1 conversation waiting" : "\(waiting) conversations waiting"
    }

    private var detail: String {
        let queue = coordinator.queue
        if coordinator.isProcessing, let id = queue.current, let conversation = all.first(where: { $0.id == id }) {
            let when = conversation.startedAt.formatted(.relative(presentation: .named, unitsStyle: .wide))
            let time = conversation.startedAt.formatted(date: .omitted, time: .shortened)
            let day = Calendar.current.isDateInToday(conversation.startedAt) ? "Today"
                : Calendar.current.isDateInYesterday(conversation.startedAt) ? "Yesterday" : when
            return "Now: \(day) \(time) · \(queue.stage.title)"
        }
        if coordinator.isProcessing { return "Your audio never leaves this iPhone." }
        return coordinator.waitingConversations > 0 ? "Oldest first, while your iPhone charges." : "Your audio never leaves this iPhone."
    }
}

/// Now / Next / Waiting · 4th / Try Again on a conversation row (Today and Library).
struct QueueBadge: View {
    let conversation: Conversation
    @Environment(RecordingCoordinator.self) private var coordinator
    @State private var retryUnavailable = false

    var body: some View {
        if conversation.status == .failed {
            Button("Try Again", systemImage: "arrow.clockwise") {
                retryUnavailable = !coordinator.retry(conversation)
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .alert("Can't try again", isPresented: $retryUnavailable) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("This conversation's audio was already deleted, so it can't be transcribed again.")
            }
        } else if let badge = coordinator.queue.badge(for: conversation.id) {
            switch badge {
            case .now(let stage):
                Label("Now · \(stage.title)", systemImage: "circle.dotted")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.tint, in: .capsule)
                    .symbolEffect(.rotate, isActive: true)
            case .next:
                Text("Next").font(.caption.weight(.semibold)).foregroundStyle(.tint)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.tint.opacity(0.15), in: .capsule)
            case .waiting:
                Text(badge.title).font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.secondary.opacity(0.15), in: .capsule)
            }
        } else if conversation.status != .summarized {
            Label(conversation.status.label, systemImage: "hourglass")
                .labelStyle(.titleAndIcon)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Card

struct ConversationCard: View {
    let conversation: Conversation
    @Environment(RecordingCoordinator.self) private var coordinator

    var body: some View {
        if conversation.isGone { EmptyView() } else { content }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(conversation.startedAt, format: .dateTime.hour().minute())
                Text("·")
                Text(conversation.duration.compactDuration)
                if coordinator.summarizingID == conversation.id {
                    Text("·")
                    Text("Summarizing…").foregroundStyle(.tint)
                } else if conversation.isWaitingForSummary {
                    Text("·")
                    Text("Summary waiting").foregroundStyle(.orange)
                }
                Spacer()
                QueueBadge(conversation: conversation)
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            Text(conversation.title).font(.headline)

            if !conversation.summary.isEmpty {
                Text(conversation.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }

            if !conversation.topics.isEmpty {
                HStack {
                    ForEach(conversation.topics, id: \.self) { TopicChip(text: $0) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.background.secondary, in: .rect(cornerRadius: 22))
        .contentShape(.rect(cornerRadius: 22))
    }
}

struct TopicChip: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(.tint.opacity(0.12), in: .capsule)
            .foregroundStyle(.tint)
    }
}

extension ConversationStatus {
    var label: String {
        switch self {
        case .recording: "Recording"
        case .pending: "Waiting"
        case .transcribed: "Summarizing"
        case .summarized: "Done"
        case .failed: "Couldn't transcribe"
        }
    }
}

extension Conversation {
    static func todayPredicate() -> Predicate<Conversation> {
        let start = Calendar.current.startOfDay(for: .now)
        return #Predicate { $0.startedAt >= start }
    }
}

extension ListeningGap {
    static func todayPredicate() -> Predicate<ListeningGap> {
        let start = Calendar.current.startOfDay(for: .now)
        return #Predicate { $0.startedAt >= start }
    }
}

#Preview {
    TodayView()
        .environment(RecordingCoordinator.preview)
        .modelContainer(DemoData.previewContainer)
}
