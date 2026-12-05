import OpenMicCore
import AVFoundation
import Foundation
import Observation
import SwiftData
import UIKit
import os

// MARK: - Models

/// One all-day battery test run (Phase 0 of the roadmap).
@Model
final class BatteryTest {
    var id: UUID = UUID()
    var startedAt: Date = Date()
    var endedAt: Date?

    init(startedAt: Date = .now) { self.startedAt = startedAt }
}

/// A row in the log, written every 15 minutes (plus at start and stop).
@Model
final class BatterySample {
    var testID: UUID = UUID()
    var timestamp: Date = Date()
    /// 0...1, or -1 when iOS can't report it. iOS may round to 5% steps.
    var batteryLevel: Double = -1
    var isCharging: Bool = false
    var isListening: Bool = false
    /// Share of the test so far that the mic was actually listening, 0...1.
    var uptime: Double = 0
    var thermalState: String = "Nominal"
    var lowPowerMode: Bool = false
    /// "Off", "While Using" or "Always", and location fixes so far (battery impact check).
    var locationMode: String = "Off"
    var locationFixes: Int = 0

    init(testID: UUID) { self.testID = testID }
}

/// Anything that stopped or disturbed listening during a test.
@Model
final class InterruptionEvent {
    var testID: UUID = UUID()
    var startedAt: Date = Date()
    var endedAt: Date?
    var reason: String = ""
    /// "Resumed automatically", "You tapped Resume", "Still paused", "No pause".
    var resolution: String = "Still paused"

    init(testID: UUID, reason: String, startedAt: Date = .now) {
        self.testID = testID
        self.reason = reason
        self.startedAt = startedAt
    }

    var duration: TimeInterval? { endedAt.map { $0.timeIntervalSince(startedAt) } }
}

// MARK: - Logger

/// Logs battery level, listening uptime and interruptions every 15 minutes while a
/// test is running. Works in the background because the app stays alive through
/// the `audio` background mode while it's listening.
///
/// If iOS terminates the app mid-test, the next launch records an
/// "App was closed by iOS" event and the test continues.
@MainActor
@Observable
final class BatteryTestLogger {
    static let interval: TimeInterval = 15 * 60
    private static let activeKey = "activeBatteryTestID"

    private(set) var activeTestID: UUID?
    private(set) var lastSampleAt: Date?
    /// Supplied by the coordinator: (mode, fix count).
    var locationStatus: (@MainActor () -> (String, Int))?
    var isRunning: Bool { activeTestID != nil }

    private let container: ModelContainer
    private var context: ModelContext { container.mainContext }
    private let log = Logger(subsystem: "app.openmic", category: "battery-test")

    private var timer: Timer?
    private var testStartedAt: Date?
    private var listenedSeconds: TimeInterval = 0
    private var listeningSince: Date?
    private var openInterruption: InterruptionEvent?
    private var observers: [NSObjectProtocol] = []

    init(container: ModelContainer) {
        self.container = container
        UIDevice.current.isBatteryMonitoringEnabled = true
        observeSystemEvents()
        resumeAfterRelaunch()
    }

    // MARK: Control

    func start(isListening: Bool) {
        guard !isRunning else { return }
        let test = BatteryTest()
        context.insert(test)
        activeTestID = test.id
        testStartedAt = test.startedAt
        listenedSeconds = 0
        listeningSince = isListening ? .now : nil
        UserDefaults.standard.set(test.id.uuidString, forKey: Self.activeKey)
        sample()
        scheduleTimer()
        log.info("Battery test started")
    }

    func stop() {
        guard let id = activeTestID else { return }
        sample()
        if let test = fetchTest(id) { test.endedAt = .now }
        closeOpenInterruption(resolution: "Test stopped")
        timer?.invalidate()
        activeTestID = nil
        UserDefaults.standard.removeObject(forKey: Self.activeKey)
        try? context.save()
        log.info("Battery test stopped")
    }

    /// Called by the coordinator whenever listening starts or stops.
    func listeningChanged(_ listening: Bool, userInitiated: Bool) {
        guard isRunning else { return }
        if listening {
            if listeningSince == nil { listeningSince = .now }
            closeOpenInterruption(resolution: userInitiated ? "You tapped Resume" : "Resumed automatically")
        } else {
            if let since = listeningSince { listenedSeconds += Date.now.timeIntervalSince(since) }
            listeningSince = nil
            if !userInitiated, openInterruption == nil {
                beginInterruption("Listening stopped unexpectedly")
            }
        }
        try? context.save()
    }

    // MARK: Sampling

    private func scheduleTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }
        timer.tolerance = 30   // lets iOS batch wake-ups, saving battery
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func sample() {
        guard let id = activeTestID else { return }
        let device = UIDevice.current
        let entry = BatterySample(testID: id)
        entry.batteryLevel = Double(device.batteryLevel)
        entry.isCharging = device.batteryState == .charging || device.batteryState == .full
        entry.isListening = listeningSince != nil
        entry.uptime = currentUptime()
        entry.thermalState = Self.describe(ProcessInfo.processInfo.thermalState)
        entry.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        if let status = locationStatus?() {
            entry.locationMode = status.0
            entry.locationFixes = status.1
        }
        context.insert(entry)
        lastSampleAt = entry.timestamp
        try? context.save()
    }

    private func currentUptime() -> Double {
        guard let start = testStartedAt else { return 0 }
        let elapsed = Date.now.timeIntervalSince(start)
        guard elapsed > 1 else { return listeningSince == nil ? 0 : 1 }
        let live = listeningSince.map { Date.now.timeIntervalSince($0) } ?? 0
        return min(1, (listenedSeconds + live) / elapsed)
    }

    // MARK: Interruptions

    private func beginInterruption(_ reason: String) {
        guard let id = activeTestID else { return }
        let event = InterruptionEvent(testID: id, reason: reason)
        context.insert(event)
        openInterruption = event
    }

    private func closeOpenInterruption(resolution: String) {
        guard let event = openInterruption else { return }
        event.endedAt = .now
        event.resolution = resolution
        openInterruption = nil
    }

    private func logInstantEvent(_ reason: String) {
        guard let id = activeTestID else { return }
        let event = InterruptionEvent(testID: id, reason: reason)
        event.endedAt = event.startedAt
        event.resolution = "No pause"
        context.insert(event)
        try? context.save()
    }

    private func observeSystemEvents() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()

        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
                                            object: session, queue: .main) { [weak self] note in
            let info = note.userInfo ?? [:]
            let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt
            let reasonRaw = info[AVAudioSessionInterruptionReasonKey] as? UInt
            MainActor.assumeIsolated {
                guard let self, self.isRunning,
                      typeRaw == AVAudioSession.InterruptionType.began.rawValue,
                      self.openInterruption == nil else { return }
                self.beginInterruption(Self.describeInterruption(reasonRaw))
                try? self.context.save()
            }
        })

        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification,
                                            object: session, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            MainActor.assumeIsolated {
                guard let self, self.isRunning, let raw,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
                switch reason {
                case .newDeviceAvailable: self.logInstantEvent("Headphones or Bluetooth connected")
                case .oldDeviceUnavailable: self.logInstantEvent("Headphones or Bluetooth disconnected")
                default: break
                }
            }
        })

        observers.append(center.addObserver(forName: .NSProcessInfoPowerStateDidChange,
                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                self.logInstantEvent(ProcessInfo.processInfo.isLowPowerModeEnabled ? "Low Power Mode turned on" : "Low Power Mode turned off")
            }
        })
    }

    /// The app was terminated mid-test (memory pressure, crash, or the user swiped it away).
    private func resumeAfterRelaunch() {
        guard let raw = UserDefaults.standard.string(forKey: Self.activeKey),
              let id = UUID(uuidString: raw),
              let test = fetchTest(id), test.endedAt == nil else { return }
        activeTestID = id
        testStartedAt = test.startedAt
        let samples = (try? context.fetch(FetchDescriptor<BatterySample>(
            predicate: #Predicate { $0.testID == id }, sortBy: [SortDescriptor(\.timestamp)]))) ?? []
        if let last = samples.last {
            // Assume listening up to the last sample; the gap counts as downtime.
            listenedSeconds = last.uptime * last.timestamp.timeIntervalSince(test.startedAt)
            let event = InterruptionEvent(testID: id, reason: "App was closed by iOS", startedAt: last.timestamp)
            context.insert(event)
            openInterruption = event   // closes when listening resumes
        }
        scheduleTimer()
        sample()
    }

    private func fetchTest(_ id: UUID) -> BatteryTest? {
        try? context.fetch(FetchDescriptor<BatteryTest>(predicate: #Predicate { $0.id == id })).first
    }

    // MARK: Descriptions

    static func describe(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "Nominal"
        case .fair: "Fair"
        case .serious: "Serious"
        case .critical: "Critical"
        @unknown default: "Unknown"
        }
    }

    static func describeInterruption(_ raw: UInt?) -> String {
        guard let raw, let reason = AVAudioSession.InterruptionReason(rawValue: raw) else {
            return "Phone call, Siri or another app"
        }
        switch reason {
        case .builtInMicMuted: return "Microphone muted"
        case .routeDisconnected: return "Audio device disconnected"
        case .default: return "Phone call, Siri or another app"
        default: return "App suspended by iOS"
        }
    }

    // MARK: Export

    func csv(for testID: UUID) -> String {
        let samples = (try? context.fetch(FetchDescriptor<BatterySample>(
            predicate: #Predicate { $0.testID == testID }, sortBy: [SortDescriptor(\.timestamp)]))) ?? []
        let events = (try? context.fetch(FetchDescriptor<InterruptionEvent>(
            predicate: #Predicate { $0.testID == testID }, sortBy: [SortDescriptor(\.startedAt)]))) ?? []
        let iso = ISO8601DateFormatter()
        var rows = ["type,time,battery_percent,charging,listening,uptime_percent,thermal,low_power,location_mode,location_fixes,detail,duration_seconds,resolution"]
        for s in samples {
            let level = s.batteryLevel < 0 ? "" : String(format: "%.0f", s.batteryLevel * 100)
            rows.append(CSV.row([
                "sample", iso.string(from: s.timestamp), level, "\(s.isCharging)", "\(s.isListening)",
                String(format: "%.1f", s.uptime * 100), s.thermalState, "\(s.lowPowerMode)",
                s.locationMode, "\(s.locationFixes)", "", "", ""
            ]))
        }
        for e in events {
            let duration = e.duration.map { String(Int($0)) } ?? ""
            rows.append("event,\(iso.string(from: e.startedAt)),,,,,,,,,\(CSV.escape(e.reason)),\(duration),\(e.resolution)")
        }
        return rows.joined(separator: "\n")
    }
}
