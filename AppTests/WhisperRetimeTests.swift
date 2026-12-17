import Foundation
import OpenMicCore
import SwiftData
import Testing
@testable import OpenMic

/// Javier 2026-12-16 chose "Re-transcribe them automatically" for Whisper conversations whose
/// line times are wrong (name hints shifted every word before the fix).
@MainActor
@Suite("Fix older Whisper line times")
struct WhisperRetimeTests {
    let container = Persistence.inMemory()
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func makeProcessor(settings: SettingsStore) -> ConversationProcessor {
        ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: FakeTranscriber(), diarizer: FakeDiarizer(), embedder: FakeEmbedder(), summarizer: FakeSummarizer(),
            audioStore: FakeAudioStore(), location: nil, conditions: FakeConditions(), background: FakeBackground(),
            settings: settings, reminders: nil, now: { self.t0.addingTimeInterval(86_400) }))
    }

    func conversation(engine: TranscriptionEngine, audio: Bool, at start: TimeInterval) -> Conversation {
        let conversation = Conversation(startedAt: t0.addingTimeInterval(start))
        container.mainContext.insert(conversation)
        conversation.segments.append(TranscriptSegment(startedAt: t0.addingTimeInterval(start),
                                                       endedAt: t0.addingTimeInterval(start + 5), text: "Hello there"))
        conversation.endedAt = t0.addingTimeInterval(start + 5)
        if audio { conversation.audioClips = [AudioClipRef(fileName: "\(start).aac", startedAt: conversation.startedAt,
                                                           endedAt: conversation.endedAt)] }
        conversation.transcriptionEngineRaw = engine.rawValue
        conversation.status = .summarized
        return conversation
    }

    @Test func whisperConversationsWithAudioAreQueuedOnce() {
        let whisper = conversation(engine: .whisper, audio: true, at: 0)
        let apple = conversation(engine: .apple, audio: true, at: 100)
        let noAudio = conversation(engine: .whisper, audio: false, at: 200)
        let settings = isolatedSettings()
        let processor = makeProcessor(settings: settings)
        processor.retimeWhisperConversationsOnce()
        #expect(whisper.retranscribeRequestedAt != nil)
        #expect(apple.retranscribeRequestedAt == nil)
        #expect(noAudio.retranscribeRequestedAt == nil)
        #expect(settings.defaults.stringArray(forKey: ConversationProcessor.whisperRetimeIDsKey) == [whisper.id.uuidString])

        whisper.retranscribeRequestedAt = nil       // the user cancelled it
        processor.retimeWhisperConversationsOnce()  // runs only once
        #expect(whisper.retranscribeRequestedAt == nil)
        #expect(settings.defaults.bool(forKey: ConversationProcessor.whisperRetimeKey))
    }

    /// Cut off while listening (iOS ended the background time), then charging again.
    private final class CutOffTranscriber: TranscriptionProviding, @unchecked Sendable {
        var started = false
        func prepare() async throws {}
        func transcribe(fileURL: URL, vocabulary: [String]) async throws -> [TranscribedLine] { [] }
        func transcribe(samples: [Float], vocabulary: [String]) async throws -> [TranscribedLine] {
            started = true
            try await Task.sleep(for: .seconds(60))
            return []
        }
    }

    @Test func oneCutOffWhileListeningStaysQueued() async throws {
        let whisper = conversation(engine: .whisper, audio: true, at: 0)
        let transcriber = CutOffTranscriber()
        let processor = ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: transcriber, diarizer: FakeDiarizer(), embedder: FakeEmbedder(), summarizer: FakeSummarizer(),
            audioStore: FakeAudioStore(), location: nil, conditions: FakeConditions(isCharging: true), background: FakeBackground(),
            settings: isolatedSettings(), reminders: nil, now: { self.t0.addingTimeInterval(86_400) }))
        processor.retimeWhisperConversationsOnce()
        let run = Task { await processor.runRetranscribeQueue() }
        while !transcriber.started { try await Task.sleep(for: .milliseconds(10)) }
        run.cancel()
        await run.value
        #expect(whisper.retranscribeRequestedAt != nil)
    }

    @Test func oneStillWaitingForItsSummaryIsQueuedOnceItHasIt() {
        let waiting = conversation(engine: .whisper, audio: true, at: 0)
        waiting.status = .transcribed
        let processor = makeProcessor(settings: isolatedSettings())
        processor.retimeWhisperConversationsOnce()
        #expect(waiting.retranscribeRequestedAt == nil)
        waiting.status = .summarized
        processor.retimeWhisperConversationsOnce()
        #expect(waiting.retranscribeRequestedAt != nil)
        waiting.retranscribeRequestedAt = nil       // the user cancelled it
        processor.retimeWhisperConversationsOnce()
        #expect(waiting.retranscribeRequestedAt == nil)
    }

    @Test func oneHalfwayThroughAnOldRetranscribeStartsOver() {
        // Its new lines were made before the fix, so finishing the summary alone isn't enough.
        let half = conversation(engine: .whisper, audio: true, at: 0)
        half.retranscribeRequestedAt = t0
        half.retranscribeFinishPending = true
        makeProcessor(settings: isolatedSettings()).retimeWhisperConversationsOnce()
        #expect(half.retranscribeRequestedAt != nil && !half.retranscribeFinishPending)
    }

    private func processor(_ background: FakeBackground, charging: Bool = false,
                           transcriber: any TranscriptionProviding = FakeTranscriber()) -> ConversationProcessor {
        ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: transcriber, diarizer: FakeDiarizer(), embedder: FakeEmbedder(), summarizer: FakeSummarizer(),
            audioStore: FakeAudioStore(), location: nil, conditions: FakeConditions(isCharging: charging), background: background,
            settings: isolatedSettings(), reminders: nil, now: { self.t0.addingTimeInterval(86_400) }))
    }

    @Test func openingTheAppOnBatteryQueuesThemAndAsksForChargerTime() {
        let whisper = conversation(engine: .whisper, audio: true, at: 0)
        let background = FakeBackground()
        processor(background).queueRetimesForCharging()
        #expect(whisper.retranscribeRequestedAt != nil)
        #expect(background.scheduled == 1)
    }

    @Test func nothingIsScheduledWithoutOlderWhisperConversations() {
        _ = conversation(engine: .apple, audio: true, at: 0)
        let background = FakeBackground()
        processor(background).queueRetimesForCharging()
        #expect(background.scheduled == 0)
    }

    @Test func aManualRetranscribeFirstMarksOldTimes() {
        let whisper = conversation(engine: .whisper, audio: true, at: 0)
        let processor = processor(FakeBackground())
        processor.requestRetranscribe(whisper)
        #expect(processor.deps.settings.defaults.stringArray(forKey: ConversationProcessor.whisperRetimeIDsKey) == [whisper.id.uuidString])
    }

    @Test func aPieceSplitOffLaterIsFixedToo() {
        let whisper = conversation(engine: .whisper, audio: true, at: 0)
        let processor = processor(FakeBackground())
        processor.retimeWhisperConversationsOnce()
        let piece = conversation(engine: .whisper, audio: true, at: 100)
        processor.shareRetime(from: whisper, to: [whisper, piece])
        processor.retimeWhisperConversationsOnce()
        #expect(piece.retranscribeRequestedAt != nil)
    }

    @Test func theBackgroundTaskWaitsForARunAlreadyGoing() async throws {
        _ = conversation(engine: .whisper, audio: true, at: 0)
        let transcriber = CutOffTranscriber(), background = FakeBackground()
        let processor = processor(background, charging: true, transcriber: transcriber)
        processor.queueRetimesForCharging()
        let run = Task { await processor.runRetranscribeQueue() }
        while !transcriber.started { try await Task.sleep(for: .milliseconds(10)) }
        var ended = false
        let task = Task { await processor.processAll(); await processor.waitForRetranscribes(); ended = true }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!ended)
        run.cancel()
        await run.value
        await task.value
        #expect(ended && background.scheduled >= 2)      // still waiting in line: asks iOS again
    }
}
