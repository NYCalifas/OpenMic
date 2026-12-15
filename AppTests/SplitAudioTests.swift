import Foundation
import OpenMicCore
import SwiftData
import Testing
@testable import OpenMic

/// A tap on a line opened the menu instead of playing because a meeting split gave a clip
/// that straddled the cut to only one side (Javier 2026-12-15).
@MainActor
@Suite("Audio across meeting splits")
struct SplitAudioTests {
    let container = Persistence.inMemory()
    let store = FakeAudioStore()
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func makeProcessor(settings: SettingsStore = isolatedSettings()) -> ConversationProcessor {
        ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: FakeTranscriber(), diarizer: FakeDiarizer(), embedder: FakeEmbedder(), summarizer: FakeSummarizer(),
            audioStore: store, location: nil, conditions: FakeConditions(), background: FakeBackground(),
            settings: settings, reminders: nil, now: { self.t0.addingTimeInterval(86_400) }))
    }

    func conversations() throws -> [Conversation] {
        try container.mainContext.fetch(FetchDescriptor<Conversation>(sortBy: [SortDescriptor(\.startedAt)]))
    }

    func clip(_ name: String, _ from: TimeInterval, _ to: TimeInterval) -> AudioClipRef {
        AudioClipRef(fileName: name, startedAt: t0.addingTimeInterval(from), endedAt: t0.addingTimeInterval(to))
    }

    func conversation(lines: [TimeInterval], clips: [AudioClipRef]) -> Conversation {
        let conversation = Conversation(startedAt: t0.addingTimeInterval(lines.first ?? 0))
        container.mainContext.insert(conversation)
        for start in lines {
            conversation.segments.append(TranscriptSegment(startedAt: t0.addingTimeInterval(start),
                                                           endedAt: t0.addingTimeInterval(start + 5), text: "Line at \(Int(start))"))
        }
        conversation.endedAt = t0.addingTimeInterval((lines.last ?? 0) + 5)
        conversation.audioClips = clips
        conversation.status = .summarized
        return conversation
    }

    /// Every line of every conversation has audio to play.
    func everyLinePlays() throws -> Bool {
        try conversations().allSatisfy { conversation in
            let clips = conversation.audioClips.map { PlaybackPlan.Clip(fileName: $0.fileName, startedAt: $0.startedAt, endedAt: $0.endedAt) }
            return conversation.segments.allSatisfy { !PlaybackPlan.pieces(from: $0.startedAt, to: $0.endedAt, clips: clips).isEmpty }
        }
    }

    @Test func splitGivesAStraddlingClipToBothSides() async throws {
        // The same day as the meeting tests, with 60 s clips that don't line up with the cuts.
        let context = container.mainContext
        let conversation = Conversation(startedAt: t0)
        context.insert(conversation)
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
            conversation.segments.append(TranscriptSegment(startedAt: t0.addingTimeInterval(offset),
                                                           endedAt: t0.addingTimeInterval(offset + 8), text: text, speakerKey: speaker))
        }
        conversation.endedAt = t0.addingTimeInterval(1918)
        conversation.status = .summarized
        // "x" holds the end of the meeting and the start of the lunch chat: its middle is in neither.
        conversation.audioClips = [clip("chat", 0, 60)] + stride(from: 300.0, to: 1800, by: 60).map { clip("c\(Int($0))", $0, $0 + 60) }
            + [clip("x", 1800, 1905), clip("end", 1905, 1920)]

        await makeProcessor().findMeetingsInOlderConversations { _, _ in }
        #expect(try conversations().count > 1)
        #expect(try everyLinePlays())
    }

    @Test func sharedClipFileIsKeptUntilTheLastConversationLetsGo() async throws {
        let shared = clip("shared", 50, 110)
        _ = conversation(lines: [0, 60], clips: [clip("a", 0, 50), shared])
        _ = conversation(lines: [90, 120], clips: [shared, clip("b", 110, 170)])
        makeProcessor().expireAudio()      // Delete audio after: Right away (default)
        #expect(store.deleted.sorted() == ["a", "b", "shared"])
        #expect(try conversations().allSatisfy { $0.audioClips.isEmpty })
    }

    @Test func olderSplitsGetTheirMissingClipOnce() throws {
        let shared = clip("shared", 50, 110)
        let first = conversation(lines: [0, 60], clips: [clip("a", 0, 50), shared])
        let second = conversation(lines: [90, 120], clips: [clip("b", 110, 170)])     // line at 90 had no audio
        let unrelated = conversation(lines: [600], clips: [clip("z", 600, 660)])
        #expect(try !everyLinePlays())
        let settings = isolatedSettings()
        makeProcessor(settings: settings).shareSplitAudioOnce()
        #expect(second.audioClips.map(\.fileName) == ["b", "shared"])
        #expect(first.audioClips.map(\.fileName) == ["a", "shared"])
        #expect(unrelated.audioClips.map(\.fileName) == ["z"])
        #expect(try everyLinePlays())
        #expect(settings.defaults.bool(forKey: ConversationProcessor.splitAudioRepairKey))
    }
}
