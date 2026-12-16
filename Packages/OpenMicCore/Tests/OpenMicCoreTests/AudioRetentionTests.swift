import Foundation
import Testing
@testable import OpenMicCore

/// Harvey 2026-12-08: "the same duration selections as transcriptions for audio", plus tap to play.
@Suite("Audio retention and playback")
struct AudioRetentionTests {
    let day: TimeInterval = 86_400

    @Test func upgradingKeepsTheOldSwitchMeaning() {
        #expect(AudioRetention.stored(nil, legacyKeepAudio: true) == .never)
        #expect(AudioRetention.stored(nil, legacyKeepAudio: false) == .rightAway)
        #expect(AudioRetention.stored("week", legacyKeepAudio: true) == .week)
    }

    @Test func audioNeverOutlivesItsTranscript() {
        #expect(AudioRetention.never.hold(transcriptDays: 30) == 30 * day)
        #expect(AudioRetention.year.hold(transcriptDays: 7) == 7 * day)
        #expect(AudioRetention.week.hold(transcriptDays: 30) == 7 * day)
        #expect(AudioRetention.never.hold(transcriptDays: 0) == nil)            // both kept forever
        #expect(AudioRetention.year.isCapped(byTranscriptDays: 30))
        #expect(!AudioRetention.week.isCapped(byTranscriptDays: 30))
    }

    @Test func voiceLearningHoldsAtLeastADay() {
        #expect(AudioRetention.rightAway.hold(transcriptDays: 30) == 0)
        #expect(AudioRetention.rightAway.hold(transcriptDays: 30, minimumHold: day) == day)
        #expect(AudioRetention.month.hold(transcriptDays: 0, minimumHold: day) == 30 * day)
    }

    @Test func playbackStartsJustBeforeTheLineAndCrossesClips() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let clips = [PlaybackPlan.Clip(fileName: "b", startedAt: t0.addingTimeInterval(60), endedAt: t0.addingTimeInterval(120)),
                     PlaybackPlan.Clip(fileName: "a", startedAt: t0, endedAt: t0.addingTimeInterval(60))]
        let one = PlaybackPlan.pieces(from: t0.addingTimeInterval(10), to: t0.addingTimeInterval(14), clips: clips)
        #expect(one.map(\.fileName) == ["a"])
        #expect(abs(one[0].from - 9.7) < 0.001)
        #expect(one[0].to == 14)
        let across = PlaybackPlan.pieces(from: t0.addingTimeInterval(58), to: t0.addingTimeInterval(63), clips: clips)
        #expect(across.map(\.fileName) == ["a", "b"])
        #expect(across[1].from == 0 && across[1].to == 3)
        #expect(PlaybackPlan.pieces(from: t0.addingTimeInterval(200), to: t0.addingTimeInterval(201), clips: clips).isEmpty)
    }

    @Test func lineJustPastAClipStillPlays() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let clips = [PlaybackPlan.Clip(fileName: "a", startedAt: t0, endedAt: t0.addingTimeInterval(30)),
                     PlaybackPlan.Clip(fileName: "b", startedAt: t0.addingTimeInterval(40), endedAt: t0.addingTimeInterval(70))]
        // Starts 0.6 s after clip a's saved end (pre-roll drift): plays from clip a at its own offset.
        let late = PlaybackPlan.pieces(from: t0.addingTimeInterval(30.6), to: t0.addingTimeInterval(32), clips: clips)
        #expect(late.map(\.fileName) == ["a"])
        #expect(abs(late[0].from - 30.3) < 0.001)
        #expect(abs(late[0].to - 32) < 0.001)
        // Ends just before clip b starts: plays clip b from its start.
        let early = PlaybackPlan.pieces(from: t0.addingTimeInterval(38), to: t0.addingTimeInterval(39), clips: clips)
        #expect(early.map(\.fileName) == ["b"])
        #expect(early[0].from == 0)
        // Far from any clip: nothing to play.
        #expect(PlaybackPlan.pieces(from: t0.addingTimeInterval(34), to: t0.addingTimeInterval(36), clips: clips).isEmpty)
    }

    @Test func storageEstimateUsesHowLongAudioIsReallyKept() {
        #expect(AudioRetention.rightAway.storageEstimate(transcriptDays: 30) == nil)
        #expect(AudioRetention.week.storageEstimate(transcriptDays: 30) == "About 250 MB")
        #expect(AudioRetention.month.storageEstimate(transcriptDays: 30) == "About 1 GB")
        #expect(AudioRetention.year.storageEstimate(transcriptDays: 0) == "About 12 GB")
        #expect(AudioRetention.year.storageEstimate(transcriptDays: 30) == "About 1 GB")     // capped by transcripts
        #expect(AudioRetention.never.storageEstimate(transcriptDays: 7) == "About 250 MB")
        #expect(AudioRetention.never.storageEstimate(transcriptDays: 0) == "About 12 GB a year")
    }
}
