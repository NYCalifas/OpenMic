import SwiftData
import SwiftUI

struct LibraryView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Conversation.startedAt, order: .reverse) private var storedConversations: [Conversation]
    /// Skips conversations deleted while on screen (reading one crashes SwiftData).
    private var conversations: [Conversation] { storedConversations.live }
    @State private var filter = ""
    @State private var selection: Conversation?
    @Environment(AppRouter.self) private var router

    private var grouped: [(day: Date, items: [Conversation])] {
        let scoped = router.libraryTodayOnly
            ? conversations.filter { Calendar.current.isDateInToday($0.startedAt) }
            : conversations
        let visible = filter.isEmpty ? scoped : scoped.filter {
            $0.title.localizedCaseInsensitiveContains(filter) ||
            $0.summary.localizedCaseInsensitiveContains(filter) ||
            $0.topics.contains { $0.localizedCaseInsensitiveContains(filter) }
        }
        let byDay = Dictionary(grouping: visible) { Calendar.current.startOfDay(for: $0.startedAt) }
        return byDay.keys.sorted(by: >).map { ($0, byDay[$0]!) }
    }

    static func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }

    var body: some View {
        // Split view: two columns on the iPhone Duo's inner display, a stack on regular iPhones.
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(grouped, id: \.day) { group in
                    Section(Self.dayTitle(group.day)) {
                        ForEach(group.items) { conversation in
                            NavigationLink(value: conversation) {
                                ConversationRow(conversation: conversation)
                            }
                            .tag(conversation)
                            .swipeActions {
                                Button("Delete", systemImage: "trash", role: .destructive) {
                                    context.delete(conversation)
                                }
                            }
                        }
                    }
                }
            }
            .overlay {
                if conversations.isEmpty {
                    ContentUnavailableView("No conversations",
                                           systemImage: "text.bubble",
                                           description: Text("Summaries of your conversations will be saved here."))
                }
            }
            .navigationTitle("Library")
            .safeAreaInset(edge: .top) {
                if router.libraryTodayOnly {
                    Button {
                        withAnimation { router.libraryTodayOnly = false }
                    } label: {
                        Label("Today only", systemImage: "xmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.glass)
                    .accessibilityHint("Show all conversations")
                    .padding(.bottom, 4)
                }
            }
            .settingsButton()
            .searchable(text: $filter, prompt: "Filter by title or topic")
        } detail: {
            if let selection {
                NavigationStack { ConversationDetailView(conversation: selection) }
            } else {
                ContentUnavailableView("Select a conversation", systemImage: "text.bubble")
            }
        }
    }
}

struct ConversationRow: View {
    let conversation: Conversation

    var body: some View {
        if conversation.isGone { EmptyView() } else { content }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(conversation.title).font(.headline)
                Spacer(minLength: 4)
                QueueBadge(conversation: conversation)
            }
            HStack(spacing: 6) {
                Text(conversation.startedAt, format: .dateTime.hour().minute())
                Text("·")
                Text(conversation.duration.compactDuration)
                if !conversation.actionItems.isEmpty {
                    Text("·")
                    Label("\(conversation.actionItems.count)", systemImage: "checklist")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
