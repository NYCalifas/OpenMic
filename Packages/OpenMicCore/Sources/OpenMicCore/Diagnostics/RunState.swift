import Foundation

/// Finds out, at launch, whether the last run ended without warning while OpenMic was on
/// screen: the way an app that runs out of memory (jetsam) or is stopped for freezing
/// (watchdog) disappears. iOS writes no crash report for those, and MetricKit only counts them
/// in the next daily report, up to a day later. This is the check crash tools such as
/// Sentry and Firebase Crashlytics use ("out-of-memory / watchdog termination" detection).
///
/// Javier (2026-12-13): show the Today card right away after such a close.
///
/// Not counted, because they are normal: closes while in the background (iOS does that to
/// every app), swiping the app away (it goes to the background first), an app update, an iOS
/// update, an iPhone restart, and a run stopped from Xcode (debugger attached).
public struct RunState: Codable, Equatable, Sendable {
    public var appBuild: String
    public var osVersion: String
    /// When the iPhone last started (kern.boottime). A different value = it restarted.
    public var bootTime: Date
    public var debuggerAttached: Bool
    /// On screen and active (not covered by Control Center, a call or the app switcher) when last written.
    public var isForeground: Bool
    /// When the app last came on screen.
    public var foregroundSince: Date?
    /// The app was told it is about to end (applicationWillTerminate).
    public var endedNormally: Bool

    public init(appBuild: String, osVersion: String, bootTime: Date, debuggerAttached: Bool = false,
                isForeground: Bool = false, foregroundSince: Date? = nil, endedNormally: Bool = false) {
        self.appBuild = appBuild
        self.osVersion = osVersion
        self.bootTime = bootTime
        self.debuggerAttached = debuggerAttached
        self.isForeground = isForeground
        self.foregroundSince = foregroundSince
        self.endedNormally = endedNormally
    }

    /// The event to record if `previous` ended unexpectedly on screen, judged at the launch
    /// described by `current`. Boot times within 5 s count as the same boot (rounding).
    public static func unexpectedClose(previous: RunState?, current: RunState, now: Date) -> HealthEvent? {
        guard let previous, previous.isForeground, !previous.endedNormally, !previous.debuggerAttached,
              previous.appBuild == current.appBuild, previous.osVersion == current.osVersion,
              abs(previous.bootTime.timeIntervalSince(current.bootTime)) < 5 else { return nil }
        let since = previous.foregroundSince ?? now
        let detail = "Closed while on screen, with no crash report (on screen since "
            + since.formatted(date: .abbreviated, time: .shortened)
            + "). Usually the memory limit or a freeze; the next daily report says which."
        return HealthEvent(kind: .unexpectedClose, date: since, detail: detail,
                           appVersion: previous.appBuild, osVersion: previous.osVersion)
    }
}
