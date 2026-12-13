import Foundation

/// What Apple's MetricKit reports about OpenMic on this iPhone, in plain words.
///
/// Harvey (2026-12-09): diagnose before changing anything. MetricKit is how iOS tells an app
/// why it was stopped (memory limit, CPU limit, watchdog, …), how much CPU and memory it used
/// and when it hung. The app copies each payload into these types; everything here is pure
/// so it can be tested on Linux. Nothing leaves the iPhone unless the user shares the export.
public enum ExitReason: String, Codable, CaseIterable, Sendable {
    case normal
    case memoryLimit
    case memoryPressure
    case cpuLimit
    case watchdog
    case lockedFile
    case backgroundTaskTimeout
    case badAccess
    case illegalInstruction
    case abnormal

    /// Short label for lists.
    public var title: String {
        switch self {
        case .normal: "Closed normally"
        case .memoryLimit: "Used too much memory"
        case .memoryPressure: "Closed to free memory"
        case .cpuLimit: "Used too much CPU"
        case .watchdog: "Took too long to respond"
        case .lockedFile: "Held a locked file"
        case .backgroundTaskTimeout: "Background task ran too long"
        case .badAccess: "Crash (bad memory access)"
        case .illegalInstruction: "Crash (illegal instruction)"
        case .abnormal: "Crash (other)"
        }
    }

    /// One line on what it means for OpenMic.
    public var meaning: String {
        switch self {
        case .normal: "The user or iOS closed the app the usual way."
        case .memoryLimit: "iOS stopped OpenMic for going over its memory limit (jetsam)."
        case .memoryPressure: "iOS closed OpenMic to give memory to other apps. Common in the background."
        case .cpuLimit: "iOS stopped OpenMic for using the CPU too long in the background."
        case .watchdog: "OpenMic didn't respond in time (launch, resume or a background task)."
        case .lockedFile: "OpenMic kept a database or file locked while suspended."
        case .backgroundTaskTimeout: "A background task didn't finish before iOS's deadline."
        case .badAccess: "A crash. It also appears in TestFlight crash reports."
        case .illegalInstruction: "A crash, usually a Swift runtime trap."
        case .abnormal: "A crash or abort with no more specific reason."
        }
    }

    /// True when iOS (not the user, not a code crash) stopped the app. These are the ones
    /// TestFlight crash reports miss.
    public var isStoppedByIOS: Bool {
        switch self {
        case .memoryLimit, .memoryPressure, .cpuLimit, .watchdog, .lockedFile, .backgroundTaskTimeout: true
        case .normal, .badAccess, .illegalInstruction, .abnormal: false
        }
    }
}

/// One day of metrics (MetricKit sends at most one MXMetricPayload a day).
public struct DailyHealth: Codable, Equatable, Sendable, Identifiable {
    public var start: Date
    public var end: Date
    public var foregroundExits: [ExitReason: Int]
    public var backgroundExits: [ExitReason: Int]
    public var cpuSeconds: Double?
    public var peakMemoryMB: Double?
    public var foregroundSeconds: Double?
    public var backgroundSeconds: Double?
    public var backgroundAudioSeconds: Double?
    public var appVersion: String
    public var osVersion: String
    public var deviceType: String

    public var id: Date { start }

    public init(start: Date, end: Date,
                foregroundExits: [ExitReason: Int] = [:], backgroundExits: [ExitReason: Int] = [:],
                cpuSeconds: Double? = nil, peakMemoryMB: Double? = nil,
                foregroundSeconds: Double? = nil, backgroundSeconds: Double? = nil, backgroundAudioSeconds: Double? = nil,
                appVersion: String = "", osVersion: String = "", deviceType: String = "") {
        self.start = start
        self.end = end
        self.foregroundExits = foregroundExits.filter { $0.value > 0 }
        self.backgroundExits = backgroundExits.filter { $0.value > 0 }
        self.cpuSeconds = cpuSeconds
        self.peakMemoryMB = peakMemoryMB
        self.foregroundSeconds = foregroundSeconds
        self.backgroundSeconds = backgroundSeconds
        self.backgroundAudioSeconds = backgroundAudioSeconds
        self.appVersion = appVersion
        self.osVersion = osVersion
        self.deviceType = deviceType
    }

    /// Times iOS stopped the app that day (foreground + background).
    public var stoppedByIOS: Int {
        (foregroundExits.merging(backgroundExits, uniquingKeysWith: +))
            .filter { $0.key.isStoppedByIOS }.values.reduce(0, +)
    }
}

/// A single MetricKit diagnostic (delivered on the next launch after it happened).
public struct HealthEvent: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case crash, hang, cpuException, diskWrite, slowLaunch
        /// Found by OpenMic itself on the next launch (`RunState`), not sent by MetricKit.
        case unexpectedClose

        public var title: String {
            switch self {
            case .crash: "Crash"
            case .hang: "Hang"
            case .cpuException: "Too much CPU"
            case .diskWrite: "Too many disk writes"
            case .slowLaunch: "Slow launch"
            case .unexpectedClose: "Closed unexpectedly"
            }
        }
    }

    public var kind: Kind
    /// End of the window MetricKit reported it in (the exact time isn't given).
    public var date: Date
    /// Plain-text detail: exception, termination reason, durations.
    public var detail: String
    public var appVersion: String
    public var osVersion: String
    public var deviceType: String

    public var id: String { "\(kind.rawValue)|\(date.timeIntervalSince1970)|\(detail)" }

    public init(kind: Kind, date: Date, detail: String, appVersion: String = "", osVersion: String = "", deviceType: String = "") {
        self.kind = kind
        self.date = date
        self.detail = detail
        self.appVersion = appVersion
        self.osVersion = osVersion
        self.deviceType = deviceType
    }
}

/// Everything kept on the iPhone: days and events, de-duplicated and capped.
public struct HealthLog: Codable, Equatable, Sendable {
    public static let maxDays = 60
    public static let maxEvents = 300

    public private(set) var days: [DailyHealth] = []
    public private(set) var events: [HealthEvent] = []

    public init(days: [DailyHealth] = [], events: [HealthEvent] = []) {
        add(days: days)
        add(events: events)
    }

    /// Adds days, replacing any with the same start (iOS can resend past payloads). Newest first.
    public mutating func add(days new: [DailyHealth]) {
        var byStart = Dictionary(days.map { ($0.start, $0) }, uniquingKeysWith: { _, last in last })
        for day in new { byStart[day.start] = day }
        days = Array(byStart.values.sorted { $0.start > $1.start }.prefix(Self.maxDays))
    }

    /// Adds events, skipping exact repeats. Newest first.
    public mutating func add(events new: [HealthEvent]) {
        var seen = Set(events.map(\.id))
        var all = events
        for event in new where seen.insert(event.id).inserted { all.append(event) }
        events = Array(all.sorted { $0.date > $1.date }.prefix(Self.maxEvents))
    }

    /// Exit counts over all kept days.
    public var totalBackgroundExits: [ExitReason: Int] {
        days.reduce(into: [:]) { sum, day in sum.merge(day.backgroundExits, uniquingKeysWith: +) }
    }

    public var totalForegroundExits: [ExitReason: Int] {
        days.reduce(into: [:]) { sum, day in sum.merge(day.foregroundExits, uniquingKeysWith: +) }
    }

    public var totalStoppedByIOS: Int { days.map(\.stoppedByIOS).reduce(0, +) }

    /// One-line status for Settings.
    public var headline: String {
        if days.isEmpty && events.isEmpty { return "No reports yet" }
        let stopped = totalStoppedByIOS
        let crashes = events.filter { $0.kind == .crash }.count
        var parts: [String] = []
        parts.append(stopped == 0 ? "iOS didn't stop OpenMic" : "iOS stopped OpenMic \(stopped)×")
        if crashes > 0 { parts.append("\(crashes) crash\(crashes == 1 ? "" : "es")") }
        let hangs = events.filter { $0.kind == .hang }.count
        if hangs > 0 { parts.append("\(hangs) hang\(hangs == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    /// Spreadsheet-friendly export: one row per day, then one row per event.
    public func csv() -> String {
        let iso = ISO8601DateFormatter()
        func num(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "" }
        func clean(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\"", with: "'") + "\"" }
        var rows = ["type,start,end,device,os,app,reason_or_kind,foreground_count,background_count,"
                    + "cpu_s,peak_mem_mb,fg_s,bg_s,bg_audio_s,detail"]
        for day in days {
            let base = [ "day", iso.string(from: day.start), iso.string(from: day.end), day.deviceType, day.osVersion, day.appVersion ]
            let metrics = [num(day.cpuSeconds), num(day.peakMemoryMB), num(day.foregroundSeconds),
                           num(day.backgroundSeconds), num(day.backgroundAudioSeconds)]
            rows.append((base + ["all", "", ""] + metrics + [""]).joined(separator: ","))
            for reason in ExitReason.allCases {
                let fg = day.foregroundExits[reason] ?? 0, bg = day.backgroundExits[reason] ?? 0
                guard fg + bg > 0 else { continue }
                rows.append((base + [reason.rawValue, "\(fg)", "\(bg)", "", "", "", "", "", clean(reason.meaning)]).joined(separator: ","))
            }
        }
        for event in events {
            rows.append(["event", iso.string(from: event.date), "", event.deviceType, event.osVersion, event.appVersion,
                         event.kind.rawValue, "", "", "", "", "", "", "", clean(event.detail)].joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }
}

/// New problems since the user last looked, for the card on Today (Javier chose option A,
/// 2026-12-13): memory closes, freezes and crashes. Background "closed to free memory" is
/// left out: iOS does that to every app in the background and it is not a bug.
public struct HealthAlert: Equatable, Sendable {
    public var memoryCloses = 0
    /// Closed while on screen with no report (found on the next launch).
    public var unexpectedCloses = 0
    public var freezes = 0
    public var crashes = 0
    /// When the newest problem was reported.
    public var latest: Date

    public var isEmpty: Bool { memoryCloses + unexpectedCloses + freezes + crashes == 0 }

    public var title: String {
        if memoryCloses > 0 { return "OpenMic was closed for using too much memory" }
        if unexpectedCloses > 0 { return "OpenMic closed unexpectedly" }
        if freezes > 0 { return "OpenMic froze" }
        return crashes == 1 ? "OpenMic crashed" : "OpenMic crashed \(crashes) times"
    }

    /// "Closed for memory 1×, froze 2×." plus why to share.
    public var message: String {
        var parts: [String] = []
        if memoryCloses > 0 { parts.append("closed for memory \(memoryCloses)×") }
        if unexpectedCloses > 0 { parts.append("closed unexpectedly \(unexpectedCloses)×") }
        if freezes > 0 { parts.append("froze \(freezes)×") }
        if crashes > 0 { parts.append("crashed \(crashes)×") }
        let counts = parts.joined(separator: ", ")
        return "Since you last looked: " + counts + ". Sharing the report helps fix it. "
            + "It holds counts, times and code locations, never audio or transcript text."
    }
}

/// What the user had already seen when they last dismissed the card. Kept by report (not by
/// date) because iOS delivers a day's report the next day, after the user may have looked.
public struct HealthSeen: Codable, Equatable, Sendable {
    public var eventIDs: Set<String> = []
    public var memoryByDay: [Date: Int] = [:]
    public init(eventIDs: Set<String> = [], memoryByDay: [Date: Int] = [:]) {
        self.eventIDs = eventIDs
        self.memoryByDay = memoryByDay
    }
}

extension HealthLog {
    /// Memory closes that count as problems: over the limit (any time), or closed to free
    /// memory while on screen. Closes already caught on relaunch that day (`unexpectedClose`)
    /// are taken off, so the daily report confirming one doesn't show the card again.
    func memoryCloses(_ day: DailyHealth) -> Int {
        let total = (day.foregroundExits[.memoryLimit] ?? 0) + (day.backgroundExits[.memoryLimit] ?? 0)
            + (day.foregroundExits[.memoryPressure] ?? 0)
        let caught = events.filter { $0.kind == .unexpectedClose && $0.date >= day.start && $0.date < day.end }.count
        return max(0, total - caught)
    }

    /// Everything reported so far, to store when the user dismisses the card.
    public var seenMark: HealthSeen {
        HealthSeen(eventIDs: Set(events.map(\.id)),
                   memoryByDay: Dictionary(days.map { ($0.start, memoryCloses($0)) }, uniquingKeysWith: max))
    }

    /// Problems not in `seen` (all kept reports when the user has never dismissed it), or nil.
    public func alert(after seen: HealthSeen?) -> HealthAlert? {
        let seen = seen ?? HealthSeen()
        var alert = HealthAlert(latest: .distantPast)
        for day in days {
            let new = memoryCloses(day) - (seen.memoryByDay[day.start] ?? 0)
            if new > 0 {
                alert.memoryCloses += new
                alert.latest = max(alert.latest, day.end)
            }
        }
        for event in events where !seen.eventIDs.contains(event.id) {
            switch event.kind {
            case .hang: alert.freezes += 1
            case .crash: alert.crashes += 1
            case .unexpectedClose: alert.unexpectedCloses += 1
            case .cpuException, .diskWrite, .slowLaunch: continue
            }
            alert.latest = max(alert.latest, event.date)
        }
        return alert.isEmpty ? nil : alert
    }
}
