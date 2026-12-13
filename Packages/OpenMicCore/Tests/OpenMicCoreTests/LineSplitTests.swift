import Foundation
import Testing
@testable import OpenMicCore

@Suite("Split lines where the voice changes")
struct LineSplitTests {
    /// " word" pieces, 0.4 s each, back to back from `from`.
    private func words(_ text: String, from: Double = 0) -> [WordTime] {
        text.split(separator: " ").enumerated().map { index, word in
            WordTime(text: (index == 0 && from == 0 ? "" : " ") + word, start: from + Double(index) * 0.4,
                     end: from + Double(index) * 0.4 + 0.35)
        }
    }

    @Test func splitsAtTheVoiceChange() {
        let first = words("Milk the campus has like eight, is it?")          // 8 words, 0–3.15 s
        let second = words("Milford has eight. Okay, let's check.", from: 3.2) // 6 words
        let all = first + second
        let text = all.map(\.text).joined()
        let turns = [SpeakerTurn(speakerKey: "1", start: 10, end: 13.1), SpeakerTurn(speakerKey: "2", start: 13.1, end: 30)]
        let pieces = LineSplit.split(text: text, words: all, lineStart: 10, turns: turns)
        #expect(pieces?.count == 2)
        #expect(pieces?[0].text == "Milk the campus has like eight, is it?")
        #expect(pieces?[0].speakerKey == "1")
        #expect(pieces?[1].text == "Milford has eight. Okay, let's check.")
        #expect(pieces?[1].speakerKey == "2")
        #expect(pieces?[1].start == 3.2)
        #expect(pieces?[1].words.first?.start == 0)   // relative to the new line
    }

    @Test func oneVoiceStaysWhole() {
        let all = words("Is what I have on the screen correct so far?")
        let turns = [SpeakerTurn(speakerKey: "1", start: 0, end: 30)]
        #expect(LineSplit.split(text: all.map(\.text).joined(), words: all, lineStart: 0, turns: turns) == nil)
    }

    @Test func aBlipIsNotItsOwnLine() {
        // One word from another voice (a cough, a clipped "yeah") stays in the line.
        let all = words("Let me just double check that one more time please")
        let turns = [SpeakerTurn(speakerKey: "1", start: 0, end: 1.6), SpeakerTurn(speakerKey: "2", start: 1.6, end: 1.95),
                     SpeakerTurn(speakerKey: "1", start: 1.95, end: 30)]
        #expect(LineSplit.split(text: all.map(\.text).joined(), words: all, lineStart: 0, turns: turns) == nil)
    }

    @Test func editedOrMismatchedTextIsNotSplit() {
        let all = words("Milk the campus has like eight") + words("Milford has eight today", from: 2.4)
        let turns = [SpeakerTurn(speakerKey: "1", start: 0, end: 2.4), SpeakerTurn(speakerKey: "2", start: 2.4, end: 9)]
        #expect(LineSplit.split(text: "Does the campus have eight? Milford has eight today", words: all,
                                lineStart: 0, turns: turns) == nil)
    }

    @Test func uncoveredWordsStayWithTheirNeighbour() {
        let all = words("So where are we on the numbers") + words("We're four percent over on travel", from: 3)
        // A gap with no turn between 2.0 and 3.4 s.
        let turns = [SpeakerTurn(speakerKey: "1", start: 0, end: 2.0), SpeakerTurn(speakerKey: "2", start: 3.4, end: 9)]
        let pieces = LineSplit.split(text: all.map(\.text).joined(), words: all, lineStart: 0, turns: turns)
        #expect(pieces?.map(\.speakerKey) == ["1", "2"])
        #expect(pieces?.first?.text == "So where are we on the numbers We're")
    }

    @Test func wordTimesRoundTrip() {
        let all = words("one two three")
        #expect(WordTime.decode(WordTime.encode(all)) == all)
        #expect(WordTime.encode([]) == nil)
        #expect(WordTime.decode(nil).isEmpty)
    }
}
