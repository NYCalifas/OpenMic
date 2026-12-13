import Foundation
import Testing
@testable import OpenMic

@Suite("ModelGate")
struct ModelGateTests {
    /// Counts how many "requests" run at once.
    actor Meter {
        var running = 0
        var peak = 0
        var order: [Int] = []
        func start(_ id: Int) { running += 1; peak = max(peak, running); order.append(id) }
        func stop() { running -= 1 }
    }

    @Test func runsOneRequestAtATime() async throws {
        let gate = ModelGate(processStart: .distantPast)
        let meter = Meter()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in 0..<8 {
                group.addTask {
                    try await gate.acquire(.userInitiated)
                    defer { gate.release() }
                    await meter.start(id)
                    try await Task.sleep(for: .milliseconds(5))
                    await meter.stop()
                }
            }
            try await group.waitForAll()
        }
        #expect(await meter.peak == 1)
        #expect(await meter.order.count == 8)
    }

    @Test func backgroundWorkWaitsOutLaunch() {
        let launched = Date(timeIntervalSince1970: 1_800_000_000)
        let gate = ModelGate(processStart: launched)
        #expect(gate.launchSettleRemaining(now: launched.addingTimeInterval(7)) == 23)
        #expect(gate.launchSettleRemaining(now: launched.addingTimeInterval(45)) == 0)
    }

    @Test func userRequestsSkipTheLaunchWait() async throws {
        let gate = ModelGate(processStart: .now)   // just launched
        let clock = ContinuousClock()
        let elapsed = try await clock.measure {
            try await gate.acquire(.userInitiated)
            gate.release()
        }
        #expect(elapsed < .seconds(1))
    }

    @Test func processStartIsInThePast() {
        #expect(ModelGate.processStartDate() <= .now)
    }

    // Bug 2026-12-13: a model request that never answered held the gate, so Re-transcribe
    // sat at 100% and "Redoing 1 of 13" never moved.

    /// Sleeps without stopping when cancelled.
    static func ignoreCancellation(for seconds: Int) async {
        await Task.detached { try? await Task.sleep(for: .seconds(seconds)) }.value
    }

    @Test func deadlinePassesTheAnswerThrough() async throws {
        let answer = try await ModelGate.withDeadline(seconds: 5) { "done" }
        #expect(answer == "done")
    }

    @Test func deadlineGivesUpOnAStuckRequest() async throws {
        let clock = ContinuousClock()
        let started = clock.now
        await #expect(throws: ModelGate.ModelTimeout.self) {
            _ = try await ModelGate.withDeadline(seconds: 0.2) { () async throws -> String in
                await Self.ignoreCancellation(for: 3)    // like a request stuck inside the framework
                return "late"
            }
        }
        #expect(clock.now - started < .seconds(2))
    }

    @Test func deadlinePassesErrorsThrough() async {
        await #expect(throws: CancellationError.self) {
            _ = try await ModelGate.withDeadline(seconds: 5) { () async throws -> Int in throw CancellationError() }
        }
    }

    @Test func gateIsFreeAgainAfterATimeout() async throws {
        let gate = ModelGate(processStart: .distantPast)
        try await gate.acquire(.userInitiated)
        do {
            defer { gate.release() }
            _ = try await ModelGate.withDeadline(seconds: 0.1) { () async throws -> Int in
                await Self.ignoreCancellation(for: 3)
                return 0
            }
        } catch {}
        let clock = ContinuousClock()
        let waited = try await clock.measure {
            try await gate.acquire(.userInitiated)
            gate.release()
        }
        #expect(waited < .seconds(1))
    }

    @Test func backgroundWorkPausesAfterATimeout() {
        let gate = ModelGate(processStart: .distantPast)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(gate.coolDownRemaining(now: now) == 0)
        gate.noteTimeout(now: now)
        #expect(gate.coolDownRemaining(now: now.addingTimeInterval(20)) == 100)
        #expect(gate.coolDownRemaining(now: now.addingTimeInterval(200)) == 0)
    }
}
