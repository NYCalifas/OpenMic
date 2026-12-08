import Foundation

/// Speaker labeling in bounded windows, so memory stays flat however long a
/// conversation runs (10 min of 16 kHz Float32 ≈ 38 MB instead of 230 MB/hour).
public enum SpeakerWindows {
    /// Groups consecutive clips into windows of at most `maxDuration` seconds.
    /// A clip longer than the limit gets a window of its own.
    public static func plan<ID>(_ clips: [(id: ID, duration: TimeInterval)], maxDuration: TimeInterval = 600) -> [[ID]] {
        var windows: [[ID]] = []
        var current: [ID] = []
        var length: TimeInterval = 0
        for clip in clips {
            if !current.isEmpty, length + clip.duration > maxDuration {
                windows.append(current)
                current = []
                length = 0
            }
            current.append(clip.id)
            length += clip.duration
        }
        if !current.isEmpty { windows.append(current) }
        return windows
    }

    /// Keeps "Speaker 2" the same person across windows by comparing voice
    /// embeddings (cosine similarity of per-speaker averages). Embeddings stay in
    /// memory for this conversation only and are never stored.
    public struct Stitcher: Sendable {
        public var threshold: Float
        private var voices: [String: (sum: [Float], count: Int)] = [:]
        private var order: [String] = []

        public init(threshold: Float = 0.6) { self.threshold = threshold }

        /// Renames one window's speakers to conversation-wide keys "1", "2", …
        public mutating func add(_ turns: [SpeakerTurn], voices windowVoices: [String: [Float]]) -> [SpeakerTurn] {
            var mapping: [String: String] = [:]
            var taken = Set<String>()
            // Longest talkers first: their voices are the most reliable to match.
            let talkTime = Dictionary(turns.map { ($0.speakerKey, $0.end - $0.start) }, uniquingKeysWith: +)
            for local in talkTime.keys.sorted(by: { talkTime[$0, default: 0] > talkTime[$1, default: 0] }) {
                let voice = windowVoices[local] ?? []
                var best: (key: String, score: Float)?
                if !voice.isEmpty {
                    for key in order where !taken.contains(key) {
                        guard let known = voices[key], known.sum.count == voice.count else { continue }
                        let score = Self.cosine(known.sum, voice)
                        if score >= threshold, score > (best?.score ?? -1) { best = (key, score) }
                    }
                } else if order.contains(local), !taken.contains(local) {
                    best = (local, 1)            // no embeddings: keep the diarizer's own order
                }
                guard let key = best?.key else { continue }       // new speaker: numbered below
                mapping[local] = key
                taken.insert(key)
                remember(voice, as: key)
            }
            // New speakers are numbered in the order they first speak, so the first
            // voice of a conversation is "Speaker 1".
            let firstSpoke = Dictionary(turns.map { ($0.speakerKey, $0.start) }, uniquingKeysWith: min)
            for local in firstSpoke.keys.sorted(by: { firstSpoke[$0, default: 0] < firstSpoke[$1, default: 0] })
            where mapping[local] == nil {
                let key = String(order.count + 1)
                order.append(key)
                mapping[local] = key
                remember(windowVoices[local] ?? [], as: key)
            }
            return turns.map { SpeakerTurn(speakerKey: mapping[$0.speakerKey] ?? $0.speakerKey, start: $0.start, end: $0.end) }
        }

        /// Average voice per conversation-wide speaker key ("1", "2", …), for
        /// matching against the owner's enrolled voice.
        public var speakerVoices: [String: [Float]] {
            voices.mapValues { entry in entry.sum.map { $0 / Float(entry.count) } }
        }

        private mutating func remember(_ voice: [Float], as key: String) {
            guard !voice.isEmpty else { return }
            let known = voices[key]
            let sum = known.map { zip($0.sum, voice).map(+) } ?? voice
            voices[key] = (sum, (known?.count ?? 0) + 1)
        }

        static func cosine(_ a: [Float], _ b: [Float]) -> Float {
            var dot: Float = 0, na: Float = 0, nb: Float = 0
            for i in a.indices { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
            return na > 0 && nb > 0 ? dot / (na.squareRoot() * nb.squareRoot()) : 0
        }
    }
}
