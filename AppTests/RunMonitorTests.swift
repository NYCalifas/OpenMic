import Foundation
import OpenMicCore
import Testing
import UIKit
@testable import OpenMic

/// "Closed while on screen" must not fire for a launch iOS made in the background.
@MainActor
@Suite("RunMonitor")
struct RunMonitorTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "run-\(UUID().uuidString)")
    private let center = NotificationCenter()

    /// Starts a run and returns the unexpected closes it found in the run before it.
    private func launch() -> (monitor: RunMonitor, found: [HealthEvent]) {
        let monitor = RunMonitor(directory: directory, isActive: false, center: center)
        var found: [HealthEvent] = []
        monitor.start { found.append($0) }
        return (monitor, found)
    }

    @Test func backgroundLaunchThenCloseIsNotReported() {
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = launch()
        withExtendedLifetime(first.monitor) {}
        #expect(launch().found.isEmpty)
    }

    @Test func closeWhileOnScreenIsReported() {
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = launch()
        withExtendedLifetime(first.monitor) {
            center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        }
        #expect(launch().found.map(\.kind) == [.unexpectedClose])
    }

    @Test func closeAfterLeavingTheScreenIsNotReported() {
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = launch()
        withExtendedLifetime(first.monitor) {
            center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
            center.post(name: UIApplication.willResignActiveNotification, object: nil)
        }
        #expect(launch().found.isEmpty)
    }
}
