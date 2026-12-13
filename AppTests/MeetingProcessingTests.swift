import Foundation
import OpenMicCore
import SwiftData
import Testing
@testable import OpenMic

@MainActor
@Suite("Unscheduled meetings")
struct MeetingProcessingTests {
    let container = Persistence.inMemory()
    let summarizer = FakeSummarizer()
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func makeProcessor(settings: SettingsStore = isolatedSettings()) -> ConversationProcessor {
        ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: FakeTranscriber(), diarizer: FakeDiarizer(), embedder: FakeEmbedder(), summarizer: summarizer,
            audioStore: FakeAudioStore(), location: nil, conditions: FakeConditions(), background: FakeBackground(),
            settings: settings, reminders: nil, now: { self.t0.addingTimeInterval(86_400) }))
    }

    /// A summarized conversation: chat, a 25-minute meeting with clear start and end, then chat.
    func insertDayWithMeeting() -> Conversation {
        let conversation = Conversation(startedAt: t0)
        container.mainContext.insert(conversation)
        var lines: [(TimeInterval, String, String)] = [
            (0, "1", "Did you see the game last night, it was a wild one"), (20, "2", "Yeah it was great, what a finish"),
            (300, "1", "Hi everyone, can everyone hear me?"), (312, "2", "Yes"), (320, "3", "Loud and clear"),
            (330, "1", "Okay, let's get started"),
        ]
        var t: TimeInterval = 345, i = 0
        while t < 1800 {
            lines.append((t, ["1", "2", "3"][i % 3], "We should look at the numbers for the launch plan item \(i)"))
            t += 15; i += 1
        }
        lines += [(1810, "1", "Let's wrap up here. Thanks, everyone"), (1820, "2", "I'll send out the notes"),
                  (1900, "1", "Want to grab lunch at the usual place today"), (1910, "2", "Sure, let's go in ten minutes")]
        for (offset, speaker, text) in lines {
            let segment = TranscriptSegment(startedAt: t0.addingTimeInterval(offset), endedAt: t0.addingTimeInterval(offset + 8),
                                            text: text, speakerKey: speaker)
            conversation.segments.append(segment)
        }
        conversation.endedAt = t0.addingTimeInterval(1918)
        conversation.status = .summarized
        return conversation
    }

    func conversations() throws -> [Conversation] {
        try container.mainContext.fetch(FetchDescriptor<Conversation>(sortBy: [SortDescriptor(\.startedAt)]))
    }

    @Test func backfillSplitsOutAClearMeeting() async throws {
        _ = insertDayWithMeeting()
        let processor = makeProcessor()
        #expect(processor.meetingBackfillCount() == 1)
        await processor.findMeetingsInOlderConversations { _, _ in }
        let all = try conversations()
        #expect(all.count == 3)
        #expect(all.map(\.kind) == [.everyday, .meeting, .everyday])
        #expect(all[1].kindReason == "detected")
        #expect(all[1].orderedSegments.first?.text == "Hi everyone, can everyone hear me?")
        #expect(all.allSatisfy { $0.meetingCheckedAt != nil })
        #expect(processor.meetingBackfillCount() == 0)
    }

    @Test func olderConversationsAreCheckedAutomatically() async throws {
        _ = insertDayWithMeeting()
        let processor = makeProcessor()
        await processor.checkOlderMeetingsAutomatically()
        let all = try conversations()
        #expect(all.count == 3)
        #expect(all[1].kind == .meeting)
        #expect(all[1].title.hasPrefix(MeetingTitle.prefix))
        #expect(processor.meetingBackfillCount() == 0)
    }

    @Test func automaticCheckTakesAFewPerPassOnBattery() async throws {
        for day in 0..<3 {
            let conversation = Conversation(startedAt: t0.addingTimeInterval(Double(day) * 86_400))
            container.mainContext.insert(conversation)
            conversation.segments.append(TranscriptSegment(startedAt: conversation.startedAt,
                                                           endedAt: conversation.startedAt.addingTimeInterval(5),
                                                           text: "Just a quick hello", speakerKey: "1"))
            conversation.endedAt = conversation.startedAt.addingTimeInterval(5)
            conversation.status = .summarized
        }
        let empty = Conversation(startedAt: t0.addingTimeInterval(-86_400))   // transcript gone
        container.mainContext.insert(empty)
        empty.status = .summarized
        let processor = makeProcessor()
        #expect(processor.meetingBackfillCount() == 4)
        await processor.checkOlderMeetingsAutomatically(limit: 2)
        #expect(processor.meetingBackfillCount() == 2)
        await processor.checkOlderMeetingsAutomatically(limit: 2)
        #expect(processor.meetingBackfillCount() == 0)
    }

    @Test func automaticCheckWaitsWhenMeetingsAreOff() async throws {
        let settings = isolatedSettings()
        var meetings = MeetingSettings()
        meetings.findMeetings = false
        settings.meetings = meetings
        _ = insertDayWithMeeting()
        let processor = makeProcessor(settings: settings)
        await processor.checkOlderMeetingsAutomatically()
        #expect(try conversations().count == 1)
        #expect(processor.meetingBackfillCount() == 1)
    }

    @Test func turnedOffLeavesConversationsAlone() async throws {
        let settings = isolatedSettings()
        var meetings = MeetingSettings()
        meetings.findMeetings = false
        settings.meetings = meetings
        _ = insertDayWithMeeting()
        await makeProcessor(settings: settings).findMeetingsInOlderConversations { _, _ in }
        #expect(try conversations().count == 1)
    }

    @Test func noSplitKeepsOneConversationMarkedAsMeeting() async throws {
        let settings = isolatedSettings()
        var meetings = MeetingSettings()
        meetings.splitBeforeAfter = false
        settings.meetings = meetings
        let conversation = insertDayWithMeeting()
        await makeProcessor(settings: settings).findMeetingsInOlderConversations { _, _ in }
        #expect(try conversations().count == 1)
        #expect(conversation.meetingSpans.count == 1)
        #expect(conversation.kind == .meeting)               // the meeting is ~80% of it
    }

    @Test func splitOutBandMakesItsOwnConversation() async throws {
        let conversation = insertDayWithMeeting()
        let processor = makeProcessor()
        var settings = MeetingSettings()
        settings.splitBeforeAfter = false
        let lines = conversation.orderedSegments.map {
            MeetingLine(start: $0.startedAt, end: $0.endedAt, speaker: $0.speakerKey, text: $0.text)
        }
        let span = try #require(MeetingBoundaryDetector.detect(lines, settings: settings).first)
        conversation.meetingSpans = [span]
        await processor.splitOutMeeting(span, from: conversation)
        let all = try conversations()
        #expect(all.count == 3)
        #expect(all[1].kind == .meeting && all[1].kindIsUserSet)
    }

    @Test func unsureToDosWaitForReview() async throws {
        summarizer.digest.actionItems = [DigestTask(owner: "Me", task: "Check the numbers", lines: [1])]
        let conversation = insertDayWithMeeting()
        await makeProcessor().resummarize(conversation)
        #expect(conversation.taskItems.first?.needsReview == true)     // "the game last night" isn't a commitment
        summarizer.digest.actionItems = [DigestTask(owner: "Me", task: "Start the review", lines: [6])]
        let other = insertDayWithMeeting()
        await makeProcessor().resummarize(other)
        #expect(other.taskItems.first?.needsReview == false)
    }

    @Test func meetingTitlesStartWithMeeting() async throws {
        let processor = makeProcessor()
        _ = insertDayWithMeeting()
        await processor.findMeetingsInOlderConversations { _, _ in }
        let all = try conversations()
        #expect(all[1].title == "Meeting: Launch sync")
        #expect(all[0].title == "Launch sync")
        await processor.dismissMeetings(in: all[1])             // Not a meeting → prefix goes away
        #expect(all[1].title == "Launch sync")
    }
}
