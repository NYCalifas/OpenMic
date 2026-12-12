import Foundation
import OpenMicCore
import SwiftData
import Testing
@testable import OpenMic

/// Settings › Testing: one "processing finished" notification per run.
@MainActor
@Suite("Processing finished notification")
struct ProcessingNoticeAppTests {
    let container = Persistence.inMemory()
    let transcriber = FakeTranscriber()
    let notifier = FakeProcessingNotifier()
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func makeProcessor(settings: SettingsStore) -> ConversationProcessor {
        ConversationProcessor(context: container.mainContext, dependencies: .init(
            transcriber: transcriber, diarizer: FakeDiarizer(), embedder: FakeEmbedder(), summarizer: FakeSummarizer(),
            audioStore: FakeAudioStore(), location: nil, conditions: FakeConditions(), background: FakeBackground(),
            settings: settings, processingDone: notifier, now: { [t0] in t0.addingTimeInterval(36_000) }))
    }

    /// Three conversations, far enough apart to be separate.
    func enqueueThree(into processor: ConversationProcessor) {
        for index in 0..<3 {
            let name = "c\(index).m4a"
            transcriber.linesByFile[name] = [TranscribedLine(start: 0, end: 6, text: "We moved the launch to Friday so design has time.")]
            let start = t0.addingTimeInterval(Double(index) * 3_600)
            processor.enqueue(CapturedSegment(fileName: name, startedAt: start, endedAt: start.addingTimeInterval(20)))
        }
        processor.closeConversationIfIdle(force: true)
    }

    @Test func runOfThreeNotifiesOnceWithTheCount() async {
        let processor = makeProcessor(settings: isolatedSettings())
        enqueueThree(into: processor)
        await processor.processAll()
        #expect(notifier.notices.count == 1)
        let notice = notifier.notices.first
        #expect(notice?.job == .newConversations)
        #expect(notice?.body == "3 of 3 conversations have completed processing.")
    }

    @Test func offSendsNothing() async {
        let settings = isolatedSettings()
        settings.defaults.set(false, forKey: SettingsKey.processingNotice)
        let processor = makeProcessor(settings: settings)
        enqueueThree(into: processor)
        await processor.processAll()
        #expect(notifier.notices.isEmpty)
    }

    @Test func onlyMineSkipsNewConversations() async {
        let settings = isolatedSettings()
        settings.defaults.set(ProcessingNoticeLevel.onlyMine.rawValue, forKey: SettingsKey.processingNoticeLevel)
        let processor = makeProcessor(settings: settings)
        enqueueThree(into: processor)
        await processor.processAll()
        #expect(notifier.notices.isEmpty)
    }
}
