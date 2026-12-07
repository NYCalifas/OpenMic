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
}
