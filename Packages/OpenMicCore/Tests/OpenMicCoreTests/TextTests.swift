import Foundation
import Testing
@testable import OpenMicCore

@Suite("Chunker")
struct ChunkerTests {
    let t0 = Date(timeIntervalSince1970: 1_000)

    @Test func emptyInputHasNoChunks() {
        #expect(Chunker.chunks(from: []).isEmpty)
    }

    @Test func windowsOverlap() {
        let text = (1...100).map { "w\($0)" }.joined(separator: " ")
        let chunks = Chunker.chunks(from: [TranscriptLine(start: t0, text: text)], targetWords: 40, overlapWords: 10)
        #expect(chunks.count == 3)
        #expect(chunks[0].text.hasPrefix("w1 "))
        #expect(chunks[1].text.hasPrefix("w31 "))
        #expect(chunks[2].text.hasSuffix("w100"))
    }

    @Test func keepsSpeakerLabelsInsideChunks() {
        let lines = [
            TranscriptLine(start: t0, text: "we moved the launch", speakerKey: "1"),
            TranscriptLine(start: t0.addingTimeInterval(5), text: "to Friday", speakerKey: "1"),
            TranscriptLine(start: t0.addingTimeInterval(9), text: "I'll tell design", speakerKey: "2"),
        ]
        let chunk = Chunker.chunks(from: lines, speakerName: { $0 == "1" ? "Me" : "Maya" }).first
        #expect(chunk?.text == "Me: we moved the launch to Friday Maya: I'll tell design")
        #expect(chunk?.start == t0)
    }

    @Test func labeledTranscriptMergesSameSpeaker() {
        let lines = [
            TranscriptLine(start: t0, text: "Hi.", speakerKey: "1"),
            TranscriptLine(start: t0, text: " How are you? ", speakerKey: "1"),
            TranscriptLine(start: t0, text: "Good.", speakerKey: "2"),
            TranscriptLine(start: t0, text: "   ", speakerKey: "2"),
            TranscriptLine(start: t0, text: "Unlabeled", speakerKey: nil),
        ]
        let text = Chunker.labeledTranscript(lines) { $0 == "1" ? "Me" : "Speaker \($0)" }
        #expect(text == "Me: Hi. How are you?\nSpeaker 2: Good.\nUnknown: Unlabeled")
    }

    @Test func slicesCoverAllWords() {
        let slices = Chunker.slices(of: "a b c d e f g", maxWords: 3)
        #expect(slices == ["a b c", "d e f", "g"])
        #expect(Chunker.wordCount("  one two\nthree ") == 3)
    }
}
