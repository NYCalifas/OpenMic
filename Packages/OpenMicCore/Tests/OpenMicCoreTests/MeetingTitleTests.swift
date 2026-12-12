import Testing
@testable import OpenMicCore

@Suite("Meeting title prefix")
struct MeetingTitleTests {
    @Test func addsPrefixToMeetings() {
        #expect(MeetingTitle.titled("Launch planning", kind: .meeting) == "Meeting: Launch planning")
    }

    @Test func neverDoubles() {
        #expect(MeetingTitle.titled("Meeting: Launch planning", kind: .meeting) == "Meeting: Launch planning")
        #expect(MeetingTitle.titled("meeting - Launch planning", kind: .meeting) == "Meeting: Launch planning")
        #expect(MeetingTitle.titled("Meeting: Meeting: Budget", kind: .meeting) == "Meeting: Budget")
    }

    @Test func removesPrefixFromEveryday() {
        #expect(MeetingTitle.titled("Meeting: Dinner with Lana", kind: .everyday) == "Dinner with Lana")
        #expect(MeetingTitle.titled("Dinner with Lana", kind: nil) == "Dinner with Lana")
    }

    @Test func keepsTitlesThatOnlyStartWithTheWord() {
        #expect(MeetingTitle.bare("Meeting notes review") == "Meeting notes review")
        #expect(MeetingTitle.titled("Meetings this week", kind: .meeting) == "Meeting: Meetings this week")
    }

    @Test func emptyTitleStaysEmpty() {
        #expect(MeetingTitle.titled("", kind: .meeting).isEmpty)
        #expect(MeetingTitle.titled("Meeting:", kind: .meeting).isEmpty)
    }

    @Test func detectsPrefix() {
        #expect(MeetingTitle.hasPrefix("Meeting: 1:1 with Alex"))
        #expect(!MeetingTitle.hasPrefix("1:1 with Alex"))
    }
}
