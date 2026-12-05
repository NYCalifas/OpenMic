import AVFoundation
import Accelerate

/// Lightweight, allocation-free energy VAD with an adaptive noise floor and hangover.
///
/// Why energy-based first: it costs almost nothing per buffer, so it can run all day.
/// A production build adds a second stage (SoundAnalysis `SNClassifySoundRequest`
/// "speech" class, or a small Core ML VAD such as Silero) that runs ONLY when this
/// stage fires, to reject TV, music and traffic noise.
struct VoiceActivityDetector {
    enum Event { case speechStarted, speechContinuing, speechEnded, silence }

    /// dB above the noise floor needed to count as speech. Lower = more sensitive.
    var thresholdDB: Float = 12
    /// How long speech must be absent before a speech span is closed.
    var hangover: TimeInterval = 1.5
    /// Minimum voiced time before declaring speech (debounce clicks/bumps).
    var attack: TimeInterval = 0.25

    private(set) var noiseFloorDB: Float = -60
    private(set) var lastLevelDB: Float = -160
    private var inSpeech = false
    private var voicedTime: TimeInterval = 0
    private var silentTime: TimeInterval = 0

    mutating func process(_ buffer: AVAudioPCMBuffer) -> Event {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return .silence }
        let frames = vDSP_Length(buffer.frameLength)
        let duration = Double(buffer.frameLength) / buffer.format.sampleRate

        var rms: Float = 0
        vDSP_rmsqv(channel, 1, &rms, frames)
        let db = 20 * log10(max(rms, 1e-8))
        lastLevelDB = db

        let isVoiced = db > noiseFloorDB + thresholdDB

        // Adapt the noise floor slowly, and only when we are not in speech.
        if !isVoiced {
            noiseFloorDB = noiseFloorDB * 0.98 + db * 0.02
        }

        if isVoiced {
            voicedTime += duration
            silentTime = 0
        } else {
            silentTime += duration
            if !inSpeech { voicedTime = max(0, voicedTime - duration) }
        }

        switch (inSpeech, isVoiced) {
        case (false, true) where voicedTime >= attack:
            inSpeech = true
            return .speechStarted
        case (true, _) where silentTime >= hangover:
            inSpeech = false
            voicedTime = 0
            return .speechEnded
        case (true, _):
            return .speechContinuing
        default:
            return .silence
        }
    }

    /// Normalised 0...1 level for UI meters.
    var normalizedLevel: Float {
        min(1, max(0, (lastLevelDB + 60) / 60))
    }
}
