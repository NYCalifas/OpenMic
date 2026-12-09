import Foundation

/// Someone the user chose to remember, with their recorded consent.
public struct KnownVoice: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    public var name: String
    public var profile: VoiceProfile
    /// When the user confirmed this person agreed to be recognized.
    public var consentedAt: Date
    /// The person's profile in People (where the consent lives). nil only for voices saved
    /// before profiles held consent; those are linked at launch.
    public var personID: UUID?

    public init(id: UUID = UUID(), name: String, profile: VoiceProfile, consentedAt: Date, personID: UUID? = nil) {
        self.id = id
        self.name = name
        self.profile = profile
        self.consentedAt = consentedAt
        self.personID = personID
    }
}

/// Matches a conversation's speakers to you and to people you chose to remember.
/// Each speaker gets at most one person and each person at most one speaker.
public enum VoiceMatcher {
    /// At or above this, the name is applied (same bar as "Me").
    public static let labelThreshold = VoiceProfile.matchThreshold
    /// Between this and `labelThreshold`, the name is only suggested ("Maya?").
    public static let suggestThreshold: Float = 0.62

    public struct Match: Equatable, Sendable {
        public var name: String
        public var score: Float
        /// The person's id; nil for the owner ("Me").
        public var personID: UUID?
        public var isSuggestion: Bool { score < VoiceMatcher.labelThreshold }
    }

    /// - Parameters:
    ///   - speakers: average voice per speaker key in this conversation.
    ///   - taken: names already set by the user here; those people and keys are skipped.
    public static func assign(speakers: [String: [Float]], owner: VoiceProfile?, people: [KnownVoice],
                              taken: [String: String] = [:]) -> [String: Match] {
        var candidates: [(key: String, match: Match)] = []
        let takenNames = Set(taken.values.map { $0.lowercased() })
        for (key, voice) in speakers where taken[key] == nil {
            if let owner, !takenNames.contains("me") {
                let score = owner.similarity(voice)
                if score >= suggestThreshold { candidates.append((key, Match(name: "Me", score: score, personID: nil))) }
            }
            for person in people where !takenNames.contains(person.name.lowercased()) {
                let score = person.profile.similarity(voice)
                if score >= suggestThreshold {
                    candidates.append((key, Match(name: person.name, score: score, personID: person.id)))
                }
            }
        }
        // Greedy, best score first: the clearest matches claim their speaker.
        candidates.sort { $0.match.score != $1.match.score ? $0.match.score > $1.match.score : $0.key < $1.key }
        var result: [String: Match] = [:]
        var usedNames = Set<String>()
        for candidate in candidates where result[candidate.key] == nil && !usedNames.contains(candidate.match.name.lowercased()) {
            result[candidate.key] = candidate.match
            usedNames.insert(candidate.match.name.lowercased())
        }
        return result
    }
}
