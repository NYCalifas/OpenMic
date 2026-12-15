import Foundation
import Testing
@testable import OpenMicCore

@Suite("NonSpeechFilter")
struct NonSpeechFilterTests {
    typealias Line = NonSpeechFilter.Line

    @Test func findsStockPhraseLoops() {
        #expect(NonSpeechFilter.stockPhrase(in: "Thank you, thank you, thank you.").map { "\($0.phrase)×\($0.repeats)" } == "thank you×3")
        #expect(NonSpeechFilter.stockPhrase(in: "Thank you.").map { "\($0.phrase)×\($0.repeats)" } == "thank you×1")
        #expect(NonSpeechFilter.stockPhrase(in: "you you you you").map { "\($0.phrase)×\($0.repeats)" } == "you×4")
        #expect(NonSpeechFilter.stockPhrase(in: "Thank you for the notes") == nil)
        #expect(NonSpeechFilter.stockPhrase(in: "Let's ship it.") == nil)
    }

    @Test func spotsCaptionOutros() {
        #expect(NonSpeechFilter.isOutro("Thanks for watching!"))
        #expect(NonSpeechFilter.isOutro("Subtitles by the Amara.org community"))
        #expect(!NonSpeechFilter.isOutro("Thanks for coming in today"))
    }

    /// Javier 2026-12-14: Whisper wrote Russian "To be continued..." on silence between
    /// English lines, once with a "*pain*" sound caption in front.
    @Test func spotsForeignCaptionOutros() {
        #expect(NonSpeechFilter.isOutro("Продолжение следует..."))
        #expect(NonSpeechFilter.isOutro("*pain* Продолжение следует..."))
        #expect(NonSpeechFilter.isOutro("Субтитры сделал DimaTorzok"))
        #expect(NonSpeechFilter.isOutro("Subtítulos realizados por la comunidad de Amara.org"))
        #expect(NonSpeechFilter.isOutro("ご視聴ありがとうございました"))
        #expect(!NonSpeechFilter.isOutro("Me gustan los subtítulos en inglés"))
        #expect(!NonSpeechFilter.isOutro("We will continue this tomorrow"))
    }

    @Test func oldTranscriptsLoseForeignCaptionLines() {
        let lines = [
            Line(start: 0, end: 5, text: "Okay, thank you Kevin. Talk later."),
            Line(start: 30, end: 33, text: "Продолжение следует..."),
            Line(start: 50, end: 53, text: "*pain* Продолжение следует..."),
            Line(start: 70, end: 75, text: "So non-infrastructure goes to the PM."),
        ]
        #expect(NonSpeechFilter.keep(lines, speech: nil) == [0, 3])
    }

    @Test func englishToBeContinuedNeedsSpeech() {
        let line = [Line(start: 0, end: 2, text: "To be continued...")]
        let silent = SpeechPresence(windows: [.init(start: 0, end: 2, speech: 0.05, typing: 0)])
        let talking = SpeechPresence(windows: [.init(start: 0, end: 2, speech: 0.9, typing: 0)])
        #expect(NonSpeechFilter.keep(line, speech: silent).isEmpty)
        #expect(NonSpeechFilter.keep(line, speech: talking) == [0])
    }

    @Test func dropsTypingHallucinationsWithNoSpeechHeard() {
        let lines = [Line(start: 0, end: 2, text: "Let's review the budget."),
                     Line(start: 10, end: 12, text: "Thank you."),
                     Line(start: 12, end: 14, text: "Thank you. Thank you.")]
        let speech = SpeechPresence(windows: [
            .init(start: 0, end: 3, speech: 0.9, typing: 0),
            .init(start: 9, end: 15, speech: 0.05, typing: 0.8),
        ])
        #expect(NonSpeechFilter.keep(lines, speech: speech) == [0])
    }

    @Test func keepsRealThankYouWhenSpeechWasHeard() {
        let lines = [Line(start: 4, end: 5, text: "Thank you."), Line(start: 5, end: 6, text: "Okay.")]
        let speech = SpeechPresence(windows: [.init(start: 3, end: 6, speech: 0.8, typing: 0.1)])
        #expect(NonSpeechFilter.keep(lines, speech: speech) == [0, 1])
    }

    @Test func withoutClassifierDropsOnlyLoopsAndOutros() {
        let lines = [Line(start: 0, end: 1, text: "Thank you."),           // lone: kept
                     Line(start: 2, end: 3, text: "Sounds good."),
                     Line(start: 4, end: 5, text: "Thank you."),           // run of 3: dropped
                     Line(start: 5, end: 6, text: "Thank you."),
                     Line(start: 6, end: 7, text: "Thank you."),
                     Line(start: 8, end: 9, text: "Yeah."),                // "yeah" never a loop
                     Line(start: 9, end: 10, text: "Yeah. Yeah. Yeah."),
                     Line(start: 11, end: 12, text: "Thanks for watching!")]
        #expect(NonSpeechFilter.keep(lines, speech: nil) == [0, 1, 5, 6])
    }

    @Test func oneLineLoopIsDropped() {
        #expect(NonSpeechFilter.loopIndexes([Line(start: 0, end: 3, text: "Thank you, thank you, thank you.")]) == [0])
        #expect(NonSpeechFilter.loopIndexes([Line(start: 0, end: 2, text: "Thank you. Thank you.")]).isEmpty)
    }

    @Test func pauseBreaksALoop() {
        let lines = [Line(start: 0, end: 1, text: "Thank you."),
                     Line(start: 6, end: 7, text: "Thank you."),     // 5 s later: new run
                     Line(start: 7.5, end: 8, text: "Thank you.")]
        #expect(NonSpeechFilter.loopIndexes(lines).isEmpty)
        let fast = lines + [Line(start: 8.5, end: 9, text: "Thank you.")]
        #expect(NonSpeechFilter.loopIndexes(fast) == [1, 2, 3])
    }

    @Test func clipWithNoSpeechIsNonSpeech() {
        let typing = SpeechPresence(windows: [.init(start: 0, end: 1, speech: 0.02, typing: 0.9),
                                              .init(start: 1, end: 2, speech: 0.1, typing: 0.7)])
        #expect(typing.isNonSpeech)
        #expect(typing.isMostlyTyping)
        let talk = SpeechPresence(windows: [.init(start: 0, end: 1, speech: 0.02, typing: 0.9),
                                            .init(start: 1, end: 2, speech: 0.85, typing: 0.1)])
        #expect(!talk.isNonSpeech)
        #expect(!SpeechPresence(windows: []).isNonSpeech)   // no result is not proof of silence
        #expect(typing.isTypingNoise)
        #expect(!talk.isTypingNoise)
    }

    @Test func quietSpeechWithoutTypingIsKept() {
        // Far-away talk: the classifier is unsure (below 0.3) and hears no typing.
        let quiet = SpeechPresence(windows: [.init(start: 0, end: 1, speech: 0.2, typing: 0.01),
                                             .init(start: 1, end: 2, speech: 0.15, typing: 0)])
        #expect(quiet.isNonSpeech)
        #expect(!quiet.isTypingNoise)
    }

    @Test func shiftAndMergeKeepClipTimes() {
        let a = SpeechPresence(windows: [.init(start: 0, end: 1, speech: 0.9, typing: 0)])
        let b = SpeechPresence(windows: [.init(start: 0, end: 1, speech: 0.9, typing: 0)]).shifted(by: 30)
        let merged = SpeechPresence.merged([b, a])
        #expect(merged.windows.map(\.start) == [0, 30])
        #expect(merged.hasSpeech(from: 30.2, to: 30.8))
        #expect(!merged.hasSpeech(from: 10, to: 20))
    }
}

@Suite("Whisper no-speech rule")
struct WhisperNoiseRuleTests {
    @Test func followsOpenAIReferenceThresholds() {
        #expect(WhisperText.isLikelyNoise(noSpeechProb: 0.9, avgLogprob: -0.2))
        #expect(WhisperText.isLikelyNoise(noSpeechProb: 0.7, avgLogprob: -1.4))
        #expect(!WhisperText.isLikelyNoise(noSpeechProb: 0.7, avgLogprob: -0.3))
        #expect(!WhisperText.isLikelyNoise(noSpeechProb: 0.1, avgLogprob: -1.4))
    }
}
