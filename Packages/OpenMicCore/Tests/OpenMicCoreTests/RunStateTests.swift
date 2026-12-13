import Foundation
import Testing
@testable import OpenMicCore

/// Javier (2026-12-13): after OpenMic disappears while on screen (out of memory, frozen),
/// the next launch shows the Today card right away; normal closes never do.
@Suite("Unexpected close on relaunch")
struct RunStateTests {
    private let boot = Date(timeIntervalSince1970: 1_796_000_000)
    private let now = Date(timeIntervalSince1970: 1_796_050_000)
    private var current: RunState { RunState(appBuild: "202612130700", osVersion: "27.3", bootTime: boot.addingTimeInterval(0.4)) }

    private func previous(_ change: (inout RunState) -> Void = { _ in }) -> RunState {
        var state = RunState(appBuild: "202612130700", osVersion: "27.3", bootTime: boot,
                             isForeground: true, foregroundSince: now.addingTimeInterval(-90))
        change(&state)
        return state
    }

    @Test func onScreenWithoutWarningIsCaught() throws {
        let event = try #require(RunState.unexpectedClose(previous: previous(), current: current, now: now))
        #expect(event.kind == .unexpectedClose)
        #expect(event.date == now.addingTimeInterval(-90))
        let alert = try #require(HealthLog(events: [event]).alert(after: nil))
        #expect(alert.unexpectedCloses == 1)
        #expect(alert.title == "OpenMic closed unexpectedly")
    }

    @Test func normalClosesAreNotCaught() {
        #expect(RunState.unexpectedClose(previous: nil, current: current, now: now) == nil)            // first run
        #expect(RunState.unexpectedClose(previous: previous { $0.isForeground = false }, current: current, now: now) == nil)
        #expect(RunState.unexpectedClose(previous: previous { $0.endedNormally = true }, current: current, now: now) == nil)
        #expect(RunState.unexpectedClose(previous: previous { $0.debuggerAttached = true }, current: current, now: now) == nil)
        #expect(RunState.unexpectedClose(previous: previous { $0.appBuild = "202612120000" }, current: current, now: now) == nil)
        #expect(RunState.unexpectedClose(previous: previous { $0.osVersion = "27.2" }, current: current, now: now) == nil)
        #expect(RunState.unexpectedClose(previous: previous { $0.bootTime = boot.addingTimeInterval(-3_600) },
                                         current: current, now: now) == nil)                         // iPhone restarted
    }

    /// The daily MetricKit report later counts the same close: it must not show the card again.
    @Test func dailyReportDoesNotRepeatACaughtClose() throws {
        let event = try #require(RunState.unexpectedClose(previous: previous(), current: current, now: now))
        var log = HealthLog(events: [event])
        let seen = log.seenMark
        let dayStart = now.addingTimeInterval(-43_200)
        log.add(days: [DailyHealth(start: dayStart, end: dayStart.addingTimeInterval(86_400), foregroundExits: [.memoryLimit: 1])])
        #expect(log.alert(after: seen) == nil)
        log.add(days: [DailyHealth(start: dayStart, end: dayStart.addingTimeInterval(86_400), foregroundExits: [.memoryLimit: 2])])
        #expect(log.alert(after: seen)?.memoryCloses == 1)                                           // a second, uncaught one
    }
}
