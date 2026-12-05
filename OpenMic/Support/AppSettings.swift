import Foundation

/// Central place for user-facing settings keys (used with @AppStorage).
enum SettingsKey {
    static let processingMode = "processingMode"
    static let keepAudio = "keepAudio"
    static let retentionDays = "retentionDays"
    static let conversationGapSeconds = "conversationGapSeconds"
    static let vadSensitivity = "vadSensitivity"
    static let hasCompletedOnboarding = "hasCompletedOnboarding"
    static let intelligenceProvider = "intelligenceProvider"
    static let locationTagging = "locationTagging"
}

/// How captured speech is turned into text.
enum ProcessingMode: String, CaseIterable, Identifiable {
    /// Transcribe each speech segment shortly after it ends. Best freshness, more battery.
    case live
    /// Store compressed speech, transcribe in a background task while charging. Best battery.
    case batterySaver

    var id: String { rawValue }

    var title: String {
        switch self {
        case .live: "Near real-time"
        case .batterySaver: "Battery saver"
        }
    }

    var detail: String {
        switch self {
        case .live: "Transcribes within seconds of each conversation. Uses more battery."
        case .batterySaver: "Saves speech securely and transcribes while your iPhone charges."
        }
    }
}

enum Storage {
    /// Application Support/Audio — excluded from backups, protected until first unlock
    /// so the app can keep writing while the phone is locked in a pocket.
    static var audioDirectory: URL {
        let base = URL.applicationSupportDirectory.appending(path: "Audio", directoryHint: .isDirectory)
        if !FileManager.default.fileExists(atPath: base.path()) {
            try? FileManager.default.createDirectory(
                at: base,
                withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
            )
            var url = base
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        }
        return base
    }
}

extension TimeInterval {
    /// "1h 05m" / "12m" / "45s"
    var compactDuration: String {
        let total = Int(self)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h > 0 { return "\(h)h \(String(format: "%02d", m))m" }
        if m > 0 { return "\(m)m" }
        return "\(s)s"
    }
}
