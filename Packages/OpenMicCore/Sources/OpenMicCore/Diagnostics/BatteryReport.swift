import Foundation

/// Pure math behind the battery-test results screen, so it can be unit tested.
public struct BatteryReport: Sendable, Equatable {
    public struct Sample: Sendable, Equatable {
        public let time: Date
        /// 0...1, or negative when unknown.
        public let level: Double
        public let isCharging: Bool
        public init(time: Date, level: Double, isCharging: Bool) {
            self.time = time; self.level = level; self.isCharging = isCharging
        }
    }

    public static let goalPer12Hours = 20.0
    public static let goalUptime = 0.95

    /// Percentage points used, counting only time off the charger.
    public let percentUsed: Double?
    /// Hours off the charger covered by the samples.
    public let hoursOnBattery: Double
    /// Extrapolated percentage per 12 hours.
    public let per12Hours: Double?

    public init(samples: [Sample]) {
        var used = 0.0
        var seconds = 0.0
        var previous: Sample?
        for sample in samples.sorted(by: { $0.time < $1.time }) where sample.level >= 0 {
            if let prev = previous, !prev.isCharging, !sample.isCharging {
                used += max(0, prev.level - sample.level) * 100
                seconds += sample.time.timeIntervalSince(prev.time)
            }
            previous = sample
        }
        hoursOnBattery = seconds / 3600
        percentUsed = seconds > 0 ? used : nil
        per12Hours = hoursOnBattery >= 0.5 ? used / hoursOnBattery * 12 : nil
    }

    public var meetsBatteryGoal: Bool? { per12Hours.map { $0 <= Self.goalPer12Hours } }
}

/// Tracks how much of a test the microphone was actually listening.
public struct UptimeTracker: Sendable, Equatable {
    public private(set) var startedAt: Date
    public private(set) var listenedSeconds: Double = 0
    public private(set) var listeningSince: Date?

    public init(startedAt: Date, isListening: Bool) {
        self.startedAt = startedAt
        self.listeningSince = isListening ? startedAt : nil
    }

    public mutating func setListening(_ listening: Bool, at time: Date) {
        if listening {
            if listeningSince == nil { listeningSince = time }
        } else if let since = listeningSince {
            listenedSeconds += max(0, time.timeIntervalSince(since))
            listeningSince = nil
        }
    }

    public func uptime(at time: Date) -> Double {
        let elapsed = time.timeIntervalSince(startedAt)
        guard elapsed > 1 else { return listeningSince == nil ? 0 : 1 }
        let live = listeningSince.map { max(0, time.timeIntervalSince($0)) } ?? 0
        return min(1, (listenedSeconds + live) / elapsed)
    }

    /// Rebuilds a tracker after the app was relaunched mid-test.
    public static func restored(startedAt: Date, lastUptime: Double, lastSampleAt: Date) -> UptimeTracker {
        var tracker = UptimeTracker(startedAt: startedAt, isListening: false)
        tracker.listenedSeconds = max(0, lastUptime) * max(0, lastSampleAt.timeIntervalSince(startedAt))
        return tracker
    }
}

/// RFC 4180 CSV writing.
public enum CSV {
    public static func escape(_ field: String) -> String {
        guard field.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    public static func row(_ fields: [String]) -> String { fields.map(escape).joined(separator: ",") }
}
