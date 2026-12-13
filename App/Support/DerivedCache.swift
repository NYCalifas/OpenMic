import Observation
import SwiftData

/// Keeps a value worked out from SwiftData models between screen updates, and works it out
/// again only when something it read changes. The standard fix for SwiftUI views that redo
/// heavy work in `body` (every tap, checkmark, toast or list refresh re-runs `body`).
///
/// `value(for:build:)` runs `build` inside `withObservationTracking`. A change to any model
/// value it read marks the cache stale and bumps `revision`; the view read `revision`, so it
/// updates and the next call rebuilds. `key` covers what tracking can't see, such as which
/// conversations a `@Query` returned.
@MainActor
@Observable
final class DerivedCache<Key: Equatable, Value> {
    private(set) var revision = 0
    @ObservationIgnored private var cached: Value?
    @ObservationIgnored private var key: Key?
    @ObservationIgnored private var isStale = true
    /// How many times the value was built (for tests).
    @ObservationIgnored private(set) var builds = 0

    init() {}

    func value(for key: Key, build: () -> Value) -> Value {
        _ = revision
        if !isStale, self.key == key, let cached { return cached }
        isStale = false
        self.key = key
        builds += 1
        let value = withObservationTracking(build) { [weak self] in
            // Called just before the value changes: rebuild on the next update, after it has.
            Task { @MainActor in
                guard let self, !self.isStale else { return }
                self.isStale = true
                self.revision += 1
            }
        }
        cached = value
        return value
    }
}

extension Array where Element: PersistentModel {
    /// Cheap identity of a `@Query` result, for a `DerivedCache` key.
    var modelIDs: [PersistentIdentifier] { map(\.persistentModelID) }
}
