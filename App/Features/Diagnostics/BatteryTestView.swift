import Charts
import SwiftData
import SwiftUI

/// Phase 0 results: is all-day listening viable on this iPhone?
/// Goal from the plan: ≤ 20% battery per 12 hours with ≥ 95% listening uptime.
struct BatteryTestView: View {
    @Environment(RecordingCoordinator.self) private var coordinator
    @Query(sort: \BatteryTest.startedAt, order: .reverse) private var tests: [BatteryTest]

    var body: some View {
        let logger = coordinator.batteryLogger
        List {
            Section {
                if logger.isRunning {
                    Button("Stop test", systemImage: "stop.circle", role: .destructive) { logger.stop() }
                } else {
                    Button("Start a battery test", systemImage: "battery.100percent.bolt") {
                        logger.start(isListening: coordinator.isRecording)
                    }
                }
            } footer: {
                Text("Logs battery, listening uptime and interruptions every 15 minutes. Unplug, start listening, and use your iPhone normally for a full day.")
            }

            if let test = tests.first {
                BatteryTestResults(test: test, csv: logger.csv(for: test.id))
            } else {
                ContentUnavailableView("No tests yet", systemImage: "battery.50percent",
                                       description: Text("Start a test to measure OpenMic's battery use."))
            }
        }
        .navigationTitle("Battery test")
    }
}

private struct BatteryTestResults: View {
    let test: BatteryTest
    let csv: String
    @Query private var samples: [BatterySample]
    @Query private var events: [InterruptionEvent]

    init(test: BatteryTest, csv: String) {
        self.test = test
        self.csv = csv
        let id = test.id
        _samples = Query(filter: #Predicate<BatterySample> { $0.testID == id }, sort: \.timestamp)
        _events = Query(filter: #Predicate<InterruptionEvent> { $0.testID == id }, sort: \.startedAt)
    }

    private var known: [BatterySample] { samples.filter { $0.batteryLevel >= 0 && !$0.isCharging } }
    private var drop: Double? {
        guard let first = known.first, let last = known.last, first !== last else { return nil }
        return (first.batteryLevel - last.batteryLevel) * 100
    }
    private var hours: Double {
        guard let first = samples.first, let last = samples.last else { return 0 }
        return last.timestamp.timeIntervalSince(first.timestamp) / 3600
    }
    private var per12h: Double? {
        guard let drop, hours >= 0.5 else { return nil }
        return drop / hours * 12
    }
    private var pauses: [InterruptionEvent] { events.filter { $0.resolution != "No pause" } }

    var body: some View {
        Section {
            HStack(spacing: 10) {
                Tile(value: per12h.map { String(format: "%.0f%%", $0) } ?? "—", label: "Battery per 12 h",
                     good: per12h.map { $0 <= 20 })
                Tile(value: samples.last.map { String(format: "%.1f%%", $0.uptime * 100) } ?? "—",
                     label: "Listening uptime", good: samples.last.map { $0.uptime >= 0.95 })
                Tile(value: "\(pauses.count)", label: "Interruptions", good: nil)
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        } header: {
            Text("\(test.startedAt.formatted(date: .abbreviated, time: .shortened)) · \(String(format: "%.1f", hours)) h\(test.endedAt == nil ? " · running" : "")")
        } footer: {
            Text("Goal: 20% or less per 12 hours, 95% or more uptime. Time spent charging is excluded.")
        }

        if samples.count >= 2 {
            Section("Battery level") {
                Chart {
                    ForEach(pauses) { event in
                        RectangleMark(xStart: .value("Paused", event.startedAt),
                                      xEnd: .value("Resumed", event.endedAt ?? .now))
                            .foregroundStyle(.orange.opacity(0.25))
                    }
                    ForEach(samples.filter { $0.batteryLevel >= 0 }) { sample in
                        LineMark(x: .value("Time", sample.timestamp),
                                 y: .value("Battery", sample.batteryLevel * 100))
                            .interpolationMethod(.monotone)
                    }
                }
                .chartYScale(domain: 0...100)
                .chartYAxisLabel("%")
                .frame(height: 180)
                .accessibilityLabel("Battery level over the test. Orange bands show when listening was paused.")
            }
        }

        if !events.isEmpty {
            Section("Interruptions") {
                ForEach(events) { event in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(event.reason)
                            Text(detail(event)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(event.startedAt, format: .dateTime.hour().minute())
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        }

        Section("Log") {
            ForEach(samples.reversed()) { s in
                HStack {
                    Text(s.timestamp, format: .dateTime.hour().minute()).frame(width: 72, alignment: .leading)
                    Text(s.batteryLevel < 0 ? "—" : String(format: "%.0f%%", s.batteryLevel * 100)).frame(width: 52, alignment: .leading)
                    Text(String(format: "%.1f%%", s.uptime * 100)).frame(width: 64, alignment: .leading)
                    Spacer()
                    if s.isCharging { Image(systemName: "bolt.fill").foregroundStyle(.green) }
                    Text(s.thermalState).foregroundStyle(.secondary)
                }
                .font(.subheadline.monospacedDigit())
            }
            ShareLink(item: csv, subject: Text("OpenMic battery test"),
                      preview: SharePreview("OpenMic battery test (CSV)")) {
                Label("Export CSV", systemImage: "square.and.arrow.up")
            }
        }
    }

    private func detail(_ event: InterruptionEvent) -> String {
        guard let duration = event.duration else { return event.resolution }
        if event.resolution == "No pause" { return "No pause" }
        return "Paused \(duration.compactDuration) · \(event.resolution)"
    }
}

private struct Tile: View {
    let value: String
    let label: String
    let good: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(value).font(.title2.bold()).monospacedDigit()
                if let good {
                    Image(systemName: good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(good ? .green : .orange)
                        .accessibilityLabel(good ? "Meets goal" : "Misses goal")
                }
            }
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.background, in: .rect(cornerRadius: 20))
    }
}
