import Foundation
import Testing
@testable import OpenMicCore

@Suite("EnergyVAD")
struct EnergyVADTests {
    let quiet: Float = 0.0005   // about -66 dB
    let loud: Float = 0.1       // -20 dB

    @Test func staysSilentOnNoise() {
        var vad = EnergyVAD()
        for _ in 0..<100 { #expect(vad.process(rms: quiet, duration: 0.1) == .silence) }
        #expect(!vad.isInSpeech)
    }

    @Test func needsAttackTimeBeforeSpeech() {
        var vad = EnergyVAD(attack: 0.25)
        #expect(vad.process(rms: loud, duration: 0.1) == .silence)
        #expect(vad.process(rms: loud, duration: 0.1) == .silence)
        #expect(vad.process(rms: loud, duration: 0.1) == .speechStarted)
        #expect(vad.process(rms: loud, duration: 0.1) == .speechContinuing)
    }

    @Test func endsAfterHangover() {
        var vad = EnergyVAD(hangover: 1.0, attack: 0.1)
        _ = vad.process(rms: loud, duration: 0.1)
        #expect(vad.isInSpeech)
        for _ in 0..<9 { #expect(vad.process(rms: quiet, duration: 0.1) == .speechContinuing) }
        #expect(vad.process(rms: quiet, duration: 0.1) == .speechEnded)
        #expect(!vad.isInSpeech)
    }

    @Test func clickDoesNotTriggerSpeech() {
        var vad = EnergyVAD(attack: 0.25)
        #expect(vad.process(rms: loud, duration: 0.05) == .silence)
        for _ in 0..<5 { #expect(vad.process(rms: quiet, duration: 0.1) == .silence) }
    }

    @Test func sensitivityMapsToThreshold() {
        var vad = EnergyVAD()
        vad.setSensitivity(0); #expect(vad.thresholdDB == 18)
        vad.setSensitivity(1); #expect(vad.thresholdDB == 6)
        vad.setSensitivity(5); #expect(vad.thresholdDB == 6)
    }

    @Test func processesRawSamples() {
        var vad = EnergyVAD(attack: 0.01)
        let samples = [Float](repeating: 0.2, count: 1600)
        let event = samples.withUnsafeBufferPointer { vad.process($0, sampleRate: 16_000) }
        #expect(event == .speechStarted)
        #expect(vad.normalizedLevel > 0.7)
    }

    @Test func emptyBufferIsSilence() {
        var vad = EnergyVAD()
        let event = [Float]().withUnsafeBufferPointer { vad.process($0, sampleRate: 16_000) }
        #expect(event == .silence)
    }
}

@Suite("Dictation endpointing")
struct DictationEndpointerTests {
    let t0 = Date(timeIntervalSince1970: 1_000)

    @Test func submitsAfterPause() {
        var endpointer = DictationEndpointer(startedAt: t0)
        endpointer.update(text: "When is", at: t0.addingTimeInterval(1))
        endpointer.update(text: "When is my dentist appointment", at: t0.addingTimeInterval(2))
        #expect(endpointer.decision(at: t0.addingTimeInterval(2.9)) == nil)
        #expect(endpointer.decision(at: t0.addingTimeInterval(3.1)) == .submit)   // 1 s pause sends
    }

    @Test func sameTextDoesNotResetTheTimer() {
        var endpointer = DictationEndpointer(startedAt: t0)
        endpointer.update(text: "Hello there", at: t0.addingTimeInterval(1))
        endpointer.update(text: "Hello there ", at: t0.addingTimeInterval(2))
        #expect(endpointer.decision(at: t0.addingTimeInterval(2.1)) == .submit)
    }

    @Test func givesUpWhenNothingIsSaid() {
        let endpointer = DictationEndpointer(startedAt: t0)
        #expect(endpointer.decision(at: t0.addingTimeInterval(5)) == nil)
        #expect(endpointer.decision(at: t0.addingTimeInterval(8)) == .noSpeech)
    }

    @Test func sendDelayOptions() {
        #expect(AskSendDelay.allCases.map(\.seconds) == [1.0, 1.5, 2.5])
        #expect(AskSendDelay.fast.detail == "1 s")
        #expect(AskSendDelay.normal.detail == "1.5 s")
        var relaxed = DictationEndpointer(startedAt: t0, silence: AskSendDelay.relaxed.seconds)
        relaxed.update(text: "What did Maya say", at: t0.addingTimeInterval(1))
        #expect(relaxed.decision(at: t0.addingTimeInterval(3.4)) == nil)
        #expect(relaxed.decision(at: t0.addingTimeInterval(3.6)) == .submit)
    }

    @Test func capsLongDictation() {
        var endpointer = DictationEndpointer(startedAt: t0, silence: 100)
        endpointer.update(text: "a", at: t0.addingTimeInterval(1))
        #expect(endpointer.decision(at: t0.addingTimeInterval(61)) == .submit)
    }
}
