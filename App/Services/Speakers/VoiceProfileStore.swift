import Foundation
import OpenMicCore

/// Where the owner's voice profile lives. Only the owner's voice is ever stored.
protocol VoiceProfileStoring: Sendable {
    func load() -> VoiceProfile?
    func save(_ profile: VoiceProfile) throws
    func delete()
}

/// Application Support/Voice/owner.json: on device only, excluded from backups,
/// encrypted while the phone is locked after first unlock.
struct FileVoiceProfileStore: VoiceProfileStoring {
    let url: URL

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "Voice", directoryHint: .isDirectory)) {
        url = directory.appending(path: "owner.json")
    }

    func load() -> VoiceProfile? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(VoiceProfile.self, from: data)
    }

    func save(_ profile: VoiceProfile) throws {
        var directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
        try JSONEncoder().encode(profile).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func delete() {
        try? FileManager.default.removeItem(at: url)
    }
}
