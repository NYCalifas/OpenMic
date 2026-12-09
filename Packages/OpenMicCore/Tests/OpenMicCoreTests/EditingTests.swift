import Foundation
import Testing
@testable import OpenMicCore

@Suite("Source links")
struct SourceLinkTests {
    let t0 = Date(timeIntervalSince1970: 1_000)

    @Test func numbersLinesAndMapsBackToSegments() {
        let a = UUID(), b = UUID(), c = UUID()
        let lines = [
            TranscriptLine(id: a, start: t0, text: "We moved the launch to Friday.", speakerKey: "1"),
            TranscriptLine(id: b, start: t0, text: "   ", speakerKey: "2"),
            TranscriptLine(id: c, start: t0, text: "I'll tell design.", speakerKey: "2"),
        ]
        let numbered = NumberedTranscript(lines: lines) { $0 == "1" ? "Me" : "Maya" }
        #expect(numbered.text == "[1] Me: We moved the launch to Friday.\n[2] Maya: I'll tell design.")
        #expect(numbered.sourceIDs(for: [2, 1, 2, 9]) == [a, c])
    }

    @Test func matcherFindsBestLines() {
        let a = UUID(), b = UUID()
        let lines = [(id: a, text: "Budget review is Tuesday"), (id: b, text: "Launch moves to Friday")]
        #expect(SourceMatcher.match("The launch is now Friday", in: lines) == [b])
        #expect(SourceMatcher.match("", in: lines).isEmpty)
    }
}

@Suite("Summary merge")
struct SummaryMergeTests {
    @Test func lockedTextsSurviveRegeneration() {
        let pinned = SourcedText(text: "Launch moved to Friday.", isPinned: true)
        let edited = SourcedText(text: "John owns the deck.", isUserEdited: true)
        let existing = [pinned, SourcedText(text: "Old sentence."), edited]
        let fresh = [SourcedText(text: "Launch moved to Friday"), SourcedText(text: "Design gets a heads-up.")]
        let merged = SummaryMerge.mergeTexts(existing: existing, fresh: fresh)
        #expect(merged.map(\.text) == ["Launch moved to Friday.", "Design gets a heads-up.", "John owns the deck."])
    }

    @Test func editedTextReplacesItsRegeneratedVersion() {
        let src = UUID()
        let edited = SourcedText(text: "Launch moved to Friday the 14th", sourceIDs: [src], isUserEdited: true)
        let fresh = [SourcedText(text: "Launch moved to Friday", sourceIDs: [src])]
        #expect(SummaryMerge.mergeTexts(existing: [edited], fresh: fresh) == [edited])
    }

    @Test func tasksKeepUserState() {
        let src = UUID()
        let due = Date(timeIntervalSince1970: 5_000)
        let done = TaskItem(task: "Send the deck to design", owner: "Me", sourceIDs: [src], isDone: true, dueDate: due)
        let deleted = TaskItem(task: "Book a room", owner: "Maya", isDeleted: true)
        let edited = TaskItem(task: "Call John about pricing", owner: "John", isUserEdited: true)
        let fresh = [
            TaskItem(task: "Send deck to design team", owner: "Me", sourceIDs: [src]),
            TaskItem(task: "Book a room", owner: "Maya"),
            TaskItem(task: "Call Jon about pricing", owner: "Me"),
            TaskItem(task: "Draft release notes", owner: "Me"),
        ]
        let merged = SummaryMerge.mergeTasks(existing: [done, deleted, edited], fresh: fresh)
        #expect(merged.count == 4)
        #expect(merged[0].id == done.id && merged[0].isDone && merged[0].dueDate == due)
        #expect(merged[1].isDeleted)
        #expect(merged[2].task == "Call John about pricing" && merged[2].owner == "John")
        #expect(merged[3].task == "Draft release notes" && !merged[3].hasUserState)
    }

    @Test func untouchedStaleTasksDrop() {
        let stale = TaskItem(task: "Something nobody said", owner: "Me")
        let merged = SummaryMerge.mergeTasks(existing: [stale], fresh: [])
        #expect(merged.isEmpty)
    }
}

@Suite("Personal vocabulary")
struct VocabularyTests {
    @Test func findsWordSubstitutions() {
        let subs = TextDiff.substitutions(from: "Jon said the cubernetes rollout slipped.",
                                          to: "John said the Kubernetes rollout slipped.")
        #expect(subs.map(\.from) == ["Jon", "cubernetes"])
        #expect(subs.map(\.to) == ["John", "Kubernetes"])
    }

    @Test func ignoresLongRewrites() {
        #expect(TextDiff.substitutions(from: "a b c d e", to: "v w x y z").isEmpty)
    }

    @Test func learnsAfterTwoCorrections() {
        var vocab = PersonalVocabulary()
        vocab.learn(from: "Ask Jon", to: "Ask John")
        #expect(vocab.terms.isEmpty)
        vocab.learn(from: "Jon agreed", to: "John agreed")
        #expect(vocab.terms == ["John"])
        vocab.remove("John")
        #expect(vocab.terms.isEmpty)
    }

    @Test func skipsCaseOnlyAndStopWordEdits() {
        var vocab = PersonalVocabulary()
        for _ in 0..<3 {
            vocab.learn(from: "ask maya", to: "ask Maya")
            vocab.learn(from: "an apple", to: "the apple")
        }
        #expect(vocab.terms.isEmpty)
    }
}

@Suite("To-do board")
struct TaskBoardTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let conversation = UUID()

    func entry(_ task: String, owner: String = "Me", due: TimeInterval? = nil, done: Bool = false,
               tags: [TaskTag] = [], snoozed: TimeInterval? = nil, place: String? = nil) -> TaskEntry {
        var item = TaskItem(task: task, owner: owner, dueDate: due.map { now.addingTimeInterval($0) }, tags: tags,
                            snoozedUntil: snoozed.map { now.addingTimeInterval($0) })
        if done { item.setDone(true, at: now) }
        return TaskEntry(item: item, conversationID: conversation, conversationTitle: "Sync", conversationDate: now, placeName: place)
    }

    @Test func threeTabsNoRepeats() {
        let entries = [
            entry("a"), entry("b", owner: "Maya"), entry("c", due: 86_400), entry("d", done: true),
            entry("e", snoozed: 3_600), entry("f", tags: [.errand]), entry("g", owner: "Speaker 2"),
            entry("h", owner: "You"), entry("i", owner: "Unknown"),
        ]
        let mine = TaskBoard.filter(entries, list: .mine, now: now).map(\.item.task)
        let others = TaskBoard.filter(entries, list: .others, now: now).map(\.item.task)
        let done = TaskBoard.filter(entries, list: .done, now: now).map(\.item.task)
        let unowned = TaskBoard.needingOwner(entries).map(\.item.task)
        #expect(mine == ["a", "c", "e", "f", "h"])          // snoozed stays in Mine, under its snooze date
        #expect(others == ["b"])
        #expect(done == ["d"])
        #expect(unowned == ["g", "i"])
        #expect(Set(mine + others + done + unowned).count == entries.count)   // each to-do in exactly one place
        #expect(TaskBoard.filter(entries, list: .mine, tag: .errand, now: now).map(\.item.task) == ["f"])
        #expect(TaskBoard.count(entries, list: .mine, tag: .errand, now: now) == 1)   // counts follow the tag filter
    }

    @Test func groupsByPersonWithMeFirstAndUnassignedLast() {
        let entries = [entry("a", owner: "Zoe"), entry("b"), entry("c", owner: "Adam"), entry("d", owner: "Speaker 1"),
                       entry("e", owner: "you")]
        let groups = TaskBoard.groups(entries, by: .person, list: .others, now: now)
        #expect(groups.map(\.title) == ["Me", "Adam", "Zoe", "Unassigned"])
        #expect(groups.first?.entries.count == 2)
    }

    @Test func snoozedSortsBySnoozeDate() {
        let entries = [entry("later", due: 86_400 * 3), entry("snoozed", snoozed: 3_600), entry("none")]
        #expect(TaskBoard.groups(entries, by: .date, list: .mine, now: now).flatMap(\.entries).map(\.item.task)
            == ["snoozed", "later", "none"])
    }

    @Test func groupsByDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let entries = [entry("late", due: -86_400 * 2), entry("soon", due: 86_400), entry("none")]
        let groups = TaskBoard.groups(entries, by: .date, list: .mine, now: now, calendar: calendar)
        #expect(groups.map(\.title) == ["Overdue", "Tomorrow", "No Date"])
    }

    @Test func groupsByPlaceWithUnknownLast() {
        let entries = [entry("a"), entry("b", place: "Office")]
        #expect(TaskBoard.groups(entries, by: .place, list: .mine, now: now).map(\.title) == ["Office", "No place"])
    }

    @Test func parsesDueDatesAndTags() {
        #expect(DueDateParser.parse("2026-12-15") != nil)
        #expect(DueDateParser.parse("") == nil)
        #expect(DueDateParser.parse("next week") == nil)
        #expect(TaskTag(loose: "follow up") == .followUp)
        #expect(TaskTag(loose: "WORK") == .work)
        #expect(TaskTag(loose: "misc") == nil)
    }

    @Test func decodesOlderTaskData() throws {
        let json = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","task":"Call","owner":"Me"}"#
        let item = try JSONDecoder().decode(TaskItem.self, from: Data(json.utf8))
        #expect(item.tags.isEmpty && !item.isDone && item.sourceIDs.isEmpty)
    }

    @Test func mergeKeepsSnoozeAndReminderLink() {
        var old = TaskItem(task: "Send the deck", owner: "Me", snoozedUntil: now, reminderID: "R1")
        old.setDone(true, at: now)
        let fresh = TaskItem(task: "Send the deck", owner: "Me", dueDate: now)
        let merged = SummaryMerge.mergeTasks(existing: [old], fresh: [fresh])
        #expect(merged.first?.reminderID == "R1" && merged.first?.snoozedUntil == now)
        #expect(merged.first?.dueDate == now && merged.first?.completedAt == now)
    }
}

@Suite("Talk time")
struct TalkTimeTests {
    var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    let day = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func countsEachConversationOnce() {
        var ledger = TalkTimeLedger()
        let id = UUID()
        let first = ledger.record(id, start: day, duration: 600, calendar: calendar)
        let again = ledger.record(id, start: day, duration: 600, calendar: calendar)
        #expect(first && !again)
        ledger.record(UUID(), start: day.addingTimeInterval(-86_400), duration: 300, calendar: calendar)
        #expect(ledger.total == 900)
        #expect(ledger.seconds(on: day, calendar: calendar) == 600)
        let week = ledger.lastDays(7, endingOn: day, calendar: calendar)
        #expect(week.count == 7)
        #expect(week.suffix(2).map(\.seconds) == [300, 600])
    }

    @Test func survivesEncoding() throws {
        var ledger = TalkTimeLedger()
        ledger.record(UUID(), start: day, duration: 42, calendar: calendar)
        let copy = try JSONDecoder().decode(TalkTimeLedger.self, from: JSONEncoder().encode(ledger))
        #expect(copy == ledger)
    }
}

@Suite("Owner voice")
struct OwnerVoiceTests {
    @Test func speaksToTheOwnerAsYou() {
        #expect(OwnerVoice.rewrite("Me is reminded to do laundry tomorrow.") == "You are reminded to do laundry tomorrow.")
        #expect(OwnerVoice.rewrite("Me needs to call Alex. Me agreed to bring cake.")
                == "You need to call Alex. You agreed to bring cake.")
        #expect(OwnerVoice.rewrite("Alex asked Me to pick up Me's keys.") == "Alex asked you to pick up your keys.")
        #expect(OwnerVoice.rewrite("Me goes to the gym.") == "You go to the gym.")
        #expect(OwnerVoice.rewrite("A party for Alex is scheduled at 4:30.") == "A party for Alex is scheduled at 4:30.")
        #expect(OwnerVoice.rewrite("Meet at the Memorial.") == "Meet at the Memorial.")
    }
}

@Suite("Summary layout")
struct SummaryLayoutTests {
    let items = [
        SourcedText(text: "Maya and Daniel reviewed the Q1 budget.", group: 0),
        SourcedText(text: "Marketing is capped at $40K.", group: 1, label: "Decisions"),
        SourcedText(text: "Launch moves to Friday.", group: 1, label: "Decisions"),
        SourcedText(text: "Vendor pricing is pending.", group: 2),
        SourcedText(text: "Maya is worried about the event budget.", group: 2),
        SourcedText(text: "Only one point here.", group: 3, label: "Risks"),
    ]

    @Test func groupsNeighborsIntoBlocks() {
        let blocks = SummaryLayout.blocks(items)
        #expect(blocks.count == 4)
        #expect(blocks[1].isList && blocks[1].label == "Decisions" && blocks[1].items.count == 2)
        #expect(!blocks[0].isList && !blocks[2].isList)
        #expect(!blocks[3].isList)              // a label with one point stays a plain line
    }

    @Test func plainTextUsesLineBreaksAndBullets() {
        #expect(SummaryLayout.plainText(Array(items.prefix(4))) == """
        Maya and Daniel reviewed the Q1 budget.

        Decisions:
        • Marketing is capped at $40K.
        • Launch moves to Friday.

        Vendor pricing is pending.
        """)
    }

    @Test func decodesItemsSavedBeforeGroups() throws {
        let json = #"{"id":"7F1C2E7A-1111-4C2B-9E55-0D0E9A9B1C01","text":"Old.","sourceIDs":[],"isPinned":true,"isUserEdited":false}"#
        let item = try JSONDecoder().decode(SourcedText.self, from: Data(json.utf8))
        #expect(item.group == 0 && item.label == nil && item.isPinned)
    }
}

@Suite("Conversation kind")
struct ConversationKindTests {
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/New_York")!; return c }
    // Tuesday, Dec 1 2026, 11:00 AM New York
    var tuesday11: Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 11))! }

    @Test func calendarEventMeansMeeting() {
        let start = tuesday11
        let event = CalendarMatch(title: "Q1 budget", start: start, end: start + 1800)
        let result = ConversationKindDetector.detect(start: start + 120, end: start + 1500, speakerCount: 2,
                                                     transcript: "hi", placeName: nil, event: event, calendar: cal)
        #expect(result == .init(kind: .meeting, reason: "from your calendar"))
    }

    @Test func eventThatDoesNotOverlapIsIgnored() {
        let event = CalendarMatch(title: "Later", start: tuesday11 + 7200, end: tuesday11 + 9000)
        let result = ConversationKindDetector.detect(start: tuesday11, end: tuesday11 + 600, speakerCount: 2,
                                                     transcript: "how was the trip", placeName: nil, event: event, calendar: cal)
        #expect(result.kind == .everyday)
    }

    @Test func meetingSignalsWithoutCalendar() {
        let transcript = "Let's get started. First on the agenda is the roadmap. Action items and next steps at the end."
        let result = ConversationKindDetector.detect(start: tuesday11, end: tuesday11 + 29 * 60, speakerCount: 3,
                                                     transcript: transcript, placeName: "Work", event: nil, calendar: cal)
        #expect(result.kind == .meeting)
    }

    @Test func casualChatIsEveryday() {
        let saturday = cal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 16))!
        let result = ConversationKindDetector.detect(start: saturday, end: saturday + 18 * 60, speakerCount: 2,
                                                     transcript: "Ellie starts at Lincoln High. Try the tacos on 5th.",
                                                     placeName: "Blue Bottle", event: nil, calendar: cal)
        #expect(result.kind == .everyday)
    }

    @Test func notesDecodeWithoutSections() throws {
        let item = SourcedText(text: "Decided.", section: .decision, category: .other)
        let data = try JSONEncoder().encode(item)
        #expect(try JSONDecoder().decode(SourcedText.self, from: data).section == .decision)
        #expect(NoteCategory(loose: "Recommendations") == .recommendation)
        #expect(NoteCategory(loose: "thing") == .other)
    }
}

@Suite("Summary cleanup")
struct SummaryCleanupTests {
    @Test func findsInlineLists() {
        let list = SummaryCleanup.inlineList(in: "You agreed to get strawberries, blueberries, bananas, tomatoes, blueberry muffins, oranges, lime, apples, Coke, Gatorade, Muffins.")
        #expect(list?.lead == "You agreed to get")
        #expect(list?.items.first == "Strawberries")
        #expect(list?.items.count == 11)
        #expect(list?.items.contains("Blueberry muffins") == true)
        let oxford = SummaryCleanup.inlineList(in: "Maya needs eggs, milk, and bread.")
        #expect(oxford == .init(lead: "Maya needs", items: ["Eggs", "Milk", "Bread"]))
        #expect(SummaryCleanup.inlineList(in: "Maya and Daniel reviewed the budget, and agreed to wait.") == nil)
        #expect(SummaryCleanup.inlineList(in: "Apples, pears, plums.") == nil)          // no lead
    }

    @Test func expandsListsIntoLabeledBullets() {
        let items = [
            SourcedText(text: "You head out at 9 AM.", group: 0),
            SourcedText(text: "You agreed to get eggs, milk and bread.", group: 0),
            SourcedText(text: "Maya is coming over.", group: 1),
        ]
        let expanded = SummaryCleanup.expandLists(items)
        let blocks = SummaryLayout.blocks(expanded)
        #expect(blocks.count == 3)
        #expect(blocks[1].isList && blocks[1].label == "You agreed to get")
        #expect(blocks[1].items.map(\.text) == ["Eggs", "Milk", "Bread"])
        #expect(blocks[2].items.map(\.text) == ["Maya is coming over."])
    }

    @Test func leavesLabeledAndPinnedAlone() {
        let labeled = SourcedText(text: "Go to Acme, the bank and the gym.", group: 0, label: "Plan")
        let pinned = SourcedText(text: "Get eggs, milk and bread.", isPinned: true, group: 1)
        #expect(SummaryCleanup.expandLists([labeled, pinned]).map(\.text) == [labeled.text, pinned.text])
    }

    @Test func dropsNotesThatRepeatTheSummary() {
        let summary = [SourcedText(text: "You agreed to go to Acme grocery store."), SourcedText(text: "Strawberries")]
        let notes = [SourcedText(text: "Acme grocery store"), SourcedText(text: "Strawberries, blueberries"),
                     SourcedText(text: "Ellie starts at Lincoln High.")]
        #expect(SummaryCleanup.removeRepeats(notes, of: summary).map(\.text) == ["Strawberries, blueberries", "Ellie starts at Lincoln High."])
    }

    @Test func ownerNameBecomesYou() {
        #expect(OwnerVoice.rewrite("Check if Harvey needs to go to the store", ownerName: "Harvey")
                == "Check if you need to go to the store")
        #expect(OwnerVoice.rewrite("Harvey's list is long.", ownerName: "Harvey") == "Your list is long.")
        #expect(OwnerVoice.rewrite("Harveyson called.", ownerName: "Harvey") == "Harveyson called.")
    }
}

@Suite("Stale to-dos after transcript edits")
struct StaleTaskTests {
    @Test func modelDueDateDoesNotKeepAStaleTodo() {
        let stale = TaskItem(task: "Find a good diet for a sandwich iron", owner: "Me",
                             dueDate: Date(timeIntervalSince1970: 1_000), tags: [.work])
        let fresh = [TaskItem(task: "Get a good list for shopping", owner: "Me")]
        let merged = SummaryMerge.mergeTasks(existing: [stale], fresh: fresh)
        #expect(merged.map(\.task) == ["Get a good list for shopping"])
    }

    @Test func staleSyncedTodoBecomesATombstone() {
        var synced = TaskItem(task: "Old task", owner: "Me")
        synced.reminderID = "r1"
        let merged = SummaryMerge.mergeTasks(existing: [synced], fresh: [])
        #expect(merged.count == 1 && merged[0].isDeleted)   // sync removes the reminder
    }

    @Test func userTouchedTodoStays() {
        var mine = TaskItem(task: "Old task", owner: "Me")
        mine.isUserEdited = true
        #expect(SummaryMerge.mergeTasks(existing: [mine], fresh: []).map(\.task) == ["Old task"])
    }
}

@Suite("To-do tags")
struct TaskTagRulesTests {
    @Test func workOnlyInWorkContext() {
        #expect(TaskTagRules.adjust([.work], kind: .everyday, isWorkContext: false) == [.personal])
        #expect(TaskTagRules.adjust([.work], kind: .everyday, isWorkContext: true) == [.work])
        #expect(TaskTagRules.adjust([.work], kind: .meeting, isWorkContext: false) == [.work])
        #expect(TaskTagRules.adjust([.errand], kind: .everyday, isWorkContext: false) == [.errand])
        #expect(TaskTagRules.adjust([], kind: .meeting, isWorkContext: false) == [.work])
        #expect(TaskTagRules.isWorkContext(placeName: "Work", hasCalendarEvent: false))
        #expect(!TaskTagRules.isWorkContext(placeName: "Home", hasCalendarEvent: false))
    }
}

@Suite("People and owners")
struct PeopleTests {
    @Test func normalizesRawOwnerLabels() {
        #expect(TaskOwner.normalize("You") == "Me")
        #expect(TaskOwner.normalize(" me ") == "Me")
        #expect(TaskOwner.normalize("Harvey", ownerName: "harvey") == "Me")
        #expect(TaskOwner.normalize("Speaker") == "Unassigned")
        #expect(TaskOwner.normalize("Speaker 2") == "Unassigned")
        #expect(TaskOwner.normalize("Unknown") == "Unassigned")
        #expect(TaskOwner.normalize("") == "Unassigned")
        #expect(TaskOwner.normalize("Lana") == "Lana")
        #expect(TaskOwner.normalize("Speakerman Jones") == "Speakerman Jones")
    }

    @Test func ownerChoicesHideRawLabels() {
        var book = PeopleBook()
        book.upsert(Person(name: "Lana", relationship: .spouse, label: "Wife"))
        let choices = book.ownerChoices(namedSpeakers: ["Maya", "lana", "Me"],
                                        taskOwners: ["You", "Unknown", "Speaker", "Speaker 3", "Daniel", "Maya?"])
        #expect(choices == ["Daniel", "Lana", "Maya"])
        #expect(book.label(for: "lana") == "Lana · Wife")
        #expect(book.label(for: "Speaker 2") == "Unassigned")
        #expect(book.label(for: "Maya") == "Maya")
    }

    @Test func upsertMatchesByNameAndRejectsMe() {
        var book = PeopleBook()
        let first = book.upsert(Person(name: " Maya ", relationship: .friend))
        book.upsert(Person(name: "maya", relationship: .coworker))
        #expect(book.people.count == 1)
        #expect(book.people.first?.id == first?.id)
        #expect(book.isCoworker("Maya"))
        #expect(book.upsert(Person(name: "Me")) == nil)
        #expect(book.upsert(Person(name: "Unknown")) == nil)
        #expect(book.people.count == 1)
    }

    @Test func relationshipTitles() {
        #expect(Person(name: "Lana", relationship: .spouse).displayName == "Lana · Spouse")
        #expect(Person(name: "Lana", relationship: .spouse, label: "Wife").displayName == "Lana · Wife")
        #expect(Person(name: "Sam").displayName == "Sam")
    }

    @Test func decodesOlderPeopleData() throws {
        let json = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Lana"}"#
        let person = try JSONDecoder().decode(Person.self, from: Data(json.utf8))
        #expect(person.relationship == .other)
        #expect(!person.wantsVoice)
    }
}

@Suite("Transcript paragraphs")
struct TranscriptParagraphTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func seg(_ speaker: String?, _ start: TimeInterval, _ length: TimeInterval = 2) -> TranscriptParagraphs.Segment {
        .init(id: UUID(), speakerKey: speaker, startedAt: t0.addingTimeInterval(start), endedAt: t0.addingTimeInterval(start + length))
    }

    @Test func joinsSameSpeakerTurns() {
        // The "3 bags" exchange: 7 segments, 4 turns.
        let segments = [seg("1", 0), seg("2", 3, 1), seg("2", 4), seg("1", 6, 4), seg("1", 11), seg("2", 20), seg("2", 28)]
        let paragraphs = TranscriptParagraphs.group(segments)
        #expect(paragraphs.map(\.segmentIDs.count) == [1, 2, 2, 2])
        #expect(paragraphs.map(\.speakerKey) == ["1", "2", "1", "2"])
        #expect(paragraphs[1].startedAt == t0.addingTimeInterval(3))
        #expect(paragraphs[1].id == segments[1].id)
    }

    @Test func breaksOnLongPauseSpanAndGaps() {
        let pause = [seg("1", 0), seg("1", 20)]
        #expect(TranscriptParagraphs.group(pause).count == 2)
        let long = (0..<8).map { seg("1", Double($0) * 10, 9) }        // 80 s monologue
        #expect(TranscriptParagraphs.group(long).map(\.segmentIDs.count) == [6, 2])
        let gap = [seg("1", 0), seg("1", 3)]
        #expect(TranscriptParagraphs.group(gap, breakBefore: [gap[1].id]).count == 2)
        #expect(TranscriptParagraphs.group([]).isEmpty)
    }

    @Test func findsParagraphForASegment() {
        let segments = [seg("1", 0), seg("1", 2), seg("2", 5)]
        let paragraphs = TranscriptParagraphs.group(segments)
        #expect(TranscriptParagraphs.paragraphID(containing: segments[1].id, in: paragraphs) == segments[0].id)
        #expect(TranscriptParagraphs.paragraphID(containing: UUID(), in: paragraphs) == nil)
    }
}

@Suite("To-do quality")
struct TaskQualityTests {
    @Test func flagsVagueIdeas() {
        #expect(TaskQuality.isVague("try out new tech and new devices via this channel"))
        #expect(TaskQuality.isVague("Maybe repaint the fence"))
        #expect(TaskQuality.isVague("Think about a new car someday"))
        #expect(!TaskQuality.isVague("Head to Acme grocery store to get fruits"))
        #expect(!TaskQuality.isVague("Send Maya the Q1 budget by Friday"))
        #expect(!TaskQuality.isVague("Pick up the kids at 3"))
    }

    @Test func reviewListHasUnownedAndVague() {
        let now = Date()
        func entry(_ task: String, _ owner: String) -> TaskEntry {
            TaskEntry(item: TaskItem(task: task, owner: owner), conversationID: UUID(), conversationTitle: "c", conversationDate: now)
        }
        let entries = [entry("Buy milk", "Me"), entry("Maybe learn piano", "Me"), entry("Call the plumber", "Speaker 2")]
        #expect(TaskBoard.needingReview(entries).map(\.item.task) == ["Maybe learn piano", "Call the plumber"])
    }

    @Test func remembersNotATodo() {
        var dismissed = DismissedTasks()
        dismissed.add("Set up OpenMic to identify speaking turns")
        #expect(dismissed.matches("set up openmic to identify the speaking turns"))
        #expect(!dismissed.matches("Set up the printer"))
        #expect(!dismissed.matches("Buy milk"))
        dismissed.remove("set up openmic to identify speaking turns")
        #expect(dismissed.texts.isEmpty)
    }

    @Test func keepsTheNewestAndIgnoresEmpty() {
        var dismissed = DismissedTasks()
        dismissed.add("  ")
        dismissed.add("the a to")
        #expect(dismissed.texts.isEmpty)
        for index in 0..<(DismissedTasks.limit + 5) { dismissed.add("item number \(index)") }
        #expect(dismissed.texts.count == DismissedTasks.limit)
        #expect(dismissed.texts.last == "item number \(DismissedTasks.limit + 4)")
    }
}

@Suite("Processing queue")
struct ProcessingQueueTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func oldestFirstWithNowNextWaiting() {
        let today = UUID(), yesterday = UUID(), yesterdayLater = UUID(), todayLater = UUID()
        var queue = ProcessingQueue(items: [
            .init(id: today, startedAt: t0.addingTimeInterval(86_400)),
            .init(id: yesterday, startedAt: t0),
            .init(id: todayLater, startedAt: t0.addingTimeInterval(90_000)),
            .init(id: yesterdayLater, startedAt: t0.addingTimeInterval(3_600)),
        ])
        #expect(queue.order == [yesterday, yesterdayLater, today, todayLater])
        queue.start(yesterday)
        queue.finish(yesterday)
        queue.start(yesterdayLater)
        #expect(queue.title == "Processing 2 of 4")
        #expect(queue.badge(for: yesterdayLater) == .now(.transcribing))
        #expect(queue.badge(for: today) == .next)
        #expect(queue.badge(for: todayLater) == .waiting(4))
        #expect(queue.badge(for: todayLater)?.title == "Waiting · 4th")
        #expect(queue.badge(for: yesterday) == nil)
        queue.setStage(.summarizing)
        #expect(queue.badge(for: yesterdayLater) == .now(.summarizing))
        #expect(queue.fraction == 0.25)
    }

    @Test func appendsNewArrivals() {
        let a = UUID(), b = UUID()
        var queue = ProcessingQueue(items: [.init(id: a, startedAt: t0)])
        queue.append([.init(id: a, startedAt: t0), .init(id: b, startedAt: t0.addingTimeInterval(10))])
        #expect(queue.order == [a, b])
        #expect(ProcessingQueue().isEmpty)
    }

    @Test func ordinals() {
        #expect(["1st", "2nd", "3rd", "4th", "11th", "12th", "13th", "21st", "22nd"]
            == [1, 2, 3, 4, 11, 12, 13, 21, 22].map(ProcessingQueue.ordinal))
    }
}

@Suite("Meeting minutes email")
struct MinutesEmailTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }
    let start = Date(timeIntervalSince1970: 1_796_000_000)

    var doc: MinutesDocument {
        MinutesDocument(title: "Q1 budget review", start: start, end: start.addingTimeInterval(1_800), place: "Office",
                        attendees: ["Maya", "Daniel"], purpose: "Agree the Q1 budget.",
                        discussion: ["You'll own the vendor list.", "Maya shared <draft> numbers."],
                        decisions: ["Freeze hiring until March."],
                        actionItems: [.init(owner: "Me", task: "Send your revised deck"), .init(owner: "Maya", task: "Book the room"),
                                      .init(owner: "Speaker 2", task: "Check the invoice")],
                        openQuestions: ["Who signs off?"], nextMeeting: "Thursday 10 AM", transcript: ["Maya: Hi"])
    }

    @Test func standardOrderAndOwnerName() {
        let options = MinutesOptions(ownerName: "Harvey")
        let titles = MinutesEmail.sections(doc, options: options, calendar: calendar).map(\.title)
        #expect(titles == ["Q1 budget review", "Purpose", "Discussion", "Decisions", "Action items", "Open questions", "Next meeting"])
        let text = MinutesEmail.plainText(doc, options: options, calendar: calendar)
        #expect(text.contains("• Harvey will own the vendor list."))
        #expect(text.contains("• Harvey: Send Harvey's revised deck"))
        #expect(text.contains("• Unassigned: Check the invoice"))
        #expect(text.contains("Attendees: Maya, Daniel"))
        #expect(!text.contains("Transcript"))
    }

    @Test func includeOptions() {
        let options = MinutesOptions(includeActionsAndDecisions: false, includeDiscussion: false, useOwnerName: false,
                                     ownerName: "Harvey", includeTranscript: true)
        let text = MinutesEmail.plainText(doc, options: options, calendar: calendar)
        #expect(!text.contains("Discussion") && !text.contains("Decisions") && !text.contains("Action items"))
        #expect(text.contains("Transcript\nMaya: Hi"))
        let you = MinutesEmail.plainText(doc, options: MinutesOptions(useOwnerName: false), calendar: calendar)
        #expect(you.contains("You: Send your revised deck"))
    }

    @Test func htmlIsEscaped() {
        let html = MinutesEmail.html(doc, options: MinutesOptions(), calendar: calendar)
        #expect(html.contains("&lt;draft&gt;"))
        #expect(html.contains("<h3>Decisions</h3><ul><li>Freeze hiring until March.</li></ul>"))
        #expect(MinutesEmail.subject(doc, calendar: calendar).hasPrefix("Minutes: Q1 budget review · "))
    }

    @Test func replacesYouCarefully() {
        #expect(MinutesEmail.replaceYou(in: "You're presenting; thank you, it's yours.", with: "Harvey")
            == "Harvey is presenting; thank Harvey, it's Harvey's.")
        #expect(MinutesEmail.replaceYou(in: "Youth soccer at noon", with: "Harvey") == "Youth soccer at noon")
    }

    @Test func promptRules() {
        #expect(MinutesEmail.shouldPrompt(mode: .ask, isMeeting: true, hasCalendarEvent: true, onlyCalendarMeetings: true, alreadyPrompted: false))
        #expect(!MinutesEmail.shouldPrompt(mode: .ask, isMeeting: true, hasCalendarEvent: false, onlyCalendarMeetings: true, alreadyPrompted: false))
        #expect(MinutesEmail.shouldPrompt(mode: .ask, isMeeting: true, hasCalendarEvent: false, onlyCalendarMeetings: false, alreadyPrompted: false))
        #expect(!MinutesEmail.shouldPrompt(mode: .never, isMeeting: true, hasCalendarEvent: true, onlyCalendarMeetings: false, alreadyPrompted: false))
        #expect(!MinutesEmail.shouldPrompt(mode: .ask, isMeeting: false, hasCalendarEvent: true, onlyCalendarMeetings: false, alreadyPrompted: false))
        #expect(!MinutesEmail.shouldPrompt(mode: .ask, isMeeting: true, hasCalendarEvent: true, onlyCalendarMeetings: false, alreadyPrompted: true))
    }

    @Test func voiceConsentLivesOnThePersonProfile() throws {
        var book = PeopleBook()
        book.upsert(Person(name: "Lana", relationship: .spouse, label: "Wife"))
        let first = Date(timeIntervalSince1970: 1_000)
        let recorded = book.recordVoiceConsent(name: "lana", at: first)
        let lana = try #require(recorded)
        #expect(lana.relationshipTitle == "Wife")                                 // same profile, not a new person
        book.recordVoiceConsent(name: "Lana", at: Date(timeIntervalSince1970: 2_000))
        #expect(book.person(named: "Lana")?.voiceConsentAt == first)              // asked once: first date kept
        book.recordVoiceConsent(name: "Ann Monks", at: first)
        #expect(book.consented.map(\.name).sorted() == ["Ann Monks", "Lana"])
        book.clearVoiceConsent(lana.id)
        #expect(book.person(named: "Lana")?.voiceConsentAt == nil)
        // Profiles saved before consent existed still load.
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Peter","wantsVoice":false}"#
        let peter = try JSONDecoder().decode(Person.self, from: Data(old.utf8))
        #expect(peter.voiceConsentAt == nil)
    }
}
