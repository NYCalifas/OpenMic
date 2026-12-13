import Foundation
import MetricKit
import Observation
import OpenMicCore
import os

/// Collects Apple's MetricKit reports so we can see, on a tester's iPhone, when and why iOS
/// stopped OpenMic, plus daily CPU, memory and background-audio time, hangs and crashes.
///
/// - Daily metrics (MXMetricPayload) arrive at most once a day, for the previous day.
/// - Diagnostics (crashes, hangs, CPU and disk-write exceptions, slow launches) arrive on the
///   next launch after they happen.
/// - Reports stay on this iPhone (App Support/Diagnostics). They hold counts, durations and
///   call stacks, never audio or transcript text. The user can share an export from
///   Settings › App health.
///
/// Harvey (2026-12-09): diagnose first on Lana's iPhone 15 Pro, then propose targeted fixes.
@MainActor
@Observable
final class MetricKitCollector {
    private(set) var log = HealthLog()
    private(set) var lastReportAt: Date?
    /// Reports the user had seen when they last dismissed the Today card or left App health.
    private(set) var seen: HealthSeen?
    /// New memory closes, freezes and crashes for the card on Today (nil = nothing new).
    var alert: HealthAlert? { log.alert(after: seen) }

    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let subscriber = Subscriber()
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let logger = Logger(subsystem: "app.openmic", category: "metrickit")
    private static let rawFileLimit = 40

    static let seenKey = "appHealthSeen"

    /// Built after the first unlock (AppSession), so the settings below are readable.
    init(directory: URL = URL.applicationSupportDirectory.appending(path: "Diagnostics", directoryHint: .isDirectory),
         defaults: UserDefaults = .standard) {
        self.directory = directory
        self.defaults = defaults
        seen = (defaults.data(forKey: Self.seenKey)).flatMap { try? JSONDecoder().decode(HealthSeen.self, from: $0) }
        load()
    }

    /// A problem OpenMic found itself (an unexpected close, see `RunMonitor`).
    func recordFound(_ event: HealthEvent) {
        record(days: [], events: [event], raw: [], prefix: "")
    }

    /// Hides the Today card until iOS reports a new problem.
    func markSeen() {
        let mark = log.seenMark
        guard mark != seen else { return }
        seen = mark
        defaults.set(try? JSONEncoder().encode(mark), forKey: Self.seenKey)
    }

    /// Subscribe and pick up anything iOS delivered while we weren't listening.
    func start() {
        subscriber.onMetrics = { [weak self] days, raw in
            Task { @MainActor in self?.record(days: days, events: [], raw: raw, prefix: "metrics") }
        }
        subscriber.onDiagnostics = { [weak self] events, raw in
            Task { @MainActor in self?.record(days: [], events: events, raw: raw, prefix: "diagnostics") }
        }
        MXMetricManager.shared.add(subscriber)
        let manager = MXMetricManager.shared
        let pastDays = manager.pastPayloads.map(Subscriber.daily(from:))
        let pastEvents = manager.pastDiagnosticPayloads.flatMap(Subscriber.events(from:))
        if !pastDays.isEmpty || !pastEvents.isEmpty {
            record(days: pastDays, events: pastEvents, raw: [], prefix: "")
        }
    }

    /// Files to share: the summary CSV, the summary JSON and every raw MetricKit payload kept.
    func exportFiles() -> [URL] {
        let csvURL = FileManager.default.temporaryDirectory.appending(path: "OpenMic-app-health.csv")
        try? Data(log.csv().utf8).write(to: csvURL, options: .atomic)
        let raw = (try? FileManager.default.contentsOfDirectory(at: rawDirectory, includingPropertiesForKeys: nil)) ?? []
        return [csvURL, summaryURL].filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
            + raw.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    // MARK: Storage

    private var summaryURL: URL { directory.appending(path: "app-health.json") }
    private var rawDirectory: URL { directory.appending(path: "MetricKit", directoryHint: .isDirectory) }

    private func record(days: [DailyHealth], events: [HealthEvent], raw: [Data], prefix: String) {
        log.add(days: days)
        log.add(events: events)
        lastReportAt = .now
        let stopped = days.map(\.stoppedByIOS).reduce(0, +)
        logger.info("MetricKit: \(days.count) day(s), \(events.count) diagnostic(s), stopped by iOS \(stopped)×")
        save(raw: raw, prefix: prefix)
    }

    private func load() {
        guard let data = try? Data(contentsOf: summaryURL),
              let saved = try? JSONDecoder().decode(HealthLog.self, from: data) else { return }
        log = saved
    }

    private func save(raw: [Data], prefix: String) {
        let manager = FileManager.default
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        do {
            try manager.createDirectory(at: rawDirectory, withIntermediateDirectories: true, attributes: protection)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(log).write(to: summaryURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            let stamp = Date.now.formatted(.iso8601).replacingOccurrences(of: ":", with: "-")
            for (index, data) in raw.enumerated() {
                let url = rawDirectory.appending(path: "\(stamp)-\(prefix)-\(index).json")
                try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
            // Keep the newest raw payloads only.
            let files = try manager.contentsOfDirectory(at: rawDirectory, includingPropertiesForKeys: nil)
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
            for old in files.dropFirst(Self.rawFileLimit) { try? manager.removeItem(at: old) }
        } catch {
            logger.error("Couldn't save MetricKit report: \(error.localizedDescription, privacy: .public)")
        }
    }
}

// MARK: - MetricKit subscriber

/// MetricKit calls these on its own queue. Payloads are converted right away into Sendable
/// values (and raw JSON) before crossing to the main actor.
private final class Subscriber: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    var onMetrics: (@Sendable ([DailyHealth], [Data]) -> Void)?
    var onDiagnostics: (@Sendable ([HealthEvent], [Data]) -> Void)?

    func didReceive(_ payloads: [MXMetricPayload]) {
        onMetrics?(payloads.map(Self.daily(from:)), payloads.map { $0.jsonRepresentation() })
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        onDiagnostics?(payloads.flatMap(Self.events(from:)), payloads.map { $0.jsonRepresentation() })
    }

    static func daily(from payload: MXMetricPayload) -> DailyHealth {
        let exits = payload.applicationExitMetrics
        let fg = exits?.foregroundExitData
        let bg = exits?.backgroundExitData
        var foreground: [ExitReason: Int] = [:]
        if let fg {
            foreground = [.normal: fg.cumulativeNormalAppExitCount,
                          .memoryLimit: fg.cumulativeMemoryResourceLimitExitCount,
                          .badAccess: fg.cumulativeBadAccessExitCount,
                          .abnormal: fg.cumulativeAbnormalExitCount,
                          .illegalInstruction: fg.cumulativeIllegalInstructionExitCount,
                          .watchdog: fg.cumulativeAppWatchdogExitCount]
        }
        var background: [ExitReason: Int] = [:]
        if let bg {
            background = [.normal: bg.cumulativeNormalAppExitCount,
                          .memoryLimit: bg.cumulativeMemoryResourceLimitExitCount,
                          .cpuLimit: bg.cumulativeCPUResourceLimitExitCount,
                          .memoryPressure: bg.cumulativeMemoryPressureExitCount,
                          .badAccess: bg.cumulativeBadAccessExitCount,
                          .abnormal: bg.cumulativeAbnormalExitCount,
                          .illegalInstruction: bg.cumulativeIllegalInstructionExitCount,
                          .watchdog: bg.cumulativeAppWatchdogExitCount,
                          .lockedFile: bg.cumulativeSuspendedWithLockedFileExitCount,
                          .backgroundTaskTimeout: bg.cumulativeBackgroundTaskAssertionTimeoutExitCount]
        }
        let meta = payload.metaData
        let times = payload.applicationTimeMetrics
        return DailyHealth(
            start: payload.timeStampBegin, end: payload.timeStampEnd,
            foregroundExits: foreground, backgroundExits: background,
            cpuSeconds: payload.cpuMetrics?.cumulativeCPUTime.converted(to: .seconds).value,
            peakMemoryMB: payload.memoryMetrics?.peakMemoryUsage.converted(to: .megabytes).value,
            foregroundSeconds: times?.cumulativeForegroundTime.converted(to: .seconds).value,
            backgroundSeconds: times?.cumulativeBackgroundTime.converted(to: .seconds).value,
            backgroundAudioSeconds: times?.cumulativeBackgroundAudioTime.converted(to: .seconds).value,
            appVersion: "\(payload.latestApplicationVersion)\(meta.map { " (\($0.applicationBuildVersion))" } ?? "")",
            osVersion: meta?.osVersion ?? "",
            deviceType: meta?.deviceType ?? "")
    }

    static func events(from payload: MXDiagnosticPayload) -> [HealthEvent] {
        let date = payload.timeStampEnd
        func make(_ kind: HealthEvent.Kind, _ detail: String, _ meta: MXMetaData) -> HealthEvent {
            HealthEvent(kind: kind, date: date, detail: detail,
                        appVersion: meta.applicationBuildVersion, osVersion: meta.osVersion, deviceType: meta.deviceType)
        }
        func seconds(_ value: Measurement<UnitDuration>) -> String {
            String(format: "%.1f s", value.converted(to: .seconds).value)
        }
        var events: [HealthEvent] = []
        for crash in payload.crashDiagnostics ?? [] {
            let parts = [crash.exceptionType.map { "exception \($0)" },
                         crash.exceptionCode.map { "code \($0)" },
                         crash.signal.map { "signal \($0)" },
                         crash.terminationReason].compactMap { $0 }
            events.append(make(.crash, parts.joined(separator: ", "), crash.metaData))
        }
        for hang in payload.hangDiagnostics ?? [] {
            events.append(make(.hang, "Main thread blocked \(seconds(hang.hangDuration))", hang.metaData))
        }
        for cpu in payload.cpuExceptionDiagnostics ?? [] {
            events.append(make(.cpuException,
                               "\(seconds(cpu.totalCPUTime)) CPU in \(seconds(cpu.totalSampledTime))", cpu.metaData))
        }
        for disk in payload.diskWriteExceptionDiagnostics ?? [] {
            let mb = disk.totalWritesCaused.converted(to: .megabytes).value
            events.append(make(.diskWrite, String(format: "%.0f MB written", mb), disk.metaData))
        }
        for launch in payload.appLaunchDiagnostics ?? [] {
            events.append(make(.slowLaunch, "Launch took \(seconds(launch.launchDuration))", launch.metaData))
        }
        return events
    }
}
