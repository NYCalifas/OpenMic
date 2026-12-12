import Testing
@testable import OpenMicCore

@Suite("Meeting title prefix")
struct MeetingTitleTests {
    @Test func addsPrefixToMeetings() {
        #expect(MeetingTitle.titled("Launch planning", isSureMeeting: true) == "Meeting: Launch planning")
    }

    @Test func neverDoubles() {
        #expect(MeetingTitle.titled("Meeting: Launch planning", isSureMeeting: true) == "Meeting: Launch planning")
        #expect(MeetingTitle.titled("meeting - Launch planning", isSureMeeting: true) == "Meeting: Launch planning")
        #expect(MeetingTitle.titled("Meeting: Meeting: Budget", isSureMeeting: true) == "Meeting: Budget")
    }

    @Test func removesPrefixFromEveryday() {
        #expect(MeetingTitle.titled("Meeting: Dinner with Lana", isSureMeeting: false) == "Dinner with Lana")
        #expect(MeetingTitle.titled("Dinner with Lana", isSureMeeting: false) == "Dinner with Lana")
    }

    @Test func keepsTitlesThatOnlyStartWithTheWord() {
        #expect(MeetingTitle.bare("Meeting notes review") == "Meeting notes review")
        #expect(MeetingTitle.titled("Meetings this week", isSureMeeting: true) == "Meeting: Meetings this week")
    }

    @Test func emptyTitleStaysEmpty() {
        #expect(MeetingTitle.titled("", isSureMeeting: true).isEmpty)
        #expect(MeetingTitle.titled("Meeting:", isSureMeeting: true).isEmpty)
    }

    @Test func detectsPrefix() {
        #expect(MeetingTitle.hasPrefix("Meeting: 1:1 with Alex"))
        #expect(!MeetingTitle.hasPrefix("1:1 with Alex"))
    }

    @Test func onlySureMeetingsGetThePrefix() {
        func sure(_ kind: ConversationKind?, calendar: Bool = false, user: Bool = false, _ found: MeetingConfidence? = nil) -> Bool {
            MeetingTitle.isSureMeeting(kind: kind, hasCalendarEvent: calendar, userSet: user, detected: found)
        }
        #expect(sure(.meeting, calendar: true))
        #expect(sure(.meeting, .high))
        #expect(sure(.meeting, user: true))
        #expect(!sure(.meeting, .low))            // "probably a meeting": not until you split or mark it
        #expect(!sure(.meeting))                  // length/speaker guess only
        #expect(!sure(.everyday, calendar: true, .high))
    }
}
