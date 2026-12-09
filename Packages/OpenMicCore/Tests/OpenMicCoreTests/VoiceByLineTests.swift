import Foundation
import Testing
@testable import OpenMicCore

/// Harvey 2026-12-08: Unknown lines must be decided by voice, not by the nearest speaker.
@Suite("Voice by line")
struct VoiceByLineTests {
    let a = UUID(), b = UUID(), c = UUID(), d = UUID()

    @Test func groupsNeighbouringUnknownLines() {
        let spans = VoiceByLine.spans([
            (a, 0, 2, false), (b, 2.5, 4, false),     // one span, 4 s
            (c, 4.2, 8, true),                         // labeled: breaks it
            (d, 9, 9.8, false)                         // too short alone
        ])
        #expect(spans == [VoiceByLine.Span(lineIDs: [a, b], start: 0, end: 4)])
    }

    @Test func farApartLinesAreSeparate() {
        let spans = VoiceByLine.spans([(a, 0, 2, false), (b, 5, 7, false)])
        #expect(spans.map(\.lineIDs) == [[a], [b]])
    }

    @Test func onlyAStrongMatchLabels() {
        let speakers: [String: [Float]] = ["1": [1, 0, 0], "2": [0, 1, 0]]
        #expect(VoiceByLine.match([0.95, 0.1, 0], among: speakers)?.key == "1")
        #expect(VoiceByLine.match([0.6, 0.6, 0.5], among: speakers) == nil)   // in between: stays Unknown
        #expect(VoiceByLine.match([1, 0], among: speakers) == nil)             // wrong size
        #expect(VoiceByLine.match([], among: speakers) == nil)
    }

    @Test func voiceMatchLevels() {
        #expect(VoiceMatchLevel.allCases.map(\.threshold) == [0.80, 0.72, 0.66])
        #expect(VoiceMatchLevel.stored(nil) == .balanced)
        #expect(VoiceMatchLevel.stored("junk") == .balanced)
        #expect(VoiceMatchLevel.stored("moreMatches").title == "More matches")
    }
}
