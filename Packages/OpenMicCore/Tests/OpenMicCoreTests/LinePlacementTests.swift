import Foundation
import Testing
@testable import OpenMicCore

/// Javier 2026-12-16: tapped lines played other words. Line times must match where the words are.
@Suite("Where a line starts and ends")
struct LinePlacementTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    /// 10 s of audio, 20 s of silence that wasn't saved, then 10 s more.
    var gapped: ClipTimeline {
        ClipTimeline([.init(id: "a", offset: 0, startedAt: t0), .init(id: "b", offset: 10, startedAt: t0.addingTimeInterval(30))])
    }
    /// A 60 s rollover: no silence between the clips.
    var rollover: ClipTimeline {
        ClipTimeline([.init(id: "a", offset: 0, startedAt: t0), .init(id: "b", offset: 60.16, startedAt: t0.addingTimeInterval(60))])
    }
    func words(_ list: [(String, Double, Double)]) -> [WordTime] { list.map { WordTime(text: $0.0, start: $0.1, end: $0.2) } }
    func seconds(_ date: Date) -> Double { (date.timeIntervalSince(t0) * 1000).rounded() / 1000 }

    @Test func aStartInTheQuietEndOfTheClipBeforeMovesToTheLinesOwnClip() throws {
        // "Give" was heard from 9.6, but it is said in the second clip (from 10).
        let placed = try #require(gapped.place(start: 9.6, end: 13, words: words([("Give", 0, 1), (" me", 1, 1.4), (" that.", 1.4, 3.4)])))
        #expect(placed.clipID == "b")
        #expect(seconds(placed.start) == 30)        // was 9.6: 20 s too early
        #expect(seconds(placed.end) == 33)
        #expect(abs(placed.words[1].start - 0.6) < 0.001)   // still at 10.6 in the joined audio
        #expect(placed.words[0].start == 0)
    }

    @Test func aLineInsideOneClipIsUntouched() throws {
        let heard = words([("Hello", 0, 0.5), (" there.", 0.5, 1)])
        let placed = try #require(gapped.place(start: 12, end: 13, words: heard))
        #expect(placed.clipID == "b" && seconds(placed.start) == 32 && seconds(placed.end) == 33)
        #expect(placed.words == heard)
    }

    @Test func aLineThatReallyStartsInTheFirstClipStaysThere() throws {
        let placed = try #require(gapped.place(start: 8, end: 12, words: words([("So", 0, 0.4), (" anyway.", 2.5, 4)])))
        #expect(placed.clipID == "a" && seconds(placed.start) == 8 && seconds(placed.end) == 32)
    }

    @Test func anEndThatBarelyTouchesTheNextClipDoesNotJumpTheSilence() throws {
        let placed = try #require(gapped.place(start: 8, end: 10.04, words: words([("Good", 0, 1), (" night.", 1, 2.04)])))
        #expect(abs(placed.end.timeIntervalSince(t0) - 10.04) < 0.001)
    }

    @Test func aWordAcrossARolloverKeepsItsStart() throws {
        let placed = try #require(rollover.place(start: 59.9, end: 62, words: words([("Wonderful", 0, 0.8), (" idea.", 0.8, 2.1)])))
        #expect(placed.clipID == "a")
        #expect(abs(placed.start.timeIntervalSince(t0) - 59.9) < 0.001)
    }

    @Test func withoutWordTimesOnlyTheLastMomentsMove() throws {
        #expect(try #require(gapped.place(start: 9.5, end: 13)).clipID == "b")
        #expect(try #require(gapped.place(start: 7, end: 13)).clipID == "a")      // 3 s in the first clip: real speech
        #expect(try #require(gapped.place(start: 9.2, end: 10.2)).clipID == "a")  // mostly in the first clip
        #expect(ClipTimeline([]).place(start: 1, end: 2) == nil)
    }
}

@Suite("Split lines at sentence ends")
struct SentenceSplitTests {
    /// Each word lasts 0.3 s, one every 0.4 s; "|" adds a 1 s pause.
    func line(_ text: String) -> (text: String, words: [WordTime]) {
        var time = 0.0, words: [WordTime] = []
        for token in text.split(separator: " ") {
            if token == "|" { time += 1; continue }
            words.append(WordTime(text: " " + token, start: time, end: time + 0.3))
            time += 0.4
        }
        return (words.map(\.text).joined(), words)
    }
    func split(_ text: String) -> [String] {
        let made = line(text)
        return SentenceSplit.split(text: made.text, duration: made.words.last!.end + 0.2, words: made.words)?.map(\.text) ?? ["whole"]
    }

    @Test func eachSentenceBecomesALineWithItsOwnTimes() throws {
        let made = line("The truck came early. Put the boxes here. Is that all?")
        let pieces = try #require(SentenceSplit.split(text: made.text, duration: 4.5, words: made.words))
        #expect(pieces.map(\.text) == ["The truck came early.", "Put the boxes here.", "Is that all?"])
        #expect(pieces[0].start == 0)
        #expect(abs(pieces[1].start - 1.6) < 0.001 && abs(pieces[1].end - 3.1) < 0.001)
        #expect(pieces[2].end == 4.5)                                   // the line's own end
        #expect(pieces.allSatisfy { $0.words[0].start == 0 })           // relative to each new line
        #expect(abs(pieces[1].words[1].start - 0.4) < 0.001)
    }

    @Test func shortRepliesStayUnlessThereIsAPause() {
        #expect(split("Put the boxes here. Great. Is that all?") == ["Put the boxes here. Great.", "Is that all?"])
        #expect(split("Put the boxes here. | Great. | Is that all?") == ["Put the boxes here.", "Great.", "Is that all?"])
    }

    @Test func periodsInsideASentenceDoNotCut() {
        #expect(split("We saw Dr. Feldstein on Monday morning") == ["whole"])
        #expect(split("It was J. Smith who called us") == ["whole"])
        #expect(split("Meet me at 5 p.m. on Monday then") == ["whole"])
        #expect(split("Well I was... thinking about the plan") == ["whole"])
        #expect(split("It costs 3.50 at the shop now") == ["whole"])
        #expect(split("Meet me at 5 p.m. Bring the blue folder.") == ["Meet me at 5 p.m.", "Bring the blue folder."])
    }

    @Test func aLineWhoseWordsDoNotMatchStaysWhole() {
        let made = line("The truck came early. Put the boxes here.")
        #expect(SentenceSplit.split(text: "Something else. Entirely different.", duration: 4, words: made.words) == nil)
        #expect(SentenceSplit.split(text: made.text, duration: 4, words: []) == nil)
        #expect(SentenceSplit.split(text: "One sentence only.", duration: 2, words: line("One sentence only.").words) == nil)
    }
}
