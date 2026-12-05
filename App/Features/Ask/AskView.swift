import SwiftData
import SwiftUI

/// "Ask your day" — natural-language recall over everything transcribed.
/// Lives in the Search-role tab, so the search field sits in the Liquid Glass tab bar.
struct AskView: View {
    @Environment(RecordingCoordinator.self) private var coordinator
    @Environment(\.modelContext) private var context
    @State private var query = ""
    @State private var askedQuestion = ""
    @State private var result: RecallResult?
    @State private var isThinking = false
    @State private var error: String?

    private let suggestions = [
        "When is my dentist appointment?",
        "What did Daniel agree to do?",
        "What book did Maya recommend?",
        "What were my to-dos from today?",
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if isThinking {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Searching your conversations…").foregroundStyle(.secondary)
                        }
                        .padding(.top, 40)
                        .frame(maxWidth: .infinity)
                    } else if let result {
                        AnswerCard(question: askedQuestion, result: result)
                    } else {
                        SuggestionsView(suggestions: suggestions) { ask($0) }
                    }

                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
                .padding()
            }
            .navigationTitle("Ask")
            .searchable(text: $query, prompt: "Ask about your conversations")
            .onSubmit(of: .search) { ask(query) }
            .navigationDestination(for: UUID.self) { id in
                ConversationLookupView(id: id)
            }
        }
    }

    private func ask(_ question: String) {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        query = trimmed
        askedQuestion = trimmed
        error = nil
        isThinking = true
        Task {
            defer { isThinking = false }
            do {
                result = try await coordinator.makeRecallEngine().ask(trimmed)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct SuggestionsView: View {
    let suggestions: [String]
    let onTap: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Try asking", systemImage: "sparkles")
                .font(.headline)
                .foregroundStyle(.secondary)
            ForEach(suggestions, id: \.self) { suggestion in
                Button(suggestion) { onTap(suggestion) }
                    .buttonStyle(.glass)
            }
            Text("Answers are generated on this iPhone from your own transcripts, with sources.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 8)
        }
    }
}

private struct AnswerCard: View {
    let question: String
    let result: RecallResult

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(question)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Text(result.answer)
                .font(.title3)
                .textSelection(.enabled)

            if !result.sources.isEmpty {
                Text("Sources").font(.headline).padding(.top, 4)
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
    @Query private var matches: [Conversation]

    init(id: UUID) {
        self.id = id
        _matches = Query(filter: #Predicate<Conversation> { $0.id == id })
    }

    var body: some View {
        if let conversation = matches.first {
            ConversationDetailView(conversation: conversation)
        } else {
            ContentUnavailableView("Conversation deleted", systemImage: "trash")
        }
    }
}
