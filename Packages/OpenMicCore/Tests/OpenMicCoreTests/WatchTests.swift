import Foundation
import Testing
@testable import OpenMicCore

@Suite("Watch link")
struct WatchLinkTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func commandsRoundTrip() throws {
        let commands: [WatchCommand] = [.refresh, .setListening(false), .setMic("AirPods"),
                                        .completeTodo(id: UUID(), done: true), .ask("What did Maya say?"),
                                        .flag(at: now), .hello(supportsDoubleTap: false)]
        for command in commands {
            let packed = try WatchWire.pack(command)
            #expect(try WatchWire.unpack(WatchCommand.self, from: packed) == command)
        }
    }

    @Test func replyRoundTrip() throws {
        let snapshot = WatchSnapshot(status: .listening, since: now, mic: "iPhone",
                                     todos: [WatchTodo(id: UUID(), task: "Send numbers", detail: "Budget review")],
                                     conversationsToday: 6, talkSecondsToday: 4_320, updatedAt: now)
        let reply = WatchReply(snapshot: snapshot, answer: WatchAnswer(question: "q", text: "a", sourceTitle: "t"))
        #expect(try WatchWire.unpack(WatchReply.self, from: WatchWire.pack(reply)) == reply)
    }

    @Test func missingPayloadThrows() {
        #expect(throws: WatchWire.WireError.missingPayload) { try WatchWire.unpack(WatchCommand.self, from: [:]) }
    }

    @Test func onlyLateSafeCommandsQueue() {
        #expect(WatchCommand.flag(at: now).canQueue)
        #expect(WatchCommand.completeTodo(id: UUID(), done: true).canQueue)
        #expect(!WatchCommand.setListening(true).canQueue)
        #expect(!WatchCommand.ask("x").canQueue)
    }

    @Test func snapshotCapsTodosButKeepsCount() {
        let todos = (0..<30).map { WatchTodo(id: UUID(), task: "t\($0)", detail: "") }
        let snapshot = WatchSnapshot(status: .paused, todos: todos)
        #expect(snapshot.todos.count == WatchSnapshot.todoLimit)
        #expect(snapshot.openTodoCount == 30)
        #expect(!snapshot.wantsListening)
        #expect(WatchSnapshot(status: .interrupted).wantsListening)
    }

    @Test func mineListMatchesIPhoneRules() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let due = now.addingTimeInterval(86_400)
        let entries = [
            TaskEntry(item: TaskItem(task: "Theirs", owner: "Maya"), conversationID: UUID(),
                      conversationTitle: "A", conversationDate: now),
            TaskEntry(item: TaskItem(task: "Done", owner: "Me", isDone: true), conversationID: UUID(),
                      conversationTitle: "B", conversationDate: now),
            TaskEntry(item: TaskItem(task: "Undated", owner: "Me"), conversationID: UUID(),
                      conversationTitle: "Coffee with Alex", conversationDate: now),
            TaskEntry(item: TaskItem(task: "Send Q1 numbers", owner: "Me", dueDate: due), conversationID: UUID(),
                      conversationTitle: "Budget review", conversationDate: now.addingTimeInterval(-3_600)),
        ]
        let todos = WatchTodo.mine(from: entries, now: now, calendar: calendar)
        #expect(todos.map(\.task) == ["Send Q1 numbers", "Undated"])
        #expect(todos[0].detail == "Due tomorrow · Budget review")
        #expect(todos[1].detail == "Coffee with Alex")
    }
}

@Suite("Flag this moment")
struct FlaggedMomentTests {
    let tap = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func windowLooksBackFurtherThanAhead() {
        let flag = FlaggedMoment(at: tap)
        #expect(flag.covers(start: tap.addingTimeInterval(-40), end: tap.addingTimeInterval(-35)))
        #expect(flag.covers(start: tap.addingTimeInterval(10), end: tap.addingTimeInterval(20)))
        #expect(!flag.covers(start: tap.addingTimeInterval(-90), end: tap.addingTimeInterval(-50)))
        #expect(!flag.covers(start: tap.addingTimeInterval(20), end: tap.addingTimeInterval(30)))
        // A long line that spans the whole window still counts.
        #expect(flag.covers(start: tap.addingTimeInterval(-120), end: tap.addingTimeInterval(120)))
    }

    @Test func doubleTapIsOneFlag() {
        var ledger = FlagLedger()
        let first = ledger.add(FlaggedMoment(at: tap))
        let repeatTap = ledger.add(FlaggedMoment(at: tap.addingTimeInterval(4)))
        let later = ledger.add(FlaggedMoment(at: tap.addingTimeInterval(60)))
        #expect(first)
        #expect(!repeatTap)
        #expect(later)
        #expect(ledger.moments.count == 2)
    }

    @Test func findsFlaggedLines() {
        let ledger = FlagLedger(moments: [FlaggedMoment(at: tap)])
        let lines: [(id: Int, start: Date, end: Date)] = [
            (1, tap.addingTimeInterval(-100), tap.addingTimeInterval(-60)),
            (2, tap.addingTimeInterval(-30), tap.addingTimeInterval(-20)),
            (3, tap.addingTimeInterval(5), tap.addingTimeInterval(8)),
            (4, tap.addingTimeInterval(40), tap.addingTimeInterval(50)),
        ]
        #expect(ledger.flaggedLineIDs(lines) == [2, 3])
        #expect(ledger.moments(from: tap.addingTimeInterval(-600), to: tap.addingTimeInterval(-40)).count == 1)
        #expect(ledger.moments(from: tap.addingTimeInterval(-600), to: tap.addingTimeInterval(-50)).isEmpty)
        #expect(ledger.moments(from: tap.addingTimeInterval(100), to: tap.addingTimeInterval(200)).isEmpty)
    }

    @Test func flagStyleDefaultsToDoubleTapAndSurvivesOldSnapshots() throws {
        #expect(WatchSnapshot(status: .idle).flagStyle == .doubleTapOnly)
        #expect(WatchSnapshot(status: .idle, flagStyle: .bigButton).flagStyle == .bigButton)
        var old = WatchSnapshot(status: .idle)
        old.flagStyleRaw = nil                       // saved before the setting existed
        let decoded = try WatchWire.unpack(WatchSnapshot.self, from: WatchWire.pack(old))
        #expect(decoded.flagStyle == .doubleTapOnly)
        #expect(Set(WatchFlagStyle.allCases.map(\.previewImage)).count == 3)
    }

    @Test func purgeDropsOldFlags() {
        var ledger = FlagLedger(moments: [FlaggedMoment(at: tap), FlaggedMoment(at: tap.addingTimeInterval(1_000))])
        ledger.purge(before: tap.addingTimeInterval(500))
        #expect(ledger.moments.count == 1)
    }

    @Test func digestQuotesFlaggedLinesAndSuggestsATodo() {
        let flag = FlaggedMoment(at: tap)
        func line(_ id: Int, _ from: TimeInterval, _ to: TimeInterval, _ text: String, _ speaker: String) -> FlagLine<Int> {
            FlagLine(id: id, start: tap.addingTimeInterval(from), end: tap.addingTimeInterval(to), text: text, speaker: speaker)
        }
        let lines = [
            line(1, -90, -80, "Marketing stays flat.", "Maya"),
            line(2, -20, -15, "The review moves to Thursday.", "Maya"),
            line(3, -10, -6, "I need your numbers by Wednesday.", "Maya"),
            line(4, 4, 6, "Got it.", "You"),
        ]
        let digests = FlagDigest.make(moments: [flag, FlaggedMoment(at: tap.addingTimeInterval(3_600))], lines: lines)
        #expect(digests.count == 1)
        #expect(digests[0].lineIDs == [2, 3, 4])
        #expect(digests[0].excerpt.hasPrefix("Maya: The review moves to Thursday. Maya: I need"))
        #expect(digests[0].suggestedTask == "Follow up with Maya: I need your numbers by Wednesday.")
    }

    @Test func suggestionSkipsSmallTalk() {
        let small = [FlagLine(id: 1, start: tap.addingTimeInterval(-5), end: tap, text: "Perfect, I'll take it.", speaker: "Dr. Lee"),
                     FlagLine(id: 2, start: tap.addingTimeInterval(-20), end: tap.addingTimeInterval(-15), text: "Great.", speaker: "You")]
        // "I'll take it" isn't a task, so the suggestion names the person instead.
        #expect(FlagDigest.suggestedTask(small, tappedAt: tap) == "Follow up with Dr. Lee on this moment")
        let chat = [FlagLine(id: 1, start: tap.addingTimeInterval(-5), end: tap, text: "That's so funny.", speaker: "Alex")]
        #expect(FlagDigest.suggestedTask(chat, tappedAt: tap) == "Follow up with Alex on this moment")
        let mine = [FlagLine(id: 1, start: tap.addingTimeInterval(-5), end: tap, text: "I'll send the deck tonight.", speaker: "You")]
        #expect(FlagDigest.suggestedTask(mine, tappedAt: tap) == "Follow up: I'll send the deck tonight.")
    }

    @Test func clipCutsAtAWord() {
        #expect(FlagDigest<Int>.clip("short", to: 10) == "short")
        #expect(FlagDigest<Int>.clip("one two three four", to: 10) == "one two…")
    }

    @Test func askUnderstandsFlagQuestions() {
        #expect(FlagHint.matches("What did I flag today?"))
        #expect(FlagHint.matches("show flagged moments"))
        #expect(!FlagHint.matches("what about the flagship store"))
        let moments = [FlaggedMoment(at: tap)]
        #expect(FlagHint.passage(startingAt: tap.addingTimeInterval(-100), isNear: moments))
        #expect(!FlagHint.passage(startingAt: tap.addingTimeInterval(-200), isNear: moments))
        #expect(!FlagHint.passage(startingAt: tap.addingTimeInterval(30), isNear: moments))
    }

    @Test func olderWatchesGetTheFlagButton() {
        #expect(DoubleTapSupport.isSupported(machine: "Watch7,1"))      // Series 9
        #expect(DoubleTapSupport.isSupported(machine: "Watch7,5"))      // Ultra 2
        #expect(DoubleTapSupport.isSupported(machine: "Watch8,2"))
        #expect(!DoubleTapSupport.isSupported(machine: "Watch6,14"))    // Series 8
        #expect(DoubleTapSupport.isSupported(machine: "arm64"))         // simulator
        #expect(WatchFlagStyle.doubleTapOnly.effective(supportsDoubleTap: false) == .topButton)
        #expect(WatchFlagStyle.doubleTapOnly.effective(supportsDoubleTap: nil) == .doubleTapOnly)
        #expect(WatchFlagStyle.bigButton.effective(supportsDoubleTap: false) == .bigButton)
    }
}
