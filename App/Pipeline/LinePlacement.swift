import Foundation
import OpenMicCore

extension TranscribedLine {
    /// One line per sentence for Whisper, whose lines can run half a minute. Done after the noise
    /// filter, which looks for repeats within a whole line. Apple already returns short lines.
    func sentences() -> [TranscribedLine] {
        guard engine == .whisper,
              let pieces = SentenceSplit.split(text: text, duration: end - start, words: words) else { return [self] }
        return pieces.map {
            TranscribedLine(start: start + $0.start, end: start + $0.end, text: $0.text, engine: engine, words: $0.words)
        }
    }
}

extension ClipTimeline {
    func place(_ line: TranscribedLine) -> Placement? { place(start: line.start, end: line.end, words: line.words) }
}
