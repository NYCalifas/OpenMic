import Foundation
import OpenMicCore

/// Where voice profiles live: the owner's, plus people the user chose to remember
/// after confirming they agreed. No one else's voice is ever stored.
protocol VoiceProfileStoring: Sendable {
    func load() -> VoiceProfile?
    func save(_ profile: VoiceProfile) throws
    func delete()
    func loadPeople() -> [KnownVoice]
    func savePeople(_ people: [KnownVoice]) throws
    func deletePeople()
}

/// Application Support/Voice/owner.json: on device only, excluded from backups,
/// encrypted while the phone is locked after first unlock.
struct FileVoiceProfileStore: VoiceProfileStoring {
    let url: URL
    let peopleURL: URL

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "Voice", directoryHint: .isDirectory)) {
        url = directory.appending(path: "owner.json")
        peopleURL = directory.appending(path: "people.json")
    }

    func load() -> VoiceProfile? { read(VoiceProfile.self, from: url) }
    func save(_ profile: VoiceProfile) throws { try write(profile, to: url) }
    func delete() { try? FileManager.default.removeItem(at: url) }

    func loadPeople() -> [KnownVoice] { read([KnownVoice].self, from: peopleURL) ?? [] }
    func savePeople(_ people: [KnownVoice]) throws { try write(people, to: peopleURL) }
    func deletePeople() { try? FileManager.default.removeItem(at: peopleURL) }

    private func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func write(_ value: some Encodable, to url: URL) throws {
        var directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
        try JSONEncoder().encode(value).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
