import Foundation
import OpenMicCore

/// The last snapshot from the iPhone, shared by the Watch app and its
/// complications through the Watch's own app group.
enum WatchSnapshotStore {
    static let appGroup = "group.app.openmic.OpenMic"
    private static let key = "watchSnapshot"

    static var defaults: UserDefaults { UserDefaults(suiteName: appGroup) ?? .standard }

    static func load() -> WatchSnapshot {
        guard let data = defaults.data(forKey: key),
              let snapshot = try? decoder.decode(WatchSnapshot.self, from: data) else { return .placeholder }
        return snapshot
    }

    static func save(_ snapshot: WatchSnapshot) {
        defaults.set(try? encoder.encode(snapshot), forKey: key)
    }

    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()
}

extension WatchSnapshot {
    /// "2h 12m" style duration.
    static func shortDuration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
}
