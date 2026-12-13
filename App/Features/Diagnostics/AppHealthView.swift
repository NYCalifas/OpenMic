import OpenMicCore
import SwiftUI

/// Settings › Battery › App health: what Apple's MetricKit reported about OpenMic on this
/// iPhone (when and why iOS stopped the app, CPU and memory per day, hangs and crashes).
/// For testers: tap Share to send the reports to the developer.
struct AppHealthView: View {
    let collector: MetricKitCollector

    var body: some View {
        let log = collector.log
        List {
            if let alert = collector.alert {
                Section("New since you last looked") {
                    if alert.memoryCloses > 0 { LabeledContent("Closed for memory", value: "\(alert.memoryCloses)×") }
                    if alert.freezes > 0 { LabeledContent("Froze", value: "\(alert.freezes)×") }
                    if alert.crashes > 0 { LabeledContent("Crashed", value: "\(alert.crashes)×") }
                }
            }
            Section {
                if !log.days.isEmpty || !log.events.isEmpty {
                    LabeledContent("Summary", value: log.headline)
                }
                if let last = collector.lastReportAt {
                    LabeledContent("Last report", value: last.formatted(date: .abbreviated, time: .shortened))
                }
                ShareLink(items: collector.exportFiles()) {
                    Label("Share reports", systemImage: "square.and.arrow.up")
                }
                .disabled(log.days.isEmpty && log.events.isEmpty)
            } footer: {
                Text("iOS sends these reports once a day, and after a crash or hang on the next launch. "
                     + "They hold counts and timings only, never audio or transcripts, and stay on this iPhone unless you share them.")
            }

            if !log.days.isEmpty {
                let background = log.totalBackgroundExits.filter { $0.key.isStoppedByIOS }
                if !background.isEmpty {
                    Section("Why iOS stopped OpenMic in the background") {
                        ForEach(background.sorted { $0.value > $1.value }, id: \.key) { reason, count in
                            VStack(alignment: .leading, spacing: 2) {
                                LabeledContent(reason.title, value: "\(count)×")
                                Text(reason.meaning).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section("By day") {
                    ForEach(log.days) { DayRow(day: $0) }
                }
            }

            if !log.events.isEmpty {
                Section("Crashes, hangs and limits") {
                    ForEach(log.events) { event in
                        VStack(alignment: .leading, spacing: 2) {
                            LabeledContent(event.kind.title,
                                           value: event.date.formatted(date: .abbreviated, time: .shortened))
                            Text(event.detail).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if log.days.isEmpty && log.events.isEmpty {
                ContentUnavailableView("No reports yet", systemImage: "waveform.path.ecg",
                                       description: Text("The first daily report usually arrives about a day after installing."))
            }
        }
        .navigationTitle("App health")
        .onDisappear { collector.markSeen() }      // looked at: the Today card goes away
    }
}

private struct DayRow: View {
    let day: DailyHealth

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(day.start.formatted(date: .abbreviated, time: .omitted)).font(.headline)
            Text(stats).font(.footnote).foregroundStyle(.secondary)
            if day.stoppedByIOS > 0 {
                Text("Stopped by iOS \(day.stoppedByIOS)×").font(.footnote).foregroundStyle(.orange)
            }
            Text("\(day.deviceType) · \(day.osVersion) · \(day.appVersion)").font(.caption2).foregroundStyle(.tertiary)
        }
    }

    private var stats: String {
        func hours(_ seconds: Double?) -> String? { seconds.map { String(format: "%.1f h", $0 / 3600) } }
        return [hours(day.backgroundAudioSeconds).map { "Listening in background \($0)" },
                day.cpuSeconds.map { String(format: "CPU %.0f min", $0 / 60) },
                day.peakMemoryMB.map { String(format: "Peak memory %.0f MB", $0) }]
            .compactMap { $0 }.joined(separator: " · ")
    }
}
