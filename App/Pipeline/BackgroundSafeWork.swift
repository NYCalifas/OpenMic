import Foundation
import UIKit

/// Extra time from iOS to finish work after the app leaves the screen
/// (`UIApplication.beginBackgroundTask`). A protocol so tests can use a fake.
@MainActor
protocol BackgroundTimeGranting: AnyObject {
    /// Asks for time to finish `name`. iOS calls `expired` on the main thread if it takes
    /// the time back; the grant is ended for you right after `expired` returns.
    func begin(_ name: String, expired: @escaping @MainActor () -> Void) -> BackgroundTimeToken
    /// Hands the time back. Safe to call twice.
    func end(_ token: BackgroundTimeToken)
}

struct BackgroundTimeToken: Hashable, Sendable {
    let raw: Int
}

/// The real grant, through `UIApplication`.
@MainActor
final class UIKitBackgroundTime: BackgroundTimeGranting {
    private var active: [Int: UIBackgroundTaskIdentifier] = [:]
    private var next = 0

    nonisolated init() {}

    func begin(_ name: String, expired: @escaping @MainActor () -> Void) -> BackgroundTimeToken {
        next += 1
        let token = BackgroundTimeToken(raw: next)
        let id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated {
                expired()
                self?.end(token)
            }
        }
        if id != .invalid { active[token.raw] = id }
        return token
    }

    func end(_ token: BackgroundTimeToken) {
        guard let id = active.removeValue(forKey: token.raw) else { return }
        UIApplication.shared.endBackgroundTask(id)
    }
}

/// Runs the catch-up work that starts when the app opens (waiting summaries, meeting checks)
/// so iOS never suspends OpenMic in the middle of a database write.
///
/// Build 202612150308 was killed by iOS with 0xdead10cc ("held a file lock while being
/// suspended"): the catch-up was saving when the app went to the background with no extra
/// time granted. Each run now holds a background-time grant until it finishes, and stops
/// between items when the app leaves the screen or iOS takes the time back.
@MainActor
final class BackgroundSafeWork {
    private let time: BackgroundTimeGranting
    private var running: [Int: Task<Void, Never>] = [:]
    private var nextID = 0
    /// Called when iOS takes the time back, after the work is cancelled. Used to flush
    /// unsaved changes while the app is still allowed to write.
    var onExpired: (@MainActor () -> Void)?

    init(time: BackgroundTimeGranting) {
        self.time = time
    }

    var isRunning: Bool { !running.isEmpty }

    @discardableResult
    func run(_ name: String, _ body: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        nextID += 1
        let id = nextID
        let token = time.begin(name) { [weak self] in
            guard let self else { return }
            running.removeValue(forKey: id)?.cancel()
            onExpired?()
        }
        let task = Task { @MainActor in
            await body()
            self.running[id] = nil
            self.time.end(token)
        }
        running[id] = task
        return task
    }

    /// Asks every run to stop after the item it is on. Each keeps its grant until it returns.
    func cancelAll() {
        for task in running.values { task.cancel() }
    }
}
