import Foundation

/// The owner's enrolled voice ("Me"): a running average of speaker embeddings.
/// Stored on device only. Only the owner's own voice is ever kept (BIPA/TX/WA).
public struct VoiceProfile: Codable, Sendable, Equatable {
    /// Similarity needed to label a speaker "Me".
    public static let matchThreshold: Float = 0.72
    /// Similarity needed to learn from an automatic match (stricter, so the
    /// profile doesn't drift toward someone else's voice).
    public static let learnThreshold: Float = 0.82
    /// Caps how much any single sample can move a mature profile.
    public static let maxWeight = 50

    public private(set) var centroid: [Float]
    public private(set) var samples: Int
    public private(set) var updatedAt: Date

    public init(voice: [Float], at date: Date = .now) {
        centroid = Self.normalized(voice)
        samples = voice.isEmpty ? 0 : 1
        updatedAt = date
    }

    public var isUsable: Bool { !centroid.isEmpty && samples > 0 }

    /// Folds a new sample of the owner's voice into the profile.
    public mutating func add(_ voice: [Float], at date: Date = .now) {
        let sample = Self.normalized(voice)
        guard !sample.isEmpty else { return }
        guard isUsable, centroid.count == sample.count else {
            self = VoiceProfile(voice: voice, at: date)
            return
        }
        let weight = Float(min(samples, Self.maxWeight))
        centroid = Self.normalized(zip(centroid, sample).map { ($0 * weight + $1) / (weight + 1) })
        samples += 1
        updatedAt = date
    }

    /// Cosine similarity with a speaker's voice; 0 when not comparable.
    public func similarity(_ voice: [Float]) -> Float {
        guard isUsable, voice.count == centroid.count else { return 0 }
        return SpeakerWindows.Stitcher.cosine(centroid, voice)
    }

    /// Finds which speaker in a conversation is the owner: the best match at or
    /// above `matchThreshold`. Returns the key and its score.
    public func matchOwner(in voices: [String: [Float]]) -> (key: String, score: Float)? {
        var best: (key: String, score: Float)?
        for key in voices.keys.sorted() {
            let score = similarity(voices[key] ?? [])
            if score >= Self.matchThreshold, score > (best?.score ?? -1) { best = (key, score) }
        }
        return best
    }

    static func normalized(_ v: [Float]) -> [Float] {
        let norm = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return norm > 0 ? v.map { $0 / norm } : []
    }
}
