import Foundation
import Testing
@testable import OpenMicCore

/// Builds a transcript: each entry is (seconds after start, speaker, text); lines last 8 s.
private func script(_ entries: [(Double, String?, String)]) -> [MeetingLine] {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    return entries.map {
        MeetingLine(start: t0.addingTimeInterval($0.0), end: t0.addingTimeInterval($0.0 + 8), speaker: $0.1, text: $0.2)
    }
}

/// Discussion: speakers 1-3 trading turns every 15 s from `from` to `to`.
private func discussion(from: Double, to: Double, speakers: [String] = ["1", "2", "3"]) -> [(Double, String?, String)] {
    stride(from: from, to: to, by: 15).enumerated().map { i, t in
        (t, speakers[i % speakers.count], "We should look at the numbers for the launch plan item \(i)")
    }
}

@Suite("Meeting cues")
struct MeetingCueTests {
    @Test func hintsMatchWithWordsInBetween() {
        let cues = MeetingCueLexicon.cues(in: "Okay, let's go ahead and get started.")
        #expect(cues.contains { $0.kind == .start && $0.weight == 2 })
    }

    @Test func apostrophesAndCaseDontMatter() {
        #expect(MeetingCueLexicon.cues(in: "SORRY IM LATE, traffic").first?.kind == .late)
        #expect(MeetingCueLexicon.cues(in: "Thanks, everyone!").first?.kind == .end)
        #expect(MeetingCueLexicon.cues(in: "I’ll send out the notes after this").first?.kind == .end)
    }

    @Test func unrelatedWordsDontMatch() {
        #expect(MeetingCueLexicon.cues(in: "Let me get you a coffee").isEmpty)
        #expect(MeetingCueLexicon.cues(in: "thanks").isEmpty)
        // Too many words in between.
        #expect(MeetingCueLexicon.cues(in: "let's eat lunch and then later maybe get started").filter { $0.kind == .start }.isEmpty)
    }

    @Test func modelCueAddsOrBoosts() {
        let lines = script([(0, "1", "Alright folks, shall we begin?"), (10, "2", "Let's get started")])
        var withModel = lines
        withModel[0].modelCue = .start
        withModel[1].modelCue = .start
        let cues = MeetingBoundaryDetector.cues(for: withModel)
        #expect(cues.first { $0.line == 0 }?.fromModel == true)
        #expect(cues.first { $0.line == 0 }?.weight == 1.5)
        #expect(cues.first { $0.line == 1 }?.weight == 2.5)
    }
}

@Suite("Meeting boundaries")
struct MeetingBoundaryTests {
    @Test func findsMeetingInsideLongerChat() throws {
        var entries: [(Double, String?, String)] = [
            (0, "1", "Did you see the game last night"), (20, "2", "Yeah it was great"),
            (40, "1", "Want a coffee before this"), (60, "2", "Sure"),
            (300, "1", "Hi everyone, can everyone hear me?"), (312, "2", "Yes"), (320, "3", "Loud and clear"),
            (330, "1", "Okay, let's get started"),
        ]
        entries += discussion(from: 345, to: 2000)
        entries += [(2010, "1", "Let's wrap up here. Thanks, everyone"), (2020, "2", "I'll send out the notes"),
                    (2028, "3", "Talk soon")]
        entries += [(2100, "1", "Want to grab lunch"), (2110, "2", "Sure, the usual place")]
        let lines = script(entries)
        let spans = MeetingBoundaryDetector.detect(lines)
        #expect(spans.count == 1)
        let span = try #require(spans.first)
        #expect(span.firstLine == 4)
        #expect(lines[span.lastLine].text == "Talk soon")
        #expect(span.confidence == .high)
        #expect(span.startReason.contains("people taking turns"))
        #expect(span.endReason.contains("quiet"))
        #expect(!span.openAtEnd)
    }

    @Test func casualChatIsNotAMeeting() {
        let lines = script([(0, "1", "Hey, how was your weekend?"), (10, "2", "Good, we went hiking")]
                           + discussion(from: 20, to: 900, speakers: ["1", "2"]))
        #expect(MeetingBoundaryDetector.detect(lines).isEmpty)
    }

    @Test func oneSpeakerTalkingIsNotAMeeting() {
        let lines = script([(0, "1", "Okay let's get started, can everyone hear me")]
                           + discussion(from: 15, to: 900, speakers: ["1"]))
        #expect(MeetingBoundaryDetector.detect(lines).isEmpty)
    }

    @Test func sensitivityChangesTheBar() {
        let lines = script([(0, "1", "Hi everyone"), (15, "2", "Hey"), (30, "3", "Let's wait a few minutes for others to join")]
                           + discussion(from: 45, to: 900))
        #expect(MeetingBoundaryDetector.detect(lines).isEmpty)          // 2 points < 2.5
        var more = MeetingSettings()
        more.sensitivity = .more
        #expect(MeetingBoundaryDetector.detect(lines, settings: more).count == 1)
    }

    @Test func lateArrivalMovesStartBack() throws {
        var entries = discussion(from: 0, to: 400)
        entries.append((400, "4", "Sorry I'm late, what did I miss"))
        entries += discussion(from: 415, to: 1200, speakers: ["1", "2", "4"])
        let spans = MeetingBoundaryDetector.detect(script(entries))
        let span = try #require(spans.first)
        #expect(span.firstLine < 30)                     // moved back toward the start of the talk
        #expect(span.startReason.hasPrefix("already underway"))
    }

    @Test func noClosingEndsAfterLongQuietWithLowConfidence() throws {
        var entries: [(Double, String?, String)] = [(0, "1", "Can everyone hear me? Let's get started")]
        entries += discussion(from: 15, to: 900)
        entries += [(1200.0, "1", "Anyone want lunch")]
        let lines = script(entries)
        let span = try #require(MeetingBoundaryDetector.detect(lines).first)
        #expect(span.confidence == .low)
        #expect(span.endReason.contains("min quiet"))
        #expect(span.lastLine == lines.count - 2)
    }

    @Test func recordingEndingWithoutClosingIsOpen() throws {
        let lines = script([(0, "1", "Okay let's get started, can you all hear me")] + discussion(from: 15, to: 900))
        let span = try #require(MeetingBoundaryDetector.detect(lines).first)
        #expect(span.openAtEnd)
        #expect(span.confidence == .low)
    }

    @Test func oneThanksMidMeetingIsNotTheEnd() throws {
        var entries: [(Double, String?, String)] = [(0, "1", "Let's get started. Can everyone hear me")]
        entries += discussion(from: 15, to: 600)
        entries.append((600, "2", "Thanks everyone for the input on that"))
        entries += discussion(from: 615, to: 1800)                   // keeps going, no quiet
        entries += [(1800, "1", "Let's wrap up. Thanks everyone"), (1810, "2", "Talk soon")]
        let lines = script(entries)
        let span = try #require(MeetingBoundaryDetector.detect(lines).first)
        #expect(span.lastLine == lines.count - 1)
    }

    @Test func iHaveToDropAloneIsNotTheEnd() throws {
        var entries: [(Double, String?, String)] = [(0, "1", "Let's get started. Can everyone hear me")]
        entries += discussion(from: 15, to: 600)
        entries.append((600, "3", "I have to drop, sorry"))
        entries += discussion(from: 680, to: 1200, speakers: ["1", "2"])
        let lines = script(entries)
        let span = try #require(MeetingBoundaryDetector.detect(lines).first)
        #expect(span.lastLine == lines.count - 1)
    }

    @Test func backToBackMeetingsSplit() {
        var entries: [(Double, String?, String)] = [(0, "1", "Can everyone hear me? Let's get started")]
        entries += discussion(from: 15, to: 1780)
        entries += [(1780, "2", "Thanks everyone, I'll send out the notes")]
        entries += [(1800, "1", "Hi everyone, can you all hear me"), (1810, "4", "Yes"),
                    (1820, "5", "Okay let's get started")]
        entries += discussion(from: 1835, to: 3600, speakers: ["1", "4", "5"])
        let spans = MeetingBoundaryDetector.detect(script(entries))
        #expect(spans.count == 2)
        #expect(spans.first?.endReason.contains("new meeting") == true)
        #expect(spans.first?.confidence == .high)
    }

    @Test func closingNearTypicalLengthCountsMore() throws {
        var settings = MeetingSettings()
        #expect(settings.isNearTypicalLength(29 * 60))
        #expect(!settings.isNearTypicalLength(45 * 60))
        settings.typicalLengths = [45]
        #expect(settings.isNearTypicalLength(45 * 60))
        // "Have a good one" (1 point) alone closes only near a typical length (1.5) with "I have to drop" (1).
        var entries: [(Double, String?, String)] = [(0, "1", "Let's get started. Can everyone hear me")]
        entries += discussion(from: 15, to: 1790)
        entries += [(1790, "2", "I have to drop"), (1800, "1", "Okay have a good one")]
        entries += [(1900, "1", "So anyway, about dinner")]
        let span = try #require(MeetingBoundaryDetector.detect(script(entries)).first)
        #expect(span.confidence == .high)
    }

    @Test func offFindsNothing() {
        var settings = MeetingSettings()
        settings.findMeetings = false
        let lines = script([(0, "1", "Let's get started. Can everyone hear me")] + discussion(from: 15, to: 900))
        #expect(MeetingBoundaryDetector.detect(lines, settings: settings).isEmpty)
    }

    @Test func settingsDecodeOlderJSON() throws {
        let decoded = try JSONDecoder().decode(MeetingSettings.self, from: Data(#"{"sensitivity":"more"}"#.utf8))
        #expect(decoded.sensitivity == .more)
        #expect(decoded.quietAfterClosing == 45)
        #expect(decoded.typicalLengths == [30, 60])
        #expect(MeetingSettings.cleanLengths([60, 30, 30, 2, 500]) == [30, 60])
    }
}

@Suite("Meeting cue windows")
struct MeetingCueWindowTests {
    @Test func readsEdgesHintsAndPauses() {
        var entries = discussion(from: 0, to: 3000)
        entries[100].2 = "Okay, let's get started"
        let lines = script(entries)
        let picked = MeetingCueWindows.candidates(lines, edge: 5, around: 2)
        #expect(picked.prefix(5) == [0, 1, 2, 3, 4])
        #expect(picked.contains(100) && picked.contains(98) && picked.contains(102))
        #expect(!picked.contains(50))
        #expect(picked.last == lines.count - 1)
        #expect(MeetingCueWindows.worthReading(lines))
        #expect(!MeetingCueWindows.worthReading(Array(lines.prefix(3))))
    }
}

@Suite("Meeting split and join")
struct MeetingSplitTests {
    private func span(_ first: Int, _ last: Int) -> MeetingSpan {
        MeetingSpan(firstLine: first, lastLine: last, start: .now, end: .now, confidence: .high,
                    startReason: "", endReason: "", cues: [])
    }

    @Test func splitsBeforeMeetingAfter() {
        let pieces = MeetingSplitPlan.pieces(lineCount: 10, spans: [span(3, 6)], words: Array(repeating: 5, count: 10))
        #expect(pieces.map(\.lines) == [0...2, 3...6, 7...9])
        #expect(pieces.map { $0.span != nil } == [false, true, false])
    }

    @Test func shortChatStaysWithMeeting() {
        var words = Array(repeating: 10, count: 10)
        words[0] = 2; words[9] = 3
        let pieces = MeetingSplitPlan.pieces(lineCount: 10, spans: [span(1, 8)], words: words)
        #expect(pieces.isEmpty)                         // all one meeting
        words[0] = 20
        let split = MeetingSplitPlan.pieces(lineCount: 10, spans: [span(1, 8)], words: words)
        #expect(split.map(\.lines) == [0...0, 1...9])
    }

    @Test func wholeConversationIsNothingToSplit() {
        #expect(MeetingSplitPlan.pieces(lineCount: 5, spans: [span(0, 4)], words: [9, 9, 9, 9, 9]).isEmpty)
        #expect(MeetingSplitPlan.pieces(lineCount: 5, spans: [], words: [9, 9, 9, 9, 9]).isEmpty)
    }

    @Test func joinsOpenMeetingAcrossShortQuiet() {
        let settings = MeetingSettings()
        #expect(MeetingJoin.continues(previousOpenAtEnd: true, gap: 150, nextOpensMeeting: false, settings: settings))
        #expect(!MeetingJoin.continues(previousOpenAtEnd: true, gap: 400, nextOpensMeeting: false, settings: settings))
        #expect(!MeetingJoin.continues(previousOpenAtEnd: false, gap: 150, nextOpensMeeting: false, settings: settings))
        #expect(!MeetingJoin.continues(previousOpenAtEnd: true, gap: 150, nextOpensMeeting: true, settings: settings))
    }
}

@Suite("Outcomes and to-do confidence")
struct OutcomesTests {
    @Test func cardAlwaysOnMeetingsWithContent() {
        #expect(OutcomesCard.shows(kind: .meeting, tasks: [], decisions: 1, followUps: 0))
        #expect(!OutcomesCard.shows(kind: .meeting, tasks: [], decisions: 0, followUps: 0))
        #expect(!OutcomesCard.shows(kind: nil, tasks: [TaskItem(task: "Call Bob", owner: "Me")], decisions: 1, followUps: 0))
    }

    @Test func everydayNeedsAClearCommitment() {
        let vague = TaskItem(task: "Maybe try out the new place someday", owner: "Me")
        let unowned = TaskItem(task: "Book the room", owner: "Speaker 2")
        let dated = TaskItem(task: "Book the room", owner: "Speaker 2", dueDate: .now)
        let named = TaskItem(task: "Pick up the kids", owner: "Me")
        #expect(!OutcomesCard.shows(kind: .everyday, tasks: [vague, unowned], decisions: 0, followUps: 0))
        #expect(OutcomesCard.shows(kind: .everyday, tasks: [dated], decisions: 0, followUps: 0))
        #expect(OutcomesCard.shows(kind: .everyday, tasks: [named], decisions: 0, followUps: 0))
    }

    @Test func confidenceFromCommitmentWordsOrDate() {
        #expect(!TaskConfidence.needsReview(task: "Send the deck", hasDueDate: false, sourceText: "I'll take care of that"))
        #expect(!TaskConfidence.needsReview(task: "Look into pricing", hasDueDate: false, sourceText: "Can you look into pricing?"))
        #expect(!TaskConfidence.needsReview(task: "Send the deck", hasDueDate: true, sourceText: "the deck"))
        #expect(TaskConfidence.needsReview(task: "Send the deck", hasDueDate: false, sourceText: "The deck looked good"))
        #expect(TaskConfidence.needsReview(task: "Maybe explore AI tools", hasDueDate: true, sourceText: "I'll do it"))
    }

    @Test func reviewedListsKeepUnsureOnesOut() {
        let unsure = TaskItem(task: "Send the deck", owner: "Me", needsReview: true)
        let sure = TaskItem(task: "Call Bob", owner: "Me")
        let entries = [unsure, sure].map {
            TaskEntry(item: $0, conversationID: UUID(), conversationTitle: "", conversationDate: .now)
        }
        #expect(TaskBoard.filter(entries, list: .mine).map(\.item.task) == ["Call Bob"])
        #expect(TaskBoard.needingReview(entries).map(\.item.task) == ["Send the deck"])
    }

    @Test func mergeKeepsExistingToDosOutOfReview() {
        let old = TaskItem(task: "Send the deck", owner: "Me")
        var fresh = TaskItem(task: "Send the deck", owner: "Me")
        fresh.needsReview = true
        let merged = SummaryMerge.mergeTasks(existing: [old], fresh: [fresh])
        #expect(merged.first?.needsReview == false)
        let brandNew = SummaryMerge.mergeTasks(existing: [], fresh: [fresh])
        #expect(brandNew.first?.needsReview == true)
    }
}
