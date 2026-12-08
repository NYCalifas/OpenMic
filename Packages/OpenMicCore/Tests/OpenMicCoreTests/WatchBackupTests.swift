import Foundation
import Testing
@testable import OpenMicCore

@Suite("Watch backup mic")
struct WatchBackupTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func clip(at offset: TimeInterval, length: TimeInterval = 60, peak: Float = -20) -> WatchClip {
        WatchClip(startedAt: now.addingTimeInterval(offset), endedAt: now.addingTimeInterval(offset + length), peakPower: peak)
    }

    @Test func clipMetadataRoundTrips() throws {
        let original = clip(at: -120)
        #expect(try WatchClip.from(metadata: original.metadata()) == original)
        #expect(throws: WatchWire.WireError.missingPayload) { try WatchClip.from(metadata: nil) }
    }

    @Test func fileNamesMarkTheWatch() {
        let watch = clip(at: 0)
        #expect(watch.fileName.hasPrefix("watch-"))
        #expect(watch.fileName.hasSuffix(".m4a"))
        #expect(WatchClip.isWatchFile(watch.fileName))
        #expect(!WatchClip.isWatchFile("3F2A.aac"))
    }

    @Test func silentOrTinyClipsAreNotSent() {
        #expect(WatchRecording.isWorthSending(clip(at: 0)))
        #expect(!WatchRecording.isWorthSending(clip(at: 0, peak: -60)))
        #expect(!WatchRecording.isWorthSending(clip(at: 0, length: 0.5)))
    }

    @Test func storageCap() {
        #expect(WatchRecording.storage(unsent: 600) == .ok)
        #expect(WatchRecording.storage(unsent: WatchRecording.storageLimit * 0.85) == .nearlyFull)
        #expect(WatchRecording.storage(unsent: WatchRecording.storageLimit) == .full)
    }

    @Test func clipsOnlyFillTimeTheIPhoneMissed() {
        var log = ListeningLog()
        log.started(at: now.addingTimeInterval(-3600))
        log.stopped(at: now.addingTimeInterval(-600))          // iPhone stopped 10 min ago
        let heard = [DateInterval(start: now.addingTimeInterval(-3600), end: now)]   // and heard speech throughout
        #expect(!log.shouldKeep(clip(at: -1200), now: now, iPhoneSpeech: heard))     // iPhone was listening: drop
        #expect(log.shouldKeep(clip(at: -300), now: now))       // in the gap: keep
        #expect(log.shouldKeep(clip(at: -620), now: now))       // only 20 s overlap: keep
        #expect(!log.shouldKeep(clip(at: -650), now: now, iPhoneSpeech: heard))      // 50 s overlap: drop
    }

    @Test func clipsKeptWhenTheIPhoneHeardNothing() {
        var log = ListeningLog()
        log.started(at: now.addingTimeInterval(-3600))         // iPhone listening, but left in another room
        let watch = clip(at: -300)
        #expect(log.shouldKeep(watch, now: now, iPhoneSpeech: []))
        let elsewhere = DateInterval(start: now.addingTimeInterval(-1000), duration: 20)
        #expect(log.shouldKeep(watch, now: now, iPhoneSpeech: [elsewhere]))
        let sameTime = DateInterval(start: now.addingTimeInterval(-280), duration: 10)
        #expect(!log.shouldKeep(watch, now: now, iPhoneSpeech: [sameTime]))
    }

    @Test func openSpanCountsUntilNow() {
        var log = ListeningLog()
        log.started(at: now.addingTimeInterval(-100))
        log.started(at: now.addingTimeInterval(-50))           // ignored while open
        #expect(log.spans.count == 1)
        let speech = [DateInterval(start: now.addingTimeInterval(-30), duration: 5)]
        #expect(!log.shouldKeep(clip(at: -60), now: now, iPhoneSpeech: speech))
        log.closeOpenSpan(at: now.addingTimeInterval(-90))     // iOS closed the app; last heartbeat
        #expect(log.shouldKeep(clip(at: -60), now: now))
        #expect(!log.isOpen)
    }

    @Test func oldSpansArePruned() {
        var log = ListeningLog()
        log.started(at: now.addingTimeInterval(-9 * 24 * 3600))
        log.stopped(at: now.addingTimeInterval(-8 * 24 * 3600))
        log.started(at: now.addingTimeInterval(-60))
        log.prune(now: now)
        #expect(log.spans.count == 1)
    }

    @Test func lateClipJoinsTheNearestOpenConversation() {
        let near = UUID(), far = UUID(), done = UUID()
        let candidates = [
            LateClipPlacement.Candidate(id: far, start: now.addingTimeInterval(-7200), end: now.addingTimeInterval(-6000), isOpen: true),
            LateClipPlacement.Candidate(id: near, start: now.addingTimeInterval(-900), end: now.addingTimeInterval(-400), isOpen: true),
            LateClipPlacement.Candidate(id: done, start: now.addingTimeInterval(-380), end: now.addingTimeInterval(-200), isOpen: false)
        ]
        let start = now.addingTimeInterval(-300), end = now.addingTimeInterval(-240)
        #expect(LateClipPlacement.pick(start: start, end: end, candidates: candidates, gap: 180) == near)
        #expect(LateClipPlacement.pick(start: start, end: end, candidates: candidates, gap: 60) == nil)
        #expect(LateClipPlacement.pick(start: start, end: end, candidates: [], gap: 180) == nil)
    }

    @Test func promptWhenTheIPhoneStops() {
        var snapshot = WatchSnapshot(status: .interrupted, detail: "Another app is using the mic", updatedAt: now)
        #expect(BackupPrompt.evaluate(snapshot: snapshot, hasHeardFromPhone: true, unreachableSince: nil, now: now)
                == .iPhoneStopped(since: nil, detail: "Another app is using the mic"))
        #expect(BackupPrompt.evaluate(snapshot: snapshot, hasHeardFromPhone: false, unreachableSince: nil, now: now) == nil)

        snapshot.status = .idle        // the user paused: no prompt
        #expect(BackupPrompt.evaluate(snapshot: snapshot, hasHeardFromPhone: true, unreachableSince: nil, now: now) == nil)
    }

    @Test func promptWhenTheIPhoneIsOutOfRange() {
        let snapshot = WatchSnapshot(status: .listening, since: now.addingTimeInterval(-600), updatedAt: now)
        let lost = now.addingTimeInterval(-90)
        #expect(BackupPrompt.evaluate(snapshot: snapshot, hasHeardFromPhone: true, unreachableSince: lost, now: now)
                == .outOfRange(since: lost))
        // Just lost: wait a minute before buzzing.
        #expect(BackupPrompt.evaluate(snapshot: snapshot, hasHeardFromPhone: true,
                                      unreachableSince: now.addingTimeInterval(-10), now: now) == nil)
        #expect(BackupPrompt.outOfRange(since: lost).detail.hasPrefix("Out of range since"))
    }
}

@Suite("Watch clip sidecar")
struct WatchClipSidecarTests {
    @Test func sidecarRoundTrips() throws {
        let clip = WatchClip(startedAt: Date(timeIntervalSince1970: 1_800_000_000),
                             endedAt: Date(timeIntervalSince1970: 1_800_000_060), peakPower: -12)
        #expect(try WatchWire.decodeClip(WatchWire.encodeClip(clip)) == clip)
    }
}
