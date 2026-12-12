import Foundation
import Testing
@testable import OpenMicCore

/// Harvey 2026-12-08: couldn't find speaker labels to name voices, because a failed
/// diarization hid them. The People row now says why, and Unknown can be assigned.
@Suite("Speaker issues")
struct SpeakerIssueTests {
    @Test func noIssueOnceSpeakersExist() {
        #expect(SpeakerIssue.resolve(stored: .failed, hasSpeakers: true, hasAudio: true) == nil)
    }

    @Test func missingAudioWinsAndCantRetry() {
        let issue = SpeakerIssue.resolve(stored: .modelsUnavailable, hasSpeakers: false, hasAudio: false)
        #expect(issue == .noAudio)
        #expect(issue?.canRetry == false)
    }

    @Test func olderConversationsWithAudioReadAsNoVoices() {
        #expect(SpeakerIssue.resolve(stored: nil, hasSpeakers: false, hasAudio: true) == .noVoices)
        #expect(SpeakerIssue.resolve(stored: .modelsUnavailable, hasSpeakers: false, hasAudio: true) == .modelsUnavailable)
    }

    /// Javier 2026-12-12: "the audio was already deleted" showed while the audio was kept.
    @Test func storedNoAudioWithAudioKeptCanRetry() {
        let issue = SpeakerIssue.resolve(stored: .noAudio, hasSpeakers: false, hasAudio: true)
        #expect(issue == .failed)
        #expect(issue?.canRetry == true)
    }

    @Test func onlyFailuresHoldAudio() {
        #expect(SpeakerIssue.modelsUnavailable.holdsAudio)
        #expect(SpeakerIssue.failed.holdsAudio)
        #expect(!SpeakerIssue.noVoices.holdsAudio)
        #expect(!SpeakerIssue.noAudio.holdsAudio)
        #expect(SpeakerIssue.allCases.allSatisfy { !$0.detail.isEmpty })
    }

    @Test func assignmentReusesANamedKey() {
        let names = ["2": "Maria", "1": "Me"]
        #expect(SpeakerAssignment.key(for: "maria", names: names, existingKeys: ["1", "2"]) == "2")
        #expect(SpeakerAssignment.key(for: "Me", names: names, existingKeys: []) == "1")
    }

    @Test func assignmentMakesANewKey() {
        #expect(SpeakerAssignment.key(for: "Dana", names: ["2": "Maria"], existingKeys: ["1", "2"]) == "3")
        #expect(SpeakerAssignment.key(for: nil, names: [:], existingKeys: []) == "1")
        #expect(SpeakerAssignment.key(for: nil, names: ["4": "Lee"], existingKeys: ["1"]) == "5")
    }
}
