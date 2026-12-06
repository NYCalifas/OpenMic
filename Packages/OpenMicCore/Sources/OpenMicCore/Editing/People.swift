import Foundation

/// Who owns a to-do. "Me" is the phone's owner; "Unassigned" means nobody is known yet.
/// The model sometimes writes raw labels ("You", "Speaker", "Speaker 2", "Unknown"); these are
/// normalized so the owner picker only ever shows real people.
public enum TaskOwner {
    public static let me = "Me"
    public static let unassigned = "Unassigned"

    private static let meWords: Set<String> = ["me", "you", "yourself", "i", "myself", "owner", "the owner"]
    private static let unknownWords: Set<String> = [
        "", "unassigned", "unknown", "speaker", "someone", "somebody", "anyone", "none", "n/a", "na", "?",
        "unknown speaker", "other", "others", "they", "them", "everyone", "we", "us"
    ]

    /// "you" → "Me", "Speaker 2" / "Unknown" → "Unassigned", the owner's own first name → "Me".
    public static func normalize(_ raw: String, ownerName: String? = nil) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = trimmed.lowercased()
        if meWords.contains(key) { return me }
        if let ownerName, !ownerName.isEmpty, trimmed.caseInsensitiveCompare(ownerName) == .orderedSame { return me }
        if unknownWords.contains(key) || isSpeakerLabel(trimmed) { return unassigned }
        return trimmed
    }

    /// "Speaker 1", "Speaker B", "speaker_2" (unnamed diarization labels).
    public static func isSpeakerLabel(_ name: String) -> Bool {
        let lower = name.lowercased()
        guard lower.hasPrefix("speaker") else { return false }
        let rest = lower.dropFirst("speaker".count).trimmingCharacters(in: CharacterSet(charactersIn: " _-#"))
        return rest.isEmpty || rest.count <= 2
    }

    public static func isMe(_ owner: String) -> Bool { normalize(owner) == me }
    public static func isUnassigned(_ owner: String) -> Bool { normalize(owner) == unassigned }
}

/// How the owner knows someone. Shown next to their name ("Lana · Wife").
public enum Relationship: String, Codable, CaseIterable, Identifiable, Sendable {
    case spouse, partner, family, friend, coworker, other
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .spouse: "Spouse"
        case .partner: "Partner"
        case .family: "Family"
        case .friend: "Friend"
        case .coworker: "Coworker"
        case .other: "Other"
        }
    }
}

/// Someone the user can assign to-dos to. Just a name and a relationship: no voice data.
/// Voice recognition stays separate (KnownVoice) and still needs the consent checkbox.
public struct Person: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var relationship: Relationship
    /// Optional custom label, e.g. "Wife" instead of "Spouse".
    public var label: String?
    /// The user wants OpenMic to offer "Remember voice" the next time this person is named.
    public var wantsVoice: Bool
    public var createdAt: Date

    public init(id: UUID = UUID(), name: String, relationship: Relationship = .other, label: String? = nil,
                wantsVoice: Bool = false, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.relationship = relationship
        self.label = label
        self.wantsVoice = wantsVoice
        self.createdAt = createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        relationship = (try? c.decodeIfPresent(Relationship.self, forKey: .relationship)) ?? .other
        label = try c.decodeIfPresent(String.self, forKey: .label)
        wantsVoice = try c.decodeIfPresent(Bool.self, forKey: .wantsVoice) ?? false
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }

    /// "Wife", "Friend"… (nil for Other with no label).
    public var relationshipTitle: String? {
        if let label, !label.trimmingCharacters(in: .whitespaces).isEmpty { return label }
        return relationship == .other ? nil : relationship.title
    }

    /// "Lana · Wife".
    public var displayName: String { relationshipTitle.map { "\(name) · \($0)" } ?? name }
}

/// The user's people (on device), plus the logic for the owner picker.
public struct PeopleBook: Codable, Equatable, Sendable {
    public private(set) var people: [Person]

    public init(people: [Person] = []) { self.people = people }

    public func person(named name: String) -> Person? {
        people.first { $0.name.caseInsensitiveCompare(name.trimmingCharacters(in: .whitespaces)) == .orderedSame }
    }

    /// Adds or updates (matched by name, case-insensitive). Empty names and "Me" are ignored.
    @discardableResult
    public mutating func upsert(_ person: Person) -> Person? {
        var person = person
        person.name = person.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = TaskOwner.normalize(person.name)
        guard !person.name.isEmpty, normalized != TaskOwner.me, normalized != TaskOwner.unassigned else { return nil }
        if let index = people.firstIndex(where: { $0.id == person.id })
            ?? people.firstIndex(where: { $0.name.caseInsensitiveCompare(person.name) == .orderedSame }) {
            person.id = people[index].id
            person.createdAt = people[index].createdAt
            people[index] = person
        } else {
            people.append(person)
        }
        return person
    }

    public mutating func remove(_ id: UUID) { people.removeAll { $0.id == id } }

    /// People for the owner picker, A–Z: everyone in the book plus anyone named in a conversation
    /// or already owning a to-do. Raw labels ("You", "Speaker 2", "Unknown") never appear.
    public func ownerChoices(namedSpeakers: [String] = [], taskOwners: [String] = []) -> [String] {
        var names: [String] = []
        func add(_ raw: String) {
            let name = TaskOwner.normalize(raw)
            guard name != TaskOwner.me, name != TaskOwner.unassigned, !name.hasSuffix("?"),
                  !names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return }
            names.append(person(named: name)?.name ?? name)
        }
        people.map(\.name).forEach(add)
        namedSpeakers.forEach(add)
        taskOwners.forEach(add)
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// "Lana · Wife" for people in the book, else the name; "Me" and "Unassigned" unchanged.
    public func label(for owner: String) -> String {
        let name = TaskOwner.normalize(owner)
        return person(named: name)?.displayName ?? name
    }

    /// The owner is someone the user marked as a coworker (counts as work context for tags).
    public func isCoworker(_ owner: String) -> Bool { person(named: owner)?.relationship == .coworker }
}
