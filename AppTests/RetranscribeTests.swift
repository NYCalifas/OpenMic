import Foundation
import OpenMicCore
import SwiftData
import Testing
@testable import OpenMic

/// Harvey 2026-12-09: Re-transcribe old audio with a better engine (Apple or Whisper,
/// picked in Settings). Edited lines, speaker names and pins stay; Undo puts it back.
@MainActor
@Suite("Re-transcribe")
struct RetranscribeTests {
    let container = Persistence.inMemory()
    let transcriber = FakeTranscriber()
    let diarizer = FakeDiarizer()
    let store = FakeAudioStore()
    let background = FakeBackground()
    let summarizer = FakeSummarizer()
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func makeProcessor(charging: Bool = false) -> ConversationProcessor {
        ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: transcriber, diarizer: diarizer, embedder: FakeEmbedder(), summarizer: summarizer,
            audioStore: store, location: nil, conditions: FakeConditions(isCharging: charging), background: background,
            settings: isolatedSettings([SettingsKey.audioRetention: AudioRetention.week.rawValue]),
            reminders: nil, now: { self.t0.addingTimeInterval(3_600) }))
    }

    func record(_ processor: ConversationProcessor) async throws -> Conversation {
        transcriber.linesByFile["a.m4a"] = [
            TranscribedLine(start: 0, end: 4, text: "So for the survey we need the forms out by friday."),
            TranscribedLine(start: 5, end: 9, text: "ok and the numbers do we put those in")
        ]
        diarizer.turns = [SpeakerTurn(speakerKey: "1", start: 0, end: 4.5), SpeakerTurn(speakerKey: "2", start: 4.5, end: 10)]
        processor.enqueue(CapturedSegment(fileName: "a.m4a", startedAt: t0, endedAt: t0.addingTimeInterval(10)))
        processor.closeConversationIfIdle(force: true)
        await processor.processAll()
        return try #require(try container.mainContext.fetch(FetchDescriptor<Conversation>()).first)
    }

    @Test func keepsEditsAndNamesAndCanUndo() async throws {
        let processor = makeProcessor()
        let conversation = try await record(processor)
        #expect(conversation.canRetranscribe)
        #expect(conversation.transcriptionEngine == .apple)
        conversation.speakerNames["2"] = "Priya"
        let first = try #require(conversation.orderedSegments.first)
        processor.editSegment(first, text: "So for the survey we need the forms out by Friday the 12th.")
        let before = conversation.orderedSegments.map(\.text)

        transcriber.streamLines = [
            TranscribedLine(start: 0, end: 4, text: "So for the survey, we need the forms out by Friday.", engine: .whisper),
            TranscribedLine(start: 5, end: 9, text: "Okay, and the numbers: do we put those in?", engine: .whisper)
        ]
        #expect(await processor.retranscribe(conversation))

        let after = conversation.orderedSegments
        #expect(after.map(\.text) == ["So for the survey we need the forms out by Friday the 12th.",
                                      "Okay, and the numbers: do we put those in?"])
        #expect(after[0].isUserEdited)                          // the user's words win
        #expect(after[1].speakerKey == "2")                     // speakers carry over by time
        #expect(conversation.speakerName(for: "2") == "Priya")
        #expect(conversation.transcriptionEngine == .whisper)
        #expect(conversation.previousTranscript != nil)
        #expect(conversation.status == .summarized)

        await processor.undoRetranscribe(conversation)
        #expect(conversation.orderedSegments.map(\.text) == before)
        #expect(conversation.transcriptionEngine == .apple)
        #expect(conversation.previousTranscript == nil)
    }

    @Test func waitsForTheChargerOffPower() async throws {
        let processor = makeProcessor(charging: false)
        let conversation = try await record(processor)
        processor.requestRetranscribe(conversation)
        #expect(conversation.retranscribeRequestedAt != nil)
        #expect(processor.retranscribeQueueCount() == 1)
        #expect(background.scheduled > 0)
        processor.cancelRetranscribe(conversation)
        #expect(processor.retranscribeQueueCount() == 0)
    }

    @Test func runsTheQueueOnTheCharger() async throws {
        let processor = makeProcessor(charging: true)
        let conversation = try await record(processor)
        transcriber.streamLines = [
            TranscribedLine(start: 0, end: 9, text: "A clearer version of the whole conversation, heard again.", engine: .whisper)
        ]
        #expect(processor.requestRetranscribeAll() == 1)
        await processor.runRetranscribeQueue()
        #expect(processor.retranscribeQueueCount() == 0)
        #expect(conversation.transcriptionEngine == .whisper)
    }

    @Test func needsKeptAudio() async throws {
        let processor = makeProcessor()
        let conversation = try await record(processor)
        conversation.audioClips = []
        #expect(!conversation.canRetranscribe)
        #expect(await !processor.retranscribe(conversation))
    }

    @Test func switchingServiceFallsBackToAppleUntilWhisperIsReady() async throws {
        let apple = FakeTranscriber(), whisper = FakeTranscriber()
        apple.streamLines = [TranscribedLine(start: 0, end: 1, text: "apple")]
        whisper.streamLines = [TranscribedLine(start: 0, end: 1, text: "whisper", engine: .whisper)]
        let settings = isolatedSettings([SettingsKey.transcriptionEngine: TranscriptionEngine.whisper.rawValue])
        let notReady = EngineSwitchingTranscriptionService(apple: apple, whisper: whisper, settings: settings,
                                                          whisperReady: { false })
        #expect(try await notReady.transcribe(samples: [0], vocabulary: []).first?.text == "apple")
        let ready = EngineSwitchingTranscriptionService(apple: apple, whisper: whisper, settings: settings,
                                                       whisperReady: { true })
        #expect(try await ready.transcribe(samples: [0], vocabulary: []).first?.text == "whisper")
        #expect(whisper.isLoaded)
        await notReady.releaseMemory()                             // even when Apple is the engine now
        #expect(!whisper.isLoaded)
        whisper.streamLines = nil                                  // Whisper fails → Apple
        #expect(try await ready.transcribe(samples: [0], vocabulary: []).first?.text == "apple")
    }

    // Bug 2026-12-13 (Javier): "Re-transcribing… 100%" with "29 waiting", and nothing moved.

    @Test func anInterruptedFinishResumesWithoutListeningAgain() async throws {
        let processor = makeProcessor(charging: true)
        let conversation = try await record(processor)
        // The app closed after the new lines were saved but before cleanup and the summary.
        conversation.retranscribeRequestedAt = t0
        conversation.retranscribeFinishPending = true
        let listened = transcriber.streamedSampleCounts.count
        let summaries = summarizer.receivedTranscripts.count

        await processor.runRetranscribeQueue()

        #expect(transcriber.streamedSampleCounts.count == listened)   // the audio isn't transcribed twice
        #expect(summarizer.receivedTranscripts.count == summaries + 1)  // the summary is redone
        #expect(!conversation.retranscribeFinishPending)
        #expect(processor.retranscribeQueueCount() == 0)
    }

    @Test func staysQueuedUntilTheSummaryIsRedone() async throws {
        let processor = makeProcessor()
        let conversation = try await record(processor)
        transcriber.streamLines = [
            TranscribedLine(start: 0, end: 9, text: "A clearer version of the whole conversation, heard again.", engine: .whisper)
        ]
        processor.requestRetranscribe(conversation)
        #expect(await processor.retranscribe(conversation))
        #expect(conversation.retranscribeRequestedAt == nil)
        #expect(!conversation.retranscribeFinishPending)
        #expect(processor.retranscribing == nil)
    }

    @Test func cancellingAHalfFinishedOneSendsItToRedo() async throws {
        let processor = makeProcessor()
        let conversation = try await record(processor)
        conversation.retranscribeRequestedAt = t0
        conversation.retranscribeFinishPending = true
        conversation.summaryCheckedAt = t0
        processor.cancelAllRetranscribes()
        #expect(processor.retranscribeQueueCount() == 0)
        #expect(!conversation.retranscribeFinishPending)
        #expect(conversation.summaryCheckedAt == nil)       // "Redo older conversations" picks it up
    }

    @Test func redoLeavesQueuedConversationsToRetranscribe() async throws {
        let processor = makeProcessor()
        let conversation = try await record(processor)
        conversation.summaryCheckedAt = nil
        processor.requestRetranscribe(conversation)       // off the charger: waits
        var seen: [ReprocessProgress] = []
        await processor.redoAccuracy { seen.append($0) }
        #expect(seen.isEmpty)
    }

    @Test func redoReportsItsSteps() async throws {
        let processor = makeProcessor()
        let conversation = try await record(processor)
        conversation.summaryCheckedAt = nil
        var seen: [ReprocessProgress] = []
        await processor.redoAccuracy { seen.append($0) }
        #expect(seen.first?.step == .cleanup)
        #expect(seen.last?.step == .summary)
        #expect(seen.allSatisfy { $0.number == 1 && $0.total == 1 && $0.fraction < 1 })
    }

    @Test func aFailedRedoKeepsTheTitle() async throws {
        let processor = makeProcessor()
        let conversation = try await record(processor)
        let title = conversation.title
        #expect(!conversation.summaryItems.isEmpty)
        summarizer.shouldFail = true                       // e.g. a request that timed out
        await processor.resummarize(conversation)
        #expect(conversation.title == title)
    }
}
