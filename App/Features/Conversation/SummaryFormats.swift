import OpenMicCore
import SwiftUI

// Summary layouts by conversation type: meeting minutes and "the Gist".
// Both build on format A (one idea per line, labeled bullets) and keep the dotted
// tap-to-source links on every line.

/// "Meeting · from your calendar". Tap to summarize the conversation as another type.
/// A control, so it uses Liquid Glass (content cards stay solid for readability).
struct ConversationKindBadge: View {
    let kind: ConversationKind
    let reason: String?
    let isUpdating: Bool
    let onChange: (ConversationKind) -> Void

    var body: some View {
        Menu {
            Section("Summarize this conversation as") {
                ForEach(ConversationKind.allCases) { option in
                    Button {
                        if option != kind { onChange(option) }
                    } label: {
                        if option == kind {
                            Label(option.formatName, systemImage: "checkmark")
                        } else {
                            Label(option.formatName, systemImage: option.symbol)
                        }
                    }
                }
            }
            Section("Coming later") {
                Button("Phone call", systemImage: "phone") {}.disabled(true)
                Button("Lecture or class", systemImage: "graduationcap") {}.disabled(true)
            }
            Section("OpenMic picks the type from your calendar, start and closing words, who spoke, the length and where.") {}
        } label: {
            HStack(spacing: 6) {
                Image(systemName: kind.symbol)
                Text(kind.title).fontWeight(.semibold)
                if isUpdating {
                    ProgressView().controlSize(.mini)
                } else if let reason {
                    Text("· \(reason)").foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .foregroundStyle(kind.tint)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .glassEffect(.regular.tint(kind.tint.opacity(0.15)).interactive(), in: .capsule)
        }
        .disabled(isUpdating)
        .accessibilityLabel("Conversation type: \(kind.title)")
        .accessibilityHint("Changes how this conversation is summarized")
    }
}

extension ConversationKind {
    var tint: Color { self == .meeting ? .blue : .green }
}

/// Small uppercase section title inside the summary card ("DECISIONS").
struct SummarySectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .padding(.top, 6)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Bulleted, source-linked lines.
struct SourcedBullets: View {
    let items: [SourcedText]
    var trailing: (SourcedText) -> String? = { _ in nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items) { item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "•").accessibilityHidden(true)
                    if let extra = trailing(item) {
                        Text("\(Text(SourceLink.sentence(item))) \(Text("· \(extra)").foregroundStyle(.secondary).font(.subheadline))")
                    } else {
                        Text(SourceLink.sentence(item))
                    }
                }
            }
        }
    }
}

/// Industry-standard minutes: when, where, attendees, purpose, discussion,
/// decisions, open questions, next meeting. Action items are the to-dos below.
struct MeetingMinutesView: View {
    let conversation: Conversation

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
                row("When", when)
                if let place = conversation.calendarLocation ?? conversation.placeName { row("Where", place) }
                if !attendees.isEmpty { row("Attendees", attendees.joined(separator: ", ")) }
                if let purpose = conversation.notes(.purpose).first {
                    GridRow {
                        Text("Purpose").foregroundStyle(.secondary)
                        Text(SourceLink.sentence(purpose))
                    }
                }
            }
            .font(.subheadline)
            if !conversation.summaryItems.isEmpty {
                SummarySectionTitle("Discussion")
                SummaryBlocksView(items: conversation.summaryItems)
            }
            // Decisions and follow-ups are in the Outcomes card.
            section(.openQuestion)
            if let next = conversation.notes(.nextMeeting).first {
                SummarySectionTitle(SummarySection.nextMeeting.title)
                Text(SourceLink.sentence(next))
            }
        }
        .tint(.primary)
    }

    @ViewBuilder private func section(_ section: SummarySection) -> some View {
        let items = conversation.notes(section)
        if !items.isEmpty {
            SummarySectionTitle(section.title)
            SourcedBullets(items: items)
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value)
        }
    }

    private var when: String {
        let start = conversation.calendarStart ?? conversation.startedAt
        let end = conversation.calendarEnd ?? conversation.endedAt
        return start.formatted(date: .abbreviated, time: .shortened) + "–" + end.formatted(date: .omitted, time: .shortened)
            + " · " + conversation.duration.compactDuration
    }

    /// People who spoke (named ones) plus whoever the calendar invited.
    private var attendees: [String] {
        var names: [String] = []
        for key in conversation.speakerKeys {
            guard let name = conversation.speakerNames[key] else { continue }
            names.append(name == "Me" ? "You" : name)
        }
        for name in conversation.calendarAttendees where !names.contains(where: { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
            names.append(name)
        }
        return names
    }
}

/// Everyday conversations: the gist, worth remembering, follow-ups.
/// Promises are the to-dos below.
struct GistView: View {
    let conversation: Conversation
    /// False when the Outcomes card shows them instead.
    var showsFollowUps = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !conversation.summaryItems.isEmpty {
                SummarySectionTitle("The gist")
                SummaryBlocksView(items: conversation.summaryItems)
            }
            let remember = conversation.notes(.remember)
            if !remember.isEmpty {
                SummarySectionTitle(SummarySection.remember.title)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(remember) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: (item.category ?? .other).symbol)
                                .foregroundStyle(.secondary)
                                .frame(width: 20)
                                .accessibilityHidden(true)
                            Text(SourceLink.sentence(item))
                        }
                    }
                }
            }
            let followUps = showsFollowUps ? conversation.notes(.followUp) : []
            if !followUps.isEmpty {
                SummarySectionTitle(SummarySection.followUp.title)
                SourcedBullets(items: followUps) { item in
                    item.date.map { "around " + $0.formatted(.dateTime.month(.abbreviated).day()) }
                }
            }
        }
        .tint(.primary)
    }
}

extension SummaryLayout {
    /// Plain-text minutes / gist for Share.
    @MainActor static func shareText(for conversation: Conversation) -> String {
        let summary = conversation.summaryItems.isEmpty ? conversation.summary : plainText(conversation.summaryItems)
        guard let kind = conversation.kind else { return summary }
        var parts: [String] = []
        func bullets(_ section: SummarySection) {
            let items = conversation.notes(section)
            if !items.isEmpty { parts.append(section.title + ":\n" + items.map { "• " + $0.text }.joined(separator: "\n")) }
        }
        switch kind {
        case .meeting:
            if let purpose = conversation.notes(.purpose).first { parts.append("Purpose: " + purpose.text) }
            if !summary.isEmpty { parts.append("Discussion:\n" + summary) }
            bullets(.decision)
            bullets(.followUp)
            bullets(.openQuestion)
            if let next = conversation.notes(.nextMeeting).first { parts.append("Next meeting: " + next.text) }
        case .everyday:
            if !summary.isEmpty { parts.append(summary) }
            bullets(.remember)
            bullets(.followUp)
        }
        return parts.joined(separator: "\n\n")
    }
}
