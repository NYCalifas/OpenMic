import OpenMicCore
import SwiftUI

/// Quick Ask by voice (mockups W4, W5). The Watch's text input offers dictation;
/// only the text goes to the iPhone, which searches your transcripts.
struct AskView: View {
    @Environment(WatchLink.self) private var link
    @State private var question = ""
    @State private var answer: WatchAnswer?
    @State private var isAsking = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if isAsking {
                    Text("“\(question)”").font(.headline)
                    ProgressView("Searching…")
                } else if let answer {
                    Text(answer.text)
                    if let title = answer.sourceTitle {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.purple)
                            if let detail = answer.sourceDetail {
                                Text(detail).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
                    }
                    askButton("Ask again")
                } else {
                    Label("Ask OpenMic", systemImage: "sparkles").foregroundStyle(.purple).font(.headline)
                    Text("For example: “What did Maya say about the budget?”")
                        .font(.footnote).foregroundStyle(.secondary)
                    askButton("Ask")
                }
                if let notice = link.notice {
                    Text(notice).font(.footnote).foregroundStyle(.orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Ask")
    }

    private func askButton(_ title: String) -> some View {
        TextFieldLink(prompt: Text("Ask about your day")) {
            Label(title, systemImage: "mic.fill")
        } onSubmit: { text in
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            question = trimmed
            Task { await run(trimmed) }
        }
        .tint(.purple)
    }

    private func run(_ text: String) async {
        isAsking = true
        answer = nil
        answer = await link.ask(text)
        isAsking = false
    }
}
