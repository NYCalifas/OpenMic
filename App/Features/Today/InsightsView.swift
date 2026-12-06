import Charts
import OpenMicCore
import SwiftData
import SwiftUI

/// Talk-time insights, opened from the "Talk time today" tile: today, all time,
/// a 7- or 30-day chart, and who you talk with and where.
struct InsightsView: View {
    @Environment(RecordingCoordinator.self) private var coordinator
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Conversation.startedAt, order: .reverse) private var storedConversations: [Conversation]
    /// Skips conversations deleted while on screen (reading one crashes SwiftData).
    private var conversations: [Conversation] { storedConversations.live }
    @State private var range = 7
    @State private var breakdown = Breakdown.people

    enum Breakdown: String, CaseIterable, Identifiable {
        case people = "People", places = "Places"
        var id: Self { self }
    }

    struct Slice: Identifiable {
        let name: String
        let seconds: TimeInterval
        var id: String { name }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        StatTile(value: ledger.seconds(on: .now).compactDuration, label: "Today", symbol: "sun.max")
                        StatTile(value: ledger.total.compactDuration, label: "All time", symbol: "infinity")
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                } footer: {
                    Text("All-time talk time keeps counting even after old conversations are deleted.")
                }

                Section {
                    Picker("Range", selection: $range.animation()) {
                        Text("7 Days").tag(7)
                        Text("30 Days").tag(30)
                    }
                    .pickerStyle(.segmented)
                    Chart(days, id: \.day) { entry in
                        BarMark(x: .value("Day", entry.day, unit: .day),
                                y: .value("Minutes", entry.seconds / 60))
                            .foregroundStyle(Calendar.current.isDateInToday(entry.day) ? Color.accentColor : Color.accentColor.opacity(0.5))
                            .cornerRadius(4)
                    }
                    .chartYAxisLabel("min")
                    .chartXAxis {
                        AxisMarks(values: .stride(by: .day, count: range == 7 ? 1 : 7)) {
                            AxisValueLabel(format: range == 7 ? .dateTime.weekday(.narrow) : .dateTime.month(.abbreviated).day())
                        }
                    }
                    .frame(height: 180)
                    .accessibilityLabel("Talk time per day, last \(range) days")
                    LabeledContent("Daily average", value: (days.map(\.seconds).reduce(0, +) / Double(max(1, range))).compactDuration)
                } header: {
                    Text("Talk time")
                }

                Section {
                    Picker("Breakdown", selection: $breakdown.animation()) {
                        ForEach(Breakdown.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if slices.isEmpty {
                        Text(breakdown == .people ? "Name speakers in a conversation to see who you talk with."
                                                  : "Turn on location tagging to see where you talk.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Chart(slices.prefix(6)) { slice in
                            SectorMark(angle: .value("Time", slice.seconds), innerRadius: .ratio(0.6), angularInset: 1.5)
                                .foregroundStyle(by: .value("Name", slice.name))
                                .cornerRadius(3)
                        }
                        .frame(height: 180)
                        ForEach(slices.prefix(8)) { slice in
                            LabeledContent(slice.name, value: slice.seconds.compactDuration)
                        }
                    }
                } header: {
                    Text(breakdown == .people ? "Who you talk with" : "Where you talk")
                } footer: {
                    Text("From the last 30 days of conversations on this iPhone.")
                }
            }
            .navigationTitle("Insights")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
    }

    private var ledger: TalkTimeLedger { coordinator.talkTimeLedger }

    private var days: [(day: Date, seconds: TimeInterval)] {
        // Today isn't in the ledger until conversations finish processing; use live data for it.
        var result = ledger.lastDays(range)
        if let last = result.indices.last {
            let live = conversations.filter { Calendar.current.isDateInToday($0.startedAt) }.reduce(0) { $0 + $1.duration }
            result[last].seconds = max(result[last].seconds, live)
        }
        return result
    }

    private var recent: [Conversation] {
        let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: .now) ?? .distantPast
        return conversations.filter { $0.startedAt >= cutoff }
    }

    private var slices: [Slice] {
        var totals: [String: TimeInterval] = [:]
        switch breakdown {
        case .people:
            for conversation in recent {
                for segment in conversation.segments {
                    guard let key = segment.speakerKey else { continue }
                    let name = conversation.speakerName(for: key)
                    // Unnamed speakers are grouped so the parts add up to the total.
                    let label = name.hasPrefix("Speaker ") ? "Others" : name
                    totals[label, default: 0] += max(0, segment.endedAt.timeIntervalSince(segment.startedAt))
                }
            }
        case .places:
            for conversation in recent {
                guard let place = conversation.placeName else { continue }
                totals[place, default: 0] += conversation.duration
            }
        }
        return totals.map { Slice(name: $0.key, seconds: $0.value) }.sorted { $0.seconds > $1.seconds }
    }
}
