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

    var body: some View {
        Label(gap.label(), systemImage: "pause.circle")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .accessibilityLabel("Listening \(gap.label().lowercased())")
    }
}

struct TodayView: View {
    @Environment(RecordingCoordinator.self) private var coordinator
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

                    StatsRow(conversations: conversations)

                    if coordinator.pendingCount > 0 || coordinator.isProcessing {
                        ProcessingCard()
                    }

                    if let error = coordinator.currentError {
                        ErrorBanner(error: error,
                                    onRetry: { Task { await coordinator.processAll() } },
                                    onDismiss: coordinator.dismissError)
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

    private var myOpenTodos: Int {
        everything.reduce(0) { $0 + $1.visibleTasks.filter { $0.isMine && !$0.isDone }.count }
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

struct ProcessingCard: View {
    @Environment(RecordingCoordinator.self) private var coordinator

    var body: some View {
        HStack(spacing: 12) {
            if coordinator.isProcessing {
                ProgressView()
            } else {
                Image(systemName: "bolt.batteryblock").foregroundStyle(.green)
            }
            VStack(alignment: .leading) {
                Text(coordinator.isProcessing ? "Transcribing on device…" : "\(coordinator.pendingCount) clips waiting")
                    .font(.subheadline.weight(.semibold))
                Text(coordinator.isProcessing ? "Your audio never leaves this iPhone." : "They'll be transcribed while your iPhone charges.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !coordinator.isProcessing {
                Button("Now") { Task { await coordinator.processAll() } }
                    .buttonStyle(.glass)
            }
        }
        .padding()
        .background(.background.secondary, in: .rect(cornerRadius: 22))
    }
}

// MARK: - Card

struct ConversationCard: View {
    let conversation: Conversation

    var body: some View {
        if conversation.isGone { EmptyView() } else { content }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(conversation.startedAt, format: .dateTime.hour().minute())
                Text("·")
                Text(conversation.duration.compactDuration)
                Spacer()
                if conversation.status != .summarized {
                    Label(conversation.status.label, systemImage: "hourglass")
                        .labelStyle(.titleAndIcon)
                }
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
        case .failed: "Failed"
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
