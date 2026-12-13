import Foundation
import Testing
@testable import OpenMicCore

@Suite("Ask understanding")
struct AskUnderstandingTests {
    var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()
    /// Saturday, Dec 5 2026, 15:00 UTC
    var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 15))! }
    func day(_ month: Int, _ day: Int, year: Int = 2026) -> Date { calendar.date(from: DateComponents(year: year, month: month, day: day))! }

    @Test func lastWeekdayAndAgo() throws {
        let tuesday = try #require(DateHint.match(in: "What did Maya say last Tuesday?", calendar: calendar, now: now))
        #expect(tuesday.range.lowerBound == day(12, 1))
        #expect(tuesday.label == "Tuesday")
        let ago = try #require(DateHint.match(in: "what happened 3 days ago", calendar: calendar, now: now))
        #expect(ago.range.lowerBound == day(12, 2))
        let words = try #require(DateHint.match(in: "a couple weeks ago", calendar: calendar, now: now))
        #expect(words.label == "2 weeks ago")
    }

    @Test func monthsAndPastSpans() throws {
        let march = try #require(DateHint.match(in: "What did we decide in March?", calendar: calendar, now: now))
        #expect(march.range.lowerBound == day(3, 1))
        let lastMonth = try #require(DateHint.match(in: "budget talks last month", calendar: calendar, now: now))
        #expect(lastMonth.range.lowerBound == day(11, 1))
        let past = try #require(DateHint.match(in: "anything in the past 10 days", calendar: calendar, now: now))
        #expect(past.range.lowerBound == day(11, 25))
        #expect(past.range.contains(now))
        #expect(DateHint.match(in: "Who may help?", calendar: calendar, now: now) == nil)   // "may" isn't May
    }

    @Test func personHint() {
        let names: Set<String> = ["Maya", "Daniel Ortiz", "Me", "Speaker 2"]
        #expect(PersonHint.match(in: "What did Maya say about the launch?", names: names) == "Maya")
        #expect(PersonHint.match(in: "Daniel's deadline?", names: names) == "Daniel Ortiz")
        #expect(PersonHint.match(in: "what did I say", names: names) == nil)
    }

    @Test func followUps() {
        #expect(FollowUp.isFollowUp("What about Daniel?"))
        #expect(FollowUp.isFollowUp("When was that?"))
        #expect(!FollowUp.isFollowUp("What book did Maya recommend at the café on Tuesday morning?"))
        #expect(FollowUp.retrievalQuery("what about Daniel?", previous: "Who owns the budget?") == "Who owns the budget? what about Daniel?")
        #expect(FollowUp.retrievalQuery("Where is the dentist?", previous: "x") == "Where is the dentist?")
        // Short questions with no subject of their own continue the last topic.
        #expect(FollowUp.isFollowUp("What day?"))
        #expect(FollowUp.isFollowUp("Where?"))
        #expect(FollowUp.isFollowUp("How long?"))
        #expect(FollowUp.isFollowUp("What time exactly?"))
        #expect(!FollowUp.isFollowUp("What did I do today?"))
        #expect(!FollowUp.isFollowUp(""))
        #expect(FollowUp.retrievalQuery("What day?", previous: "Who set up the next meeting?") == "Who set up the next meeting? What day?")
    }

    @Test func followUpTopicLabel() {
        #expect(FollowUp.topic(of: "Who set up the next meeting?") == "next meeting")
        #expect(FollowUp.topic(of: "What did Maya say about the budget?") == "Maya budget")
        #expect(FollowUp.topic(of: "Budget review?") == "budget review")
        #expect(FollowUp.topic(of: "What did he say?") == "What did he say")
    }

    @Test func followUpHistoryFitsTheBudget() {
        let long = String(repeating: "a", count: 1_000)
        let turns = (1...5).map { (question: "Q\($0)", answer: long) }
        let kept = FollowUp.trimmedHistory(turns)
        #expect(kept.count == 3)
        #expect(kept.map(\.question) == ["Q3", "Q4", "Q5"])
        #expect(kept.allSatisfy { $0.answer.count == 401 })
        #expect(FollowUp.trimmedHistory(turns, characters: 500).map(\.question) == ["Q5"])
        #expect(AskFollowUpMode.allCases.map(\.title) == ["Smart", "Smart, show topic", "Off"])
        #expect(!AskFollowUpMode.off.usesHistory && AskFollowUpMode.showTopic.showsTopic)
    }

    @Test func quantizationKeepsRanking() {
        let a = VectorMath.normalized([1, 2, 3])!, b = VectorMath.normalized([1, 2, 2.9])!, c = VectorMath.normalized([-3, 1, 0])!
        let qa = VectorMath.dequantize(VectorMath.quantize(a))
        #expect(VectorMath.dot(qa, b) > VectorMath.dot(qa, c))
        #expect(abs(VectorMath.dot(qa, a) - 1) < 0.02)
    }

    @Test func factLookups() {
        let facts = [
            ConversationFact(title: "Coffee with Maya", start: day(12, 5), duration: 600, place: "Café", people: ["Maya"],
                             todos: [.init(task: "Send deck", owner: "Me", isDone: false)]),
            ConversationFact(title: "Budget", start: day(12, 4), duration: 1_200, place: "Office", people: ["Daniel"],
                             todos: [.init(task: "Propose cuts", owner: "Daniel", isDone: false),
                                     .init(task: "Review contract", owner: "Me", isDone: true)]),
        ]
        #expect(RecallFacts.todos(facts, owner: "Me", status: .open, range: nil).contains("Send deck"))
        #expect(!RecallFacts.todos(facts, owner: "Me", status: .open, range: nil).contains("Review contract"))
        #expect(RecallFacts.conversations(facts, person: "Maya", place: nil, range: nil).hasPrefix("1 conversation, 10 min"))
        #expect(RecallFacts.conversations(facts, person: nil, place: nil, range: nil).hasPrefix("2 conversations, 30 min"))
        #expect(RecallFacts.people(facts, range: nil).contains("Maya: 1 conversation"))
    }
}

@Suite("Structured lookups")
struct StructuredLookupTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var facts: [ConversationFact] {
        [ConversationFact(title: "A", start: now.addingTimeInterval(-600), duration: 300, people: ["Maya"],
                          todos: [.init(task: "Send deck", owner: "Me", isDone: false)]),
         ConversationFact(title: "B", start: now.addingTimeInterval(-1_200), duration: 300, people: ["Daniel"]),
         ConversationFact(title: "C", start: now.addingTimeInterval(-5 * 86_400), duration: 300)]
    }

    @Test func countsTodaysConversations() throws {
        let answer = try #require(StructuredLookup.run(for: "How many conversations did I have today?", facts: facts, now: now))
        #expect(answer.hasPrefix("2 conversations"))
    }

    @Test func myTodos() throws {
        let answer = try #require(StructuredLookup.run(for: "What are my open to-dos?", facts: facts, now: now))
        #expect(answer.contains("Send deck"))
    }

    @Test func ordinaryQuestionsUseExcerpts() {
        #expect(StructuredLookup.run(for: "What book did Maya recommend?", facts: facts, now: now) == nil)
    }
}

@Suite("Ask suggestions")
struct AskSuggestionTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func source(_ title: String, hoursAgo: Double, place: String? = nil, people: [String] = [],
                topics: [String] = [], tasks: [TaskItem] = []) -> AskSuggestions.Source {
        .init(id: UUID(), title: title, startedAt: now.addingTimeInterval(-hoursAgo * 3_600), place: place,
              people: people, topics: topics, tasks: tasks)
    }

    @Test func buildsVariedQuestionsFromRealConversations() {
        let sources = [
            source("Q1 budget review", hoursAgo: 2, place: "Office", people: ["Maya"], topics: ["the Q1 budget"],
                   tasks: [TaskItem(task: "Send the deck", owner: "Me"), TaskItem(task: "Send pricing", owner: "Daniel")]),
            source("Coffee with Sam", hoursAgo: 26, place: "Blue Bottle Coffee", people: ["Sam"]),
        ]
        let result = AskSuggestions.make(from: sources) { _ in "Today" }
        #expect(result.count == 4)
        #expect(result.map(\.kind) == [.person, .waiting, .mine, .place])
        #expect(result[0].question == "What did Maya say about the Q1 budget?")
        #expect(result[0].context == "Q1 budget review · Today")
        #expect(result[1].question == "What did Daniel agree to do?")
        #expect(result[2].context == "1 open to-do is yours")
        #expect(result[3].question == "What did we talk about at Office?")
    }

    @Test func shuffleShowsOtherCandidates() {
        let sources = [
            source("A", hoursAgo: 1, people: ["Maya"]),
            source("B", hoursAgo: 2, people: ["Sam"]),
        ]
        let first = AskSuggestions.make(from: sources, count: 1) { _ in "" }
        let next = AskSuggestions.make(from: sources, count: 1, shuffle: 1) { _ in "" }
        #expect(first.first?.question == "What did Maya say?")
        #expect(next.first?.question == "What did Sam say?")
    }

    @Test func groupedRowsAndCards() {
        let sources = [
            source("Q1 budget review", hoursAgo: 2, place: "Office", people: ["Maya", "Daniel"], topics: ["the Q1 budget"],
                   tasks: [TaskItem(task: "Send pricing", owner: "Daniel")]),
            source("Coffee with Sam", hoursAgo: 26, place: "Blue Bottle Coffee", people: ["Sam"]),
        ]
        let groups = AskSuggestions.grouped(from: sources) { _ in "Today" }
        #expect(groups.map(\.title) == ["People", "To-dos", "Places", "Topics"])
        #expect(groups[0].suggestions.count == 3)
        #expect(AskSuggestions.grouped(from: []) { _ in "" }.first?.suggestions == AskSuggestions.generic)

        let cards = AskSuggestions.cards(from: sources) { _ in "Today" }
        #expect(cards.map(\.title) == ["Q1 budget review", "Coffee with Sam"])
        #expect(cards[0].detail == "Today · Office · Maya, Daniel")
        #expect(cards[0].questions == ["What did Maya say about the Q1 budget?", "What did Daniel agree to do?"])
        #expect(cards[1].questions == ["What did Sam say?", "What did we decide in Coffee with Sam?"])
        #expect(AskSuggestionStyle.allCases.map(\.previewImage) == ["AskStyleA", "AskStyleB", "AskStyleC"])
    }

    @Test func fallsBackToGenericWithNoData() {
        #expect(AskSuggestions.make(from: []) { _ in "" } == AskSuggestions.generic)
        let one = AskSuggestions.make(from: [source("A", hoursAgo: 1, people: ["Maya"])]) { _ in "" }
        #expect(one.count == 4)
        #expect(one.first?.question == "What did Maya say?")
    }

    @Test func skipsDoneDeletedAndUnnamed() {
        var done = TaskItem(task: "x", owner: "Me"); done.isDone = true
        let sources = [source("A", hoursAgo: 1, tasks: [done, TaskItem(task: "y", owner: "Speaker 2")])]
        #expect(AskSuggestions.make(from: sources) { _ in "" } == AskSuggestions.generic)
    }
}

/// Harvey 2026-12-08: "What were the outcomes from Juan and Peter's meeting?" searched
/// only Peter's conversations and missed the summary.
@Suite("Ask: people and outcomes")
struct AskOutcomeTests {
    @Test func everyNamedPersonIsFound() {
        let names: Set<String> = ["Juan", "Peter", "Maya", "Speaker 2", "Me"]
        #expect(PersonHint.matches(in: "What were the outcomes from Juan and Peter's meeting?", names: names) == ["Juan", "Peter"])
        #expect(PersonHint.matches(in: "Peter’s plan", names: names) == ["Peter"])
        #expect(PersonHint.matches(in: "what did I say", names: names).isEmpty)
    }

    @Test func outcomeQuestionsAreRecognized() {
        #expect(OutcomeHint.matches("What were the outcomes from Juan and Peter's meeting?"))
        #expect(OutcomeHint.matches("What did we decide about the launch?"))
        #expect(OutcomeHint.matches("Give me a recap of this morning"))
        #expect(!OutcomeHint.matches("Where is Juan located?"))
    }
}

