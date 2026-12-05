/// "Who spoke when" for one conversation.
public struct SpeakerTurn: Sendable, Equatable {
    /// "1", "2", … in order of first appearance; stable within one conversation.
    public let speakerKey: String
    public let start: Double
    public let end: Double

    public init(speakerKey: String, start: Double, end: Double) {
        self.speakerKey = speakerKey; self.start = start; self.end = end
    }
}

public enum SpeakerTurns {
    /// Renames a diarizer's raw ids ("SPEAKER_03", 7, …) to "1", "2", … by first appearance.
    public static func normalize(_ raw: [(id: String, start: Double, end: Double)]) -> [SpeakerTurn] {
        var mapping: [String: String] = [:]
        return raw.filter { $0.end > $0.start }
            .sorted { $0.start < $1.start }
            .map { turn in
                let key: String
                if let existing = mapping[turn.id] { key = existing } else {
                    key = String(mapping.count + 1)
                    mapping[turn.id] = key
                }
                return SpeakerTurn(speakerKey: key, start: turn.start, end: turn.end)
            }
    }

    /// The speaker overlapping [start, end) the most, or nil when nobody does.
    public static func speaker(from start: Double, to end: Double, in turns: [SpeakerTurn]) -> String? {
        var best: (key: String, overlap: Double)?
        for turn in turns {
            let overlap = min(end, turn.end) - max(start, turn.start)
            if overlap > 0, overlap > (best?.overlap ?? 0) { best = (turn.speakerKey, overlap) }
        }
        return best?.key
    }
}
