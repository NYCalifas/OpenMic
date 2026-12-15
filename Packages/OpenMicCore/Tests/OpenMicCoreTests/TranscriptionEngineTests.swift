import Foundation
import Testing
@testable import OpenMicCore

/// Harvey 2026-12-09: a Settings choice between Apple's transcriber and Whisper,
/// used for new conversations and Re-transcribe.
@Suite("Transcription engine")
struct TranscriptionEngineTests {
    @Test func defaultsToApple() {
        #expect(TranscriptionEngine.stored(nil) == .apple)
        #expect(TranscriptionEngine.stored("nonsense") == .apple)
        #expect(TranscriptionEngine.stored("whisper") == .whisper)
    }

    @Test func whisperRunsOnlyOnceDownloaded() {
        #expect(TranscriptionEngine.resolve(chosen: .whisper, whisperReady: true) == .whisper)
        #expect(TranscriptionEngine.resolve(chosen: .whisper, whisperReady: false) == .apple)
        #expect(TranscriptionEngine.resolve(chosen: .apple, whisperReady: true) == .apple)
    }

    @Test func promptListsUniqueHintsWithinLimit() {
        #expect(WhisperText.prompt(from: []) == nil)
        #expect(WhisperText.prompt(from: [" Priya ", "priya", "Bengaluru", ""]) == "Priya, Bengaluru")
        let many = (1...200).map { "Name\($0)" }
        let prompt = WhisperText.prompt(from: many, maxCharacters: 50)
        #expect((prompt?.count ?? 0) <= 50)
        #expect(prompt?.hasPrefix("Name1, Name2") == true)
    }

    /// Whisper is told the language instead of guessing it (it guessed Russian on silence).
    @Test func languageFollowsIPhoneLanguages() {
        #expect(WhisperText.language(preferred: ["en-US", "es-MX"]) == "en")
        #expect(WhisperText.language(preferred: ["es-US", "en-US"]) == "es")
        #expect(WhisperText.language(preferred: ["zh-Hans-CN"]) == "zh")
        #expect(WhisperText.language(preferred: ["nb-NO"]) == "no")
        #expect(WhisperText.language(preferred: ["xx-YY", "fr-CA"]) == "fr")
        #expect(WhisperText.language(preferred: []) == "en")
    }

    @Test func cleanStripsTokensAndMarkers() {
        #expect(WhisperText.clean("<|en|><|0.00|> Let's move the launch.<|4.20|>") == "Let's move the launch.")
        #expect(WhisperText.clean(" [BLANK_AUDIO] ") == nil)
        #expect(WhisperText.clean("(music)") == nil)
        #expect(WhisperText.clean("  ...  ") == nil)
        #expect(WhisperText.clean("Okay,   see you at 5.") == "Okay, see you at 5.")
        #expect(WhisperText.clean("*pain*") == nil)
        #expect(WhisperText.clean("♪ ♪") == nil)
        #expect(WhisperText.clean("*laughs* Sure, send it.") == "Sure, send it.")
    }
}

@Suite("Re-transcribe merge")
struct RetranscriptionTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    @Test func keepsEditedLinesAndDropsNewLinesUnderThem() {
        let old = [
            Retranscription.OldLine(start: at(0), end: at(4), text: "Move launch to the twelfth", speakerKey: "S1", isUserEdited: true),
            Retranscription.OldLine(start: at(5), end: at(8), text: "ok tell marco", speakerKey: "S2", isUserEdited: false),
        ]
        let new = [
            Retranscription.NewLine(start: at(0.2), end: at(3.8), text: "Let's move the launch to the 12th."),
            Retranscription.NewLine(start: at(5.1), end: at(7.9), text: "Okay, I'll tell Marco."),
        ]
        let merged = Retranscription.merge(old: old, new: new)
        #expect(merged.map(\.text) == ["Move launch to the twelfth", "Okay, I'll tell Marco."])
        #expect(merged[0].keptOldIndex == 0)
        #expect(merged[1].speakerKey == "S2")
    }

    @Test func speakersCarryOverByTime() {
        let old = [
            Retranscription.OldLine(start: at(0), end: at(10), text: "a", speakerKey: "S1", isUserEdited: false),
            Retranscription.OldLine(start: at(10), end: at(20), text: "b", speakerKey: "S2", isUserEdited: false),
        ]
        let new = [
            Retranscription.NewLine(start: at(8), end: at(18), text: "mostly S2"),
            Retranscription.NewLine(start: at(21), end: at(22), text: "just after S2"),
            Retranscription.NewLine(start: at(40), end: at(41), text: "far away"),
        ]
        let merged = Retranscription.merge(old: old, new: new)
        #expect(merged.map(\.speakerKey) == ["S2", "S2", nil])
    }

    @Test func snapshotRoundTrips() {
        let snap = RetranscribeUndo(engine: .apple, lines: [
            .init(start: at(0), end: at(1), text: "hi", speakerKey: "S1", originalText: nil,
                  cleanedByOpenMic: false, keepAsHeard: false, recordedOnWatch: true)])
        #expect(RetranscribeUndo.decode(snap.encoded()) == snap)
        #expect(RetranscribeUndo.decode(nil) == nil)
    }
}
