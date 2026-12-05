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
