import Foundation
import Testing
@testable import OpenMicCore

/// Javier 2026-12-16: Whisper conversations made before the word-time fix are re-transcribed
/// automatically. Their old line times are wrong, so speakers and edits carry over by words.
@Suite("Re-transcribe merge when old times are wrong")
struct RetimeMergeTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }
    func old(_ start: TimeInterval, _ end: TimeInterval, _ text: String, _ speaker: String?,
             edited: Bool = false, heard: String? = nil) -> Retranscription.OldLine {
        .init(start: at(start), end: at(end), text: text, speakerKey: speaker, isUserEdited: edited, heard: heard)
    }
    func new(_ start: TimeInterval, _ end: TimeInterval, _ text: String) -> Retranscription.NewLine {
        .init(start: at(start), end: at(end), text: text)
    }

    @Test func speakersFollowTheWordsNotTheOldTimes() {
        // Old times were ~10 s off and overlapping; by time, every new line would get S1.
        let before = [old(0, 28, "Good afternoon everyone. So welcome to the meeting.", "S1"),
                      old(3, 3.02, "Thanks Juan. I have the report on Cherry Road.", "S2")]
        let after = [new(10, 12, "Good afternoon everyone."), new(12.2, 14, "So welcome to the meeting."),
                     new(15, 16.5, "Thanks Juan."), new(16.6, 19, "I have the report on Cherry Road.")]
        let merged = Retranscription.mergeByWords(old: before, new: after)
        #expect(merged.map(\.speakerKey) == ["S1", "S1", "S2", "S2"])
        #expect(merged.map(\.start) == [at(10), at(12.2), at(15), at(16.6)])     // the new, right times
        #expect(merged.allSatisfy { $0.keptOldIndex == nil })
    }

    @Test func anEditReplacesTheNewLinesItsWordsCameFrom() {
        let before = [old(50, 50.02, "Move the launch to the twelfth.", "S1", edited: true,
                          heard: "Let's move the launch to the 12th. Okay."),
                      old(0, 30, "Tell Marco about it.", "S2")]
        let after = [new(20, 22, "Let's move the launch to the 12th."), new(22.1, 22.5, "Okay."),
                     new(23, 25, "Tell Marco about it.")]
        let merged = Retranscription.mergeByWords(old: before, new: after)
        #expect(merged.map(\.text) == ["Move the launch to the twelfth.", "Tell Marco about it."])
        #expect(merged[0].keptOldIndex == 0)
        #expect(merged[0].start == at(20) && merged[0].end == at(22.5))
        #expect(merged[0].speakerKey == "S1" && merged[1].speakerKey == "S2")
    }

    @Test func anEditNoNewLineMatchesStaysWhereItWas() {
        let merged = Retranscription.mergeByWords(old: [old(5, 6, "Call the bank.", "S1", edited: true, heard: "call bank")],
                                                  new: [new(1, 2, "Something different entirely here.")])
        #expect(merged.map(\.text) == ["Something different entirely here.", "Call the bank."])
        #expect(merged[1].keptOldIndex == 0 && merged[1].start == at(5))
    }

    @Test func anUnmatchedLineTakesTheSpeakerJustBeforeIt() {
        let before = [old(0, 5, "We need to finish the budget today.", "S3")]
        let after = [new(1, 3, "We need to finish the budget today."), new(3.5, 4, "Right, absolutely."),
                     new(9, 10, "Completely new words here.")]
        let merged = Retranscription.mergeByWords(old: before, new: after)
        #expect(merged.map(\.speakerKey) == ["S3", "S3", nil])      // 5 s later is too far
    }

    @Test func wordsAreComparedLooselyAndRepeatsCount() {
        #expect(Retranscription.words(in: "Okay, it's 9 Washington St.") == ["okay", "it's", "9", "washington", "st"])
        #expect(Retranscription.common(["bye", "bye", "bye"], ["bye"]) == 1)
    }
}
