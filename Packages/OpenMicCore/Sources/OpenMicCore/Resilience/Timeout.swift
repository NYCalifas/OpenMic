import Foundation

/// Runs `operation` and returns its result, or `nil` if it hasn't finished after
/// `seconds`. Unlike a task group, this returns on time even when the operation
/// ignores cancellation, which matters for system callbacks (permission prompts,
/// model downloads) that may never call back, e.g. in the Simulator.
public func withTimeout<T: Sendable>(seconds: Double,
                                     operation: @escaping @Sendable () async -> T) async -> T? {
    let gate = OnceGate<T?>()
    return await withCheckedContinuation { continuation in
        gate.set(continuation)
        Task {
            let value = await operation()
            gate.resume(with: value)
        }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            gate.resume(with: nil)
        }
    }
}

/// Resumes a continuation exactly once, whichever side finishes first.
private final class OnceGate<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?
    private var pending: T?
    private var finished = false

    func set(_ continuation: CheckedContinuation<T, Never>) {
        lock.lock()
        if finished, let value = pending {
            lock.unlock()
            continuation.resume(returning: value)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func resume(with value: T) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        if let continuation {
            self.continuation = nil
            lock.unlock()
            continuation.resume(returning: value)
        } else {
            pending = value
            lock.unlock()
        }
    }
}
