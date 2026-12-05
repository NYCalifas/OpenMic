/// Exponential backoff with a cap and optional jitter, used to restart the
/// microphone after interruptions and to retry failed processing.
public struct RetryPolicy: Sendable, Equatable {
    public var maxAttempts: Int
    public var baseDelay: Double
    public var maxDelay: Double
    public var jitter: Double

    public init(maxAttempts: Int = 3, baseDelay: Double = 0.5, maxDelay: Double = 8, jitter: Double = 0) {
        self.maxAttempts = maxAttempts
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
        self.jitter = jitter
    }

    public static let microphoneRestart = RetryPolicy(maxAttempts: 3, baseDelay: 0.5, maxDelay: 2)
    public static let processing = RetryPolicy(maxAttempts: 3, baseDelay: 30, maxDelay: 600, jitter: 0.2)

    /// Delay before attempt `attempt` (1-based; attempt 1 is immediate).
    public func delay(beforeAttempt attempt: Int, random: () -> Double = { Double.random(in: 0...1) }) -> Double? {
        guard attempt >= 1, attempt <= maxAttempts else { return nil }
        guard attempt > 1 else { return 0 }
        var value = min(maxDelay, baseDelay * pow2(attempt - 2))
        if jitter > 0 { value *= 1 + jitter * (random() * 2 - 1) }
        return max(0, value)
    }

    public func shouldRetry(afterAttempt attempt: Int) -> Bool { attempt < maxAttempts }

    private func pow2(_ n: Int) -> Double { n <= 0 ? 1 : Double(1 << min(n, 30)) }
}
