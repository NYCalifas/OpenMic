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
        // Starts 0.5 s after clip a's saved end (an older clip's pre-roll drift): plays from a.
        let late = PlaybackPlan.pieces(from: t0.addingTimeInterval(30.5), to: t0.addingTimeInterval(32), clips: clips)
        #expect(late.map(\.fileName) == ["a"])
        #expect(abs(late[0].from - 30.2) < 0.001)
        #expect(abs(late[0].to - 32) < 0.001)
        // Further past the end, or before a clip starts: that audio isn't in any file.
        #expect(PlaybackPlan.pieces(from: t0.addingTimeInterval(31), to: t0.addingTimeInterval(33), clips: clips).isEmpty)
        #expect(PlaybackPlan.pieces(from: t0.addingTimeInterval(38), to: t0.addingTimeInterval(39.9), clips: clips).isEmpty)
    }

    /// Javier 2026-12-16: a 3 s line starting 0.05 s after a clip ended played only that
    /// clip's last 0.25 s (the lead-in), the wrong sound.
    @Test func leadInAloneDoesNotMatchAClip() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let a = PlaybackPlan.Clip(fileName: "a", startedAt: t0, endedAt: t0.addingTimeInterval(30))
        let b = PlaybackPlan.Clip(fileName: "b", startedAt: t0.addingTimeInterval(30.05), endedAt: t0.addingTimeInterval(60))
        let pieces = PlaybackPlan.pieces(from: t0.addingTimeInterval(30.05), to: t0.addingTimeInterval(33), clips: [a, b])
        #expect(pieces.map(\.fileName) == ["b"])
        #expect(pieces[0].from == 0 && abs(pieces[0].to - 2.95) < 0.001)
        // A line that only touches the next clip with its last instant isn't that clip's either.
        let c = PlaybackPlan.Clip(fileName: "c", startedAt: t0.addingTimeInterval(33), endedAt: t0.addingTimeInterval(50))
        #expect(PlaybackPlan.pieces(from: t0.addingTimeInterval(31), to: t0.addingTimeInterval(33), clips: [a, c]).isEmpty)
    }

    /// A line that only grazes a clip (its first 0.1 s or last 0.2 s) has no playable audio.
    @Test func lineThatBarelyTouchesAClipDoesNotPlay() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let a = PlaybackPlan.Clip(fileName: "a", startedAt: t0, endedAt: t0.addingTimeInterval(30))
        let b = PlaybackPlan.Clip(fileName: "b", startedAt: t0.addingTimeInterval(35.8), endedAt: t0.addingTimeInterval(60))
        #expect(PlaybackPlan.pieces(from: t0.addingTimeInterval(29.9), to: t0.addingTimeInterval(32.9), clips: [a]).isEmpty)
        #expect(PlaybackPlan.pieces(from: t0.addingTimeInterval(33), to: t0.addingTimeInterval(36), clips: [b]).isEmpty)
        // Across two clips, the parts add up: it plays.
        let c = PlaybackPlan.Clip(fileName: "c", startedAt: t0.addingTimeInterval(30), endedAt: t0.addingTimeInterval(60))
        #expect(PlaybackPlan.pieces(from: t0.addingTimeInterval(29), to: t0.addingTimeInterval(31), clips: [a, c]).map(\.fileName) == ["a", "c"])
        // A short "Yes." mostly inside a clip still plays.
        #expect(!PlaybackPlan.pieces(from: t0.addingTimeInterval(29.8), to: t0.addingTimeInterval(30.1), clips: [a]).isEmpty)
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
