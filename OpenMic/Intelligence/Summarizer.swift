import Foundation
import FoundationModels

// MARK: - Guided-generation output

@Generable
struct ActionItemDigest {
    @Guide(description: "Who committed to doing it, exactly as labeled in the transcript (for example \"Me\", \"Maya\" or \"Speaker 2\").")
    var owner: String

    @Guide(description: "The task, starting with a verb. Include any deadline that was said.")
    var task: String
}

@Generable
struct ConversationDigest {
    @Guide(description: "A short, specific title for the conversation, at most 6 words.")
    var title: String

    @Guide(description: "A neutral 2 to 3 sentence summary of what was discussed and decided, naming who said what.")
    var summary: String

    @Guide(description: "Important facts, decisions, names, dates and numbers mentioned.", .maximumCount(6))
    var keyPoints: [String]

    @Guide(description: "Commitments a speaker made for themselves or accepted when asked. Empty if none.", .maximumCount(8))
    var actionItems: [ActionItemDigest]

    @Guide(description: "One to three short lowercase topic tags.", .maximumCount(3))
    var topics: [String]
}

// MARK: - Model choice (the "hybrid" switch)

/// Where summaries and answers are generated. Audio and transcription never leave
/// the device in any mode; only the transcript TEXT is sent for `.privateCloud`.
enum IntelligenceProvider: String, CaseIterable, Identifiable {
    /// Apple on-device model: free, offline, ~8K-token context on iOS 27.
    case onDevice
    /// Apple Private Cloud Compute: larger model and context (~32K), no API keys,
    /// free for developers under Apple's download threshold. Requires Apple's
    /// managed PCC entitlement; falls back to on-device automatically.
    case privateCloud

    var id: String { rawValue }
    var title: String {
        switch self {
        case .onDevice: "On device"
        case .privateCloud: "Private Cloud Compute"
        }
    }
}

/// Builds sessions for the chosen provider with automatic fallback.
/// Adding Claude or another server model later = one more case here, backed by a
/// `LanguageModel` conformance that calls your own backend proxy (never ship API keys).
enum ModelFactory {
    static var current: IntelligenceProvider {
        IntelligenceProvider(rawValue: UserDefaults.standard.string(forKey: SettingsKey.intelligenceProvider) ?? "") ?? .onDevice
    }

    static var effective: IntelligenceProvider {
        if current == .privateCloud, PrivateCloudComputeLanguageModel().isAvailable { return .privateCloud }
        return .onDevice
    }

    static var isAvailable: Bool {
        SystemLanguageModel.default.isAvailable || PrivateCloudComputeLanguageModel().isAvailable
    }

    static func session(instructions: String) -> LanguageModelSession {
        switch effective {
        case .privateCloud:
            LanguageModelSession(model: PrivateCloudComputeLanguageModel(), instructions: instructions)
        case .onDevice:
            LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
        }
    }

    /// Words of transcript per request, leaving room for instructions and output.
    static var wordsPerPass: Int { effective == .privateCloud ? 14_000 : 3_500 }

    static var unavailableReason: String? {
        if isAvailable { return nil }
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.deviceNotEligible): return "This iPhone doesn't support Apple Intelligence."
        case .unavailable(.appleIntelligenceNotEnabled): return "Turn on Apple Intelligence in Settings to get summaries."
        case .unavailable(.modelNotReady): return "Apple Intelligence is still downloading. Summaries will appear soon."
        case .unavailable: return "Summaries aren't available right now."
        }
    }
}

// MARK: - Summarizer

/// Summarises a speaker-labeled transcript, map-reduce style when it's longer
/// than the model's context window.
struct Summarizer {
    static var isAvailable: Bool { ModelFactory.isAvailable }
    static var unavailableReason: String? { ModelFactory.unavailableReason }

    private static let instructions = """
    You summarize transcripts of real conversations captured by the user's phone.
    Each line starts with the speaker's label; "Me" is the phone's owner.
    Transcripts may contain recognition errors and missing words; never invent details.
    Attribute decisions and commitments to the speaker who made them.
    Be factual, concise and neutral.
    """

    func digest(for transcript: String) async throws -> ConversationDigest {
        let budget = ModelFactory.wordsPerPass
        let words = transcript.split(separator: " ", omittingEmptySubsequences: true)
        if words.count <= budget { return try await summarize(transcript) }

        // Map: condense slices into speaker-attributed notes. Reduce: summarise the notes.
        var notes: [String] = []
        var index = 0
        while index < words.count {
            let slice = words[index..<min(index + budget, words.count)].joined(separator: " ")
            let response = try await ModelFactory.session(instructions: Self.instructions).respond(
                to: "Write terse bullet notes of facts, decisions and who committed to what in this part of a conversation:\n\n\(slice)")
            notes.append(response.content)
            index += budget
        }
        return try await summarize("Notes from a long conversation:\n" + notes.joined(separator: "\n"))
    }

    private func summarize(_ text: String) async throws -> ConversationDigest {
        try await ModelFactory.session(instructions: Self.instructions).respond(
            to: "Summarize this conversation transcript:\n\n\(text)",
            generating: ConversationDigest.self
        ).content
    }
}
