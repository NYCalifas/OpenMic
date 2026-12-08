import Foundation

/// Lines the diarizer left without a speaker ("Unknown") are decided by their own
/// voice, never by position: each run of unlabeled lines is sampled and compared with
/// the conversation's speakers. Only a strong match labels it; otherwise it stays Unknown.
public enum VoiceByLine {
    /// A run of consecutive unlabeled lines, in seconds from the start of the audio.
    public struct Span: Equatable, Sendable {
        public var lineIDs: [UUID]
        public var start: Double
        public var end: Double
        public var duration: Double { end - start }
    }

    /// Shortest span worth sampling: shorter clips give unreliable voices.
    public static let minimumDuration: Double = 1.5
    /// Longest span sampled at once (more audio doesn't help and costs time).
    public static let maximumDuration: Double = 30

    /// Groups unlabeled lines that follow each other with ≤ `maxGap` s between them.
    /// Lines must be given in time order; labeled lines break a span.
    public static func spans(_ lines: [(id: UUID, start: Double, end: Double, labeled: Bool)],
                             maxGap: Double = 1.0) -> [Span] {
        var spans: [Span] = []
        var current: Span?
        for line in lines {
            guard !line.labeled, line.end > line.start else {
                if let span = current { spans.append(span) }
                current = nil
                continue
            }
            if var span = current, line.start - span.end <= maxGap,
               line.end - span.start <= maximumDuration {
                span.lineIDs.append(line.id)
                span.end = max(span.end, line.end)
                current = span
            } else {
                if let span = current { spans.append(span) }
                current = Span(lineIDs: [line.id], start: line.start, end: line.end)
            }
        }
        if let span = current { spans.append(span) }
        return spans.filter { $0.duration >= minimumDuration }
    }

    /// The speaker whose voice is closest, if it's a strong match (same bar as "Me").
    public static func match(_ voice: [Float], among speakers: [String: [Float]],
                             threshold: Float = VoiceProfile.matchThreshold) -> (key: String, score: Float)? {
        var best: (key: String, score: Float)?
        for (key, known) in speakers.sorted(by: { $0.key < $1.key }) where known.count == voice.count && !voice.isEmpty {
            let score = cosine(known, voice)
            if score >= threshold, score > (best?.score ?? -1) { best = (key, score) }
        }
        return best
    }

    public static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count else { return 0 }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in a.indices { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        return na > 0 && nb > 0 ? dot / (na.squareRoot() * nb.squareRoot()) : 0
    }
}
