import Darwin
import Foundation
import os

/// Keeps Apple Foundation Models calls orderly across the whole app:
/// - only one model request runs at a time (summaries, long-transcript notes and Ask answers
///   wait their turn instead of overlapping), and
/// - background work (summaries) never starts in the first 30 seconds after the app launches.
///
/// Why: TestFlight build 202612070530 crashed inside FoundationModels about 7 seconds after
/// launch, three times in a row (iOS 27.3 beta), while launch-time summary retries could run
/// alongside other model work. See CHANGELOG "Crash a few seconds after opening the app".
final class ModelGate: Sendable {
    static let shared = ModelGate()

    /// How long after launch background model work waits.
    static let launchSettleSeconds: TimeInterval = 30

    enum Priority: Sendable {
        /// Summaries and other work nobody is waiting on: also waits out the launch settle time.
        case background
        /// The user is waiting (Ask): only waits for the request ahead of it.
        case userInitiated
    }

    private struct State: Sendable {
        var busy = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let processStart: Date

    init(processStart: Date = ModelGate.processStartDate()) {
        self.processStart = processStart
    }

    /// Seconds left before background model work may start (0 once settled).
    func launchSettleRemaining(now: Date = .now) -> TimeInterval {
        max(0, Self.launchSettleSeconds - now.timeIntervalSince(processStart))
    }

    /// Waits for this caller's turn. Every successful `acquire` must be paired with one `release`.
    func acquire(_ priority: Priority) async throws {
        if priority == .background {
            let remaining = launchSettleRemaining()
            if remaining > 0 { try await Task.sleep(for: .seconds(remaining)) }
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let runNow = state.withLock { gate -> Bool in
                if gate.busy {
                    gate.waiters.append(continuation)
                    return false
                }
                gate.busy = true
                return true
            }
            if runNow { continuation.resume() }
        }
    }

    /// Hands the turn to the next waiter, oldest first.
    func release() {
        let next = state.withLock { gate -> CheckedContinuation<Void, Never>? in
            guard !gate.waiters.isEmpty else {
                gate.busy = false
                return nil
            }
            return gate.waiters.removeFirst()
        }
        next?.resume()
    }

    /// When this process started (from the kernel), so the settle time counts from launch,
    /// not from the first model call.
    static func processStartDate() -> Date {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0 else { return .now }
        let start = info.kp_proc.p_un.__p_starttime   // C macro p_starttime
        guard start.tv_sec > 0 else { return .now }
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
    }
}
