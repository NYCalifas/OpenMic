/// Lightweight energy-based voice activity detector with an adaptive noise floor,
/// attack (debounce) and hangover. Allocation-free per call, so it can run all day.
///
/// A production second stage (SoundAnalysis speech classifier or a Core ML VAD)
/// runs only when this one fires, to reject TV, music and traffic.
public struct EnergyVAD: Sendable {
    public enum Event: Equatable, Sendable { case silence, speechStarted, speechContinuing, speechEnded }

    /// dB above the noise floor that counts as speech. Lower = more sensitive.
    public var thresholdDB: Float
    /// Silence needed before a speech span closes, in seconds.
    public var hangover: Double
    /// Voiced time needed before speech is declared, in seconds.
    public var attack: Double

    public private(set) var noiseFloorDB: Float = -60
    public private(set) var lastLevelDB: Float = -160
    public private(set) var isInSpeech = false
    private var voicedTime: Double = 0
    private var silentTime: Double = 0

    public init(thresholdDB: Float = 12, hangover: Double = 1.5, attack: Double = 0.25) {
        self.thresholdDB = thresholdDB
        self.hangover = hangover
        self.attack = attack
    }

    /// Maps a 0...1 sensitivity slider to a threshold: 0 → 18 dB, 1 → 6 dB.
    public mutating func setSensitivity(_ value: Double) {
        let clamped = min(1, max(0, value))
        thresholdDB = Float(18 - clamped * 12)
    }

    /// - Parameters:
    ///   - samples: mono Float32 PCM.
    ///   - sampleRate: in Hz.
    public mutating func process(_ samples: UnsafeBufferPointer<Float>, sampleRate: Double) -> Event {
        guard !samples.isEmpty, sampleRate > 0 else { return .silence }
        var sumSquares: Float = 0
        for sample in samples { sumSquares += sample * sample }
        let rms = (sumSquares / Float(samples.count)).squareRoot()
        return process(rms: rms, duration: Double(samples.count) / sampleRate)
    }

    /// Core state machine, exposed for tests and for callers that already have RMS.
    public mutating func process(rms: Float, duration: Double) -> Event {
        let db = 20 * log10f(max(rms, 1e-8))
        lastLevelDB = db
        let isVoiced = db > noiseFloorDB + thresholdDB

        if !isVoiced {
            noiseFloorDB = noiseFloorDB * 0.98 + db * 0.02   // adapt slowly, only in silence
            silentTime += duration
            if !isInSpeech { voicedTime = max(0, voicedTime - duration) }
        } else {
            voicedTime += duration
            silentTime = 0
        }

        switch (isInSpeech, isVoiced) {
        case (false, true) where voicedTime + Self.epsilon >= attack:
            isInSpeech = true
            return .speechStarted
        case (true, _) where silentTime + Self.epsilon >= hangover:
            isInSpeech = false
            voicedTime = 0
            return .speechEnded
        case (true, _):
            return .speechContinuing
        default:
            return .silence
        }
    }

    /// Absorbs floating-point drift from summing many small buffer durations.
    private static let epsilon = 1e-6

    /// 0...1 level for UI meters (-60 dB → 0, 0 dB → 1).
    public var normalizedLevel: Float { min(1, max(0, (lastLevelDB + 60) / 60)) }
}

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
