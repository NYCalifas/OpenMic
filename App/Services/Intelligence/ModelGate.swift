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

    /// Runs one model request, but gives up after `seconds`.
    ///
    /// Bug 2026-12-13 (Re-transcribe stuck at 100%): nothing limited how long a request could
    /// take, so one that never returned kept the gate busy and every summary, cleanup and
    /// Re-transcribe waited behind it until the app was restarted. On timeout the request is
    /// cancelled and the caller gets an error right away, even if the request ignores
    /// cancellation, so the caller's `release()` always runs.
    static func withDeadline<T: Sendable>(seconds: TimeInterval,
                                          _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let pending = OSAllocatedUnfairLock<CheckedContinuation<T, any Error>?>(initialState: nil)
        let tasks = OSAllocatedUnfairLock<[Task<Void, Never>]>(initialState: [])
        @Sendable func finish(_ result: Result<T, any Error>) {
            let continuation = pending.withLock { stored -> CheckedContinuation<T, any Error>? in
                defer { stored = nil }
                return stored
            }
            continuation?.resume(with: result)
        }
        defer { tasks.withLock { $0 }.forEach { $0.cancel() } }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
                pending.withLock { $0 = continuation }
                let worker = Task {
                    do { finish(.success(try await work())) } catch { finish(.failure(error)) }
                }
                let timer = Task {
                    try? await Task.sleep(for: .seconds(seconds))
                    guard !Task.isCancelled else { return }
                    worker.cancel()
                    finish(.failure(ModelTimeout(seconds: seconds)))
                }
                tasks.withLock { $0 = [worker, timer] }
                if Task.isCancelled {           // cancelled before the tasks existed
                    worker.cancel(); timer.cancel()
                    finish(.failure(CancellationError()))
                }
            }
        } onCancel: {
            tasks.withLock { $0 }.forEach { $0.cancel() }
            finish(.failure(CancellationError()))
        }
    }

    /// A model request took longer than its deadline.
    struct ModelTimeout: Error, LocalizedError {
        let seconds: TimeInterval
        var errorDescription: String? { "Apple Intelligence didn't answer within \(Int(seconds)) seconds." }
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
