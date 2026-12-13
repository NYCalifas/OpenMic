import OpenMicCore
import SwiftData
import SwiftUI

/// "Ask your day": natural-language recall over everything transcribed.
///
/// Chat layout (Messages/ChatGPT pattern): the thread scrolls above, and the
/// composer is pinned to the bottom in a Liquid Glass bar that rides above the
/// keyboard and tab bar, within thumb reach on every iPhone, including Duo.
struct AskView: View {
    @Environment(RecordingCoordinator.self) private var coordinator
    @State private var draft = ""
    @State private var exchanges: [Exchange] = []
    @FocusState private var composerFocused: Bool
    @AppStorage(SettingsKey.speakToAsk) private var speakToAsk = false
    @AppStorage(SettingsKey.askSendDelay) private var sendDelay: AskSendDelay = .fast
    @State private var dictation = DictationService()
    /// The user switched to the keyboard for this question (speak-to-ask mode).
    @State private var typingInstead = false
    @State private var dictationError: String?

    struct Exchange: Identifiable {
        let id = UUID()
        let question: String
        var result: RecallResult?
        var error: String?
        /// "New topic" was tapped: this question, and what follows, ignore earlier turns.
        var startsTopic = false
        var isThinking: Bool { result == nil && error == nil }
    }

    @AppStorage(SettingsKey.askFollowUps) private var followUps: AskFollowUpMode = .showTopic

    @AppStorage(SettingsKey.askSuggestionStyle) private var suggestionStyle: AskSuggestionStyle = .list
    @State private var shuffle = 0
    /// Recent conversations the suggested questions are built from (on device).
    @Query(Self.recentConversations) private var storedRecent: [Conversation]
    /// Skips conversations deleted while on screen (reading one crashes SwiftData).
    private var recent: [Conversation] { storedRecent.live }

    static var recentConversations: FetchDescriptor<Conversation> {
        let summarized = ConversationStatus.summarized.rawValue
        var descriptor = FetchDescriptor<Conversation>(predicate: #Predicate { $0.statusRaw == summarized },
                                                       sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
        descriptor.fetchLimit = 40
        return descriptor
    }

    private var suggestionSources: [AskSuggestions.Source] {
        let weekAgo = Date.now.addingTimeInterval(-7 * 86_400)
        return recent.filter { $0.startedAt >= weekAgo }.map(\.askSuggestionSource)
    }

    private var isBusy: Bool { exchanges.last?.isThinking == true }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        if exchanges.isEmpty {
                            switch suggestionStyle {
                            case .list:
                                SuggestionsView(suggestions: AskSuggestions.make(from: suggestionSources, shuffle: shuffle,
                                                                                 timeLabel: AskTimeLabel.format),
                                                onShuffle: { withAnimation(.smooth) { shuffle += 1 } }) { ask($0) }
                            case .grouped:
                                GroupedSuggestionsView(groups: AskSuggestions.grouped(from: suggestionSources,
                                                                                      timeLabel: AskTimeLabel.format)) { ask($0) }
                            case .recent:
                                RecentCardsView(cards: AskSuggestions.cards(from: suggestionSources, timeLabel: AskTimeLabel.format),
                                                fallback: AskSuggestions.generic) { ask($0) }
                            }
                        }
                        ForEach(exchanges) { exchange in
                            ExchangeView(exchange: exchange, showsTopic: followUps.showsTopic,
                                         canStartNewTopic: exchange.id == exchanges.last?.id && !isBusy) {
                                newTopic(exchange.id)
                            }
                            .id(exchange.id)
                        }
                    }
                    .padding()
                    .frame(maxWidth: 720)                 // readable width on iPhone Duo
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .defaultScrollAnchor(.bottom)
                .onChange(of: exchanges.last?.id) { _, id in
                    guard let id else { return }
                    withAnimation(.smooth) { proxy.scrollTo(id, anchor: .bottom) }
                }
                .onChange(of: exchanges.last?.isThinking) { _, _ in
                    guard let id = exchanges.last?.id else { return }
                    withAnimation(.smooth) { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { composer }
            .onAppear { typingInstead = false }          // reopening Ask returns to the speak default
            .onChange(of: speakToAsk) { typingInstead = false }
            .navigationTitle("Ask")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                if !exchanges.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("New Question", systemImage: "square.and.pencil") {
                            exchanges.removeAll()
                            composerFocused = true
                        }
                        .disabled(isBusy)
                    }
                }
            }
            .navigationDestination(for: UUID.self) { id in
                ConversationLookupView(id: id)
            }
        }
    }

    private var composer: some View {
        GlassEffectContainer {
            HStack(alignment: .bottom, spacing: 10) {
                if dictation.isActive {
                    DictationBar(dictation: dictation) {
                        Task { await dictation.finish(submit: false) }
                    } onKeyboard: {
                        switchToKeyboard()
                    }
                } else if speakToAsk && !typingInstead {
                    // Speak-to-ask: the field is a big tap target that starts listening.
                    Button { startDictation() } label: {
                        HStack {
                            Image(systemName: "mic.fill").foregroundStyle(.tint)
                            Text(dictationError ?? "Ask about your conversations")
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
                    .accessibilityHint("Starts listening. Your question is sent when you stop talking.")
                    Button("Type Instead", systemImage: "keyboard") { switchToKeyboard() }
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                } else {
                    if speakToAsk {
                        // Typing for this question: one tap goes back to speaking.
                        Button("Speak Instead", systemImage: "mic.fill") { switchToSpeech() }
                            .labelStyle(.iconOnly)
                            .frame(width: 44, height: 44)
                            .buttonStyle(.glass)
                            .buttonBorderShape(.circle)
                    }
                    TextField(dictationError ?? "Ask about your conversations", text: $draft, axis: .vertical)
                        .lineLimit(1...5)
                        .focused($composerFocused)
                        .submitLabel(.send)
                        .onSubmit { send() }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .padding(.trailing, 28)
                        .overlay(alignment: .trailing) {
                            if draft.isEmpty && !speakToAsk {
                                Button("Dictate", systemImage: "mic") { startDictation() }
                                    .labelStyle(.iconOnly)
                                    .foregroundStyle(.secondary)
                                    .padding(.trailing, 12)
                            }
                        }
                        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
                }

                if !dictation.isActive && !(speakToAsk && !typingInstead) {
                    Button(action: send) {
                        Image(systemName: "arrow.up")
                            .font(.body.weight(.semibold))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.circle)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isBusy)
                    .accessibilityLabel("Ask")
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .frame(maxWidth: 720)
        }
    }

    private func send() { ask(draft) }

    // MARK: Dictation

    private func startDictation() {
        guard !isBusy else { return }
        composerFocused = false
        dictationError = nil
        coordinator.listening.suspendForDictation()       // the question isn't a conversation
        Task {
            do {
                try await dictation.start(vocabulary: coordinator.vocabularyHints, sendDelay: sendDelay) { question in
                    coordinator.listening.resumeAfterDictation()
                    if let question { ask(question) }
                }
            } catch {
                coordinator.listening.resumeAfterDictation()
                dictationError = "Couldn't start listening. Tap to try again, or type."
            }
        }
    }

    /// Back to speaking after choosing the keyboard. Anything typed stays in the field.
    private func switchToSpeech() {
        composerFocused = false
        typingInstead = false
        startDictation()
    }

    private func switchToKeyboard() {
        let heard = dictation.text
        if dictation.isActive { Task { await dictation.finish(submit: false) } }
        if !heard.isEmpty { draft = heard }
        dictationError = nil                              // they chose to type; don't keep the old error
        typingInstead = true
        composerFocused = true
    }

    private func ask(_ question: String) {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isBusy else { return }
        draft = ""
        typingInstead = false
        let turns = earlierTurns(before: exchanges.endIndex)
        let exchange = Exchange(question: trimmed)
        exchanges.append(exchange)
        run(exchange.id, trimmed, history: turns)
    }

    /// Earlier answered turns since the last "New topic", so follow-ups ("What day?") work.
    /// Empty when Settings › Ask › Follow-ups is Off.
    private func earlierTurns(before end: Int) -> [RecallTurn] {
        guard followUps.usesHistory else { return [] }
        let earlier = exchanges[..<end]
        let start = earlier.lastIndex(where: \.startsTopic) ?? earlier.startIndex
        return earlier[start...].compactMap { item in
            item.result.map {
                RecallTurn(question: item.question, answer: $0.answer, query: $0.query.isEmpty ? nil : $0.query,
                           sources: $0.isCited ? $0.sources : [])
            }
        }
    }

    /// "New topic": ask this question again on its own, and start later follow-ups from it.
    private func newTopic(_ id: UUID) {
        // Only the latest question: an older one already fed the follow-ups after it.
        guard !isBusy, let index = exchanges.indices.last, exchanges[index].id == id else { return }
        exchanges[index].result = nil
        exchanges[index].error = nil
        exchanges[index].startsTopic = true
        run(id, exchanges[index].question, history: [])
    }

    private func run(_ id: UUID, _ question: String, history: [RecallTurn]) {
        Task {
            let outcome: Result<RecallResult, Error>
            do {
                outcome = .success(try await coordinator.makeRecallEngine().ask(question, history: history))
            } catch {
                outcome = .failure(error)
            }
            guard let index = exchanges.firstIndex(where: { $0.id == id }) else { return }
            switch outcome {
            case .success(let result): exchanges[index].result = result
            case .failure(let error): exchanges[index].error = error.localizedDescription
            }
        }
    }
}

/// One question (right, like a sent message) and its answer with sources.
private struct ExchangeView: View {
    let exchange: AskView.Exchange
    var showsTopic = false
    var canStartNewTopic = false
    var onNewTopic: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(exchange.question)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .foregroundStyle(.white)
                .background(.tint, in: .rect(cornerRadius: 20))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 48)

            if showsTopic, let topic = exchange.result?.followUpTopic {
                FollowUpLine(topic: topic, onNewTopic: canStartNewTopic ? onNewTopic : nil)
            }
            if let result = exchange.result {
                AnswerCard(result: result)
            } else if let error = exchange.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Searching your conversations…").foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// "↪ Following up on: next meeting · New topic", under a follow-up question.
/// New topic asks the question again on its own, for when Ask guessed the topic wrong.
private struct FollowUpLine: View {
    let topic: String
    /// nil on older questions: later follow-ups already built on them.
    let onNewTopic: (() -> Void)?

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.turn.down.right")
                .accessibilityHidden(true)
            Text("Following up on: \(topic)")
                .lineLimit(1)
                .truncationMode(.tail)
            if let onNewTopic {
                Text("·").accessibilityHidden(true)
                Button("New topic", action: onNewTopic)
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44)               // HIG minimum tap target
                    .accessibilityHint("Asks this question again on its own, without the earlier questions.")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .contain)
    }
}

/// "Today 11:30 AM", "Yesterday", "Wednesday".
enum AskTimeLabel {
    static func format(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today \(date.formatted(date: .omitted, time: .shortened))" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.wide))
    }
}

extension Conversation {
    /// What Ask suggestions need: confirmed names only (never "Speaker 2" or "Maya?").
    var askSuggestionSource: AskSuggestions.Source {
        let people = speakerKeys.compactMap { speakerNames[$0] }
            .filter { $0.caseInsensitiveCompare("Me") != .orderedSame }
        return .init(id: id, title: title, startedAt: startedAt, place: placeName, people: people,
                     topics: topics, tasks: taskItems)
    }
}

private struct SuggestionsHeader: View {
    var title = "Try asking"
    var onShuffle: (() -> Void)?

    var body: some View {
        HStack {
            Label(title, systemImage: "sparkles")
                .font(.headline)
                .foregroundStyle(.secondary)
            Spacer()
            if let onShuffle {
                Button("Shuffle", systemImage: "shuffle", action: onShuffle)
                    .labelStyle(.titleOnly)
                    .font(.subheadline)
            }
        }
    }
}

private struct SuggestionsFooter: View {
    var body: some View {
        Text("Suggestions come from your recent conversations. Answers are generated on this iPhone, with sources.")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.top, 8)
    }
}

/// Layout A: four questions, each with a small "why" line.
private struct SuggestionsView: View {
    let suggestions: [AskSuggestions.Suggestion]
    var onShuffle: (() -> Void)?
    let onTap: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SuggestionsHeader(onShuffle: onShuffle)
            ForEach(suggestions) { suggestion in
                Button {
                    onTap(suggestion.question)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(suggestion.question)
                        if !suggestion.context.isEmpty {
                            Text(suggestion.context)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .multilineTextAlignment(.leading)
                }
                .buttonStyle(.glass)
                .accessibilityHint(suggestion.context)
            }
            SuggestionsFooter()
        }
    }
}

/// Layout B: rows for People, To-dos, Places and Topics.
private struct GroupedSuggestionsView: View {
    let groups: [AskSuggestions.Group]
    let onTap: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SuggestionsHeader()
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: 6) {
                    Text(group.title.uppercased())
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(group.suggestions) { suggestion in
                                Button(suggestion.question) { onTap(suggestion.question) }
                                    .buttonStyle(.glass)
                                    .accessibilityHint(suggestion.context)
                            }
                        }
                    }
                    .scrollClipDisabled()
                }
            }
            SuggestionsFooter()
        }
    }
}

/// Layout C: the latest conversations, each with a question or two.
private struct RecentCardsView: View {
    let cards: [AskSuggestions.Card]
    let fallback: [AskSuggestions.Suggestion]
    let onTap: (String) -> Void

    var body: some View {
        if cards.isEmpty {
            SuggestionsView(suggestions: fallback, onTap: onTap)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                SuggestionsHeader(title: "Pick up where you left off")
                ForEach(cards) { card in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(card.title).font(.headline)
                        Text(card.detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.bottom, 6)
                        ForEach(card.questions, id: \.self) { question in
                            Divider()
                            Button {
                                onTap(question)
                            } label: {
                                HStack {
                                    Text(question).multilineTextAlignment(.leading)
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.forward")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 9)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.tint)
                        }
                    }
                    .padding(14)
                    .background(.background.secondary, in: .rect(cornerRadius: 18))
                }
                SuggestionsFooter()
            }
        }
    }
}

private struct AnswerCard: View {
    let result: RecallResult

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Render light Markdown (*titles*, **bold**) if the model uses it.
            Text((try? AttributedString(markdown: result.answer,
                                        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                 ?? AttributedString(result.answer))
                .font(.title3)
                .textSelection(.enabled)
            if !result.scope.isEmpty {
                Label(result.scope, systemImage: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !result.sources.isEmpty {
                Text(result.isCited ? "Sources" : "Closest matches").font(.headline).padding(.top, 4)
                ForEach(result.sources) { source in
                    NavigationLink(value: source.conversationID ?? UUID()) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(source.conversationTitle).font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(source.date, format: .dateTime.weekday().hour().minute())
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Text("“\(source.text)”")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                        }
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.background.secondary, in: .rect(cornerRadius: 18))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

private struct ConversationLookupView: View {
    let id: UUID
    @Query private var storedMatches: [Conversation]
    /// Skips conversations deleted while on screen (reading one crashes SwiftData).
    private var matches: [Conversation] { storedMatches.live }

    init(id: UUID) {
        self.id = id
        _storedMatches = Query(filter: #Predicate<Conversation> { $0.id == id })
    }

    var body: some View {
        if let conversation = matches.first {
            ConversationDetailView(conversation: conversation)
        } else {
            ContentUnavailableView("Conversation deleted", systemImage: "trash")
        }
    }
}

/// Live dictation: pulsing mic, words as they're heard, cancel and keyboard.
private struct DictationBar: View {
    let dictation: DictationService
    let onCancel: () -> Void
    let onKeyboard: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Button("Cancel", systemImage: "xmark", action: onCancel)
                .labelStyle(.iconOnly)
                .frame(width: 44, height: 44)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
            HStack(spacing: 10) {
                Image(systemName: "waveform")
                    .foregroundStyle(.red)
                    .symbolEffect(.variableColor.iterative, isActive: dictation.state == .listening)
                    .scaleEffect(1 + CGFloat(dictation.level) * 0.3)
                    .animation(.smooth(duration: 0.1), value: dictation.level)
                Text(dictation.text.isEmpty ? "Listening…" : dictation.text)
                    .foregroundStyle(dictation.text.isEmpty ? .secondary : .primary)
                    .lineLimit(1...4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentTransition(.interpolate)
                    .animation(.snappy, value: dictation.text)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .glassEffect(.regular.tint(.red.opacity(0.12)), in: .rect(cornerRadius: 22))
            .accessibilityElement(children: .combine)
            .accessibilityLabel(dictation.text.isEmpty ? "Listening" : "Heard: \(dictation.text)")
            Button("Type Instead", systemImage: "keyboard", action: onKeyboard)
                .labelStyle(.iconOnly)
                .frame(width: 44, height: 44)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
        }
        .sensoryFeedback(.start, trigger: dictation.state == .listening)
    }
}
