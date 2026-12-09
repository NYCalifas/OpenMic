/// Settings › Learning Voices › Voice match: how close a voice must be before lines
/// take a name you just gave (relabel after naming). Balanced is the same bar as "Me".
public enum VoiceMatchLevel: String, CaseIterable, Identifiable, Sendable {
    case stricter, balanced, moreMatches

    public static let `default`: VoiceMatchLevel = .balanced

    public var id: String { rawValue }
    public var threshold: Float {
        switch self {
        case .stricter: 0.80
        case .balanced: VoiceProfile.matchThreshold
        case .moreMatches: 0.66
        }
    }
    public var title: String {
        switch self {
        case .stricter: "Stricter"
        case .balanced: "Balanced"
        case .moreMatches: "More matches"
        }
    }
    /// Unknown or missing values fall back to Balanced.
    public static func stored(_ raw: String?) -> VoiceMatchLevel { VoiceMatchLevel(rawValue: raw ?? "") ?? .default }
}
