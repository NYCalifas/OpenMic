import Foundation

/// Why a conversation has no speaker labels. Shown in the conversation's People row,
/// so naming voices never silently disappears.
public enum SpeakerIssue: String, Codable, Sendable, CaseIterable {
    /// The on-device voice models couldn't be prepared (usually still downloading).
    case modelsUnavailable
    /// Separating voices threw an error.
    case failed
    /// The audio was deleted before voices could be separated.
    case noAudio
    /// Voices were separated but no speech turns were found.
    case noVoices

    public var title: String { "Voices weren't separated" }

    public var detail: String {
        switch self {
        case .modelsUnavailable:
            "The voice models haven't finished downloading. Connect to Wi-Fi, then try again."
        case .failed:
            "Something went wrong while separating voices. Try again."
        case .noAudio:
            "The audio was already deleted, so voices can't be separated now. Tap Unknown above a paragraph to say who spoke."
        case .noVoices:
            "No separate voices were found. Tap Unknown above a paragraph to say who spoke."
        }
    }

    /// Whether "Find Speakers Again" can help (needs the audio).
    public var canRetry: Bool { self != .noAudio }

    /// Whether the audio is worth holding (24 h) so the user can try again.
    public var holdsAudio: Bool { self == .modelsUnavailable || self == .failed }

    /// What to show for a conversation. Conversations from before this was recorded
    /// have no stored issue: infer it from whether any audio is left.
    public static func resolve(stored: SpeakerIssue?, hasSpeakers: Bool, hasAudio: Bool) -> SpeakerIssue? {
        guard !hasSpeakers else { return nil }
        if !hasAudio { return .noAudio }
        // Audio is still kept, so an older "audio deleted" can't be right (Javier 2026-12-12):
        // offer Find Speakers Again instead.
        if stored == .noAudio { return .failed }
        return stored ?? .noVoices
    }
}

/// Picks the speaker key for a name chosen by hand ("You", a person, someone new).
public enum SpeakerAssignment {
    /// The key already showing `name` in this conversation, else the next free number.
    /// Pass `name: nil` for "Someone New…" (always a new key).
    public static func key(for name: String?, names: [String: String], existingKeys: [String]) -> String {
        if let name {
            let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if let match = names.sorted(by: { $0.key < $1.key })
                .first(where: { $0.value.caseInsensitiveCompare(wanted) == .orderedSame }) {
                return match.key
            }
        }
        let used = Set(existingKeys).union(names.keys)
        var next = (used.compactMap(Int.init).max() ?? 0) + 1
        while used.contains(String(next)) { next += 1 }
        return String(next)
    }
}
