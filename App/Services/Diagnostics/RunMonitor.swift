import Darwin
import Foundation
import OpenMicCore
import os
import UIKit

/// Notes whether OpenMic is on screen and whether it ended normally, so the next launch can
/// tell that it disappeared while on screen (out of memory or stopped for freezing), which iOS
/// reports only in the next daily MetricKit summary. See `RunState` for the rules.
///
/// Javier (2026-12-13): show the Today card right away after such a close.
@MainActor
final class RunMonitor {
    private let url: URL
    private var state: RunState
    private var observers: [NSObjectProtocol] = []
    private let center: NotificationCenter
    private let logger = Logger(subsystem: "app.openmic", category: "runmonitor")

    /// Built after the first unlock (AppSession), when app files are readable.
    ///
    /// `isActive` is false for a run that is just launching: it counts as on screen only once iOS
    /// says the app became active. `applicationState` isn't reliable that early, so a launch in the
    /// background (Places, processing) could be noted as on screen and its normal background close
    /// reported as "closed while on screen". A close before the app becomes active isn't noticed.
    init(directory: URL = URL.applicationSupportDirectory.appending(path: "Diagnostics", directoryHint: .isDirectory),
         isActive foreground: Bool, center: NotificationCenter = .default) {
        url = directory.appending(path: "run-state.json")
        self.center = center
        state = RunState(appBuild: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
                         osVersion: UIDevice.current.systemVersion,
                         bootTime: Self.bootTime(),
                         debuggerAttached: Self.debuggerAttached(),
                         isForeground: foreground,
                         foregroundSince: foreground ? .now : nil)
    }

    /// Checks the last run, then starts following this one.
    func start(onUnexpectedClose: (HealthEvent) -> Void) {
        let previous = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(RunState.self, from: $0) }
        if let event = RunState.unexpectedClose(previous: previous, current: state, now: .now) {
            logger.error("Last run ended unexpectedly while on screen")
            onUnexpectedClose(event)
        }
        save()
        observers = [
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setForeground(true) }
            },
            // Leaving the screen counts from the first sign (resign active), not from "entered
            // background" seconds later: iOS can stop a backgrounded app in that gap, which would
            // look like a close on screen (seen on the simulator, 2026-12-13).
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setForeground(false) }
            },
            center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.state.endedNormally = true
                    self?.save()
                }
            }
        ]
    }

    private func setForeground(_ foreground: Bool) {
        guard foreground != state.isForeground else { return }
        state.isForeground = foreground
        if foreground { state.foregroundSince = .now }
        save()
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: url, options: .atomic)
        } catch {
            logger.error("Couldn't save run state: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// When the iPhone last started.
    private static func bootTime() -> Date {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &boot, &size, nil, 0) == 0 else { return .distantPast }
        return Date(timeIntervalSince1970: TimeInterval(boot.tv_sec) + TimeInterval(boot.tv_usec) / 1_000_000)
    }

    /// True when run from Xcode: stopping it there would look like an unexpected close.
    private static func debuggerAttached() -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return false }
        return (info.kp_proc.p_flag & P_TRACED) != 0
    }
}
