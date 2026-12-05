import AVFoundation
import Foundation
#if canImport(FluidAudio)
import FluidAudio
#endif

/// "Who spoke when" for a whole conversation.
///
/// Apple's Speech framework has no diarization API (as of iOS 27), so OpenMic uses
/// FluidAudio — Apache-2.0, pyannote Community-1 + WeSpeaker models compiled to
/// Core ML and run on the Neural Engine, fully on device.
///
/// Setup: File › Add Package Dependencies… → https://github.com/FluidInference/FluidAudio.git
/// Without the package the app still builds and runs, with a single unlabeled speaker.
///
/// Privacy & law: this produces anonymous turns ("Speaker 1/2/3") per conversation.
/// It does NOT store voiceprints of other people. Recognising named people across
/// conversations would create biometric identifiers (Illinois BIPA, Texas CUBI,
/// Washington) and needs their written consent — see the plan before enabling it.
protocol SpeakerDiarizing: Sendable {
    func prepare() async throws
    /// - Parameter samples: 16 kHz mono Float32.
    func diarize(samples: [Float]) async throws -> [SpeakerTurn]
}

struct SpeakerTurn: Sendable {
    let speakerKey: String     // "1", "2", … in order of first appearance
    let start: TimeInterval    // seconds from the start of `samples`
    let end: TimeInterval
}

enum Diarization {
    static func makeDefault() -> SpeakerDiarizing {
        #if canImport(FluidAudio)
        return FluidAudioDiarizer()
        #else
        return NoOpDiarizer()
        #endif
    }

    /// Renames raw diarizer ids to "1", "2", … in order of first appearance.
    static func normalize(_ raw: [(id: String, start: TimeInterval, end: TimeInterval)]) -> [SpeakerTurn] {
        var mapping: [String: String] = [:]
        return raw.sorted { $0.start < $1.start }.map { turn in
            let key = mapping[turn.id] ?? {
                let next = String(mapping.count + 1)
                mapping[turn.id] = next
                return next
            }()
            return SpeakerTurn(speakerKey: key, start: turn.start, end: turn.end)
        }
    }

    /// Speaker with the largest time overlap with [start, end).
    static func speaker(for start: TimeInterval, _ end: TimeInterval, in turns: [SpeakerTurn]) -> String? {
        var best: (key: String, overlap: TimeInterval)?
        for turn in turns {
            let overlap = min(end, turn.end) - max(start, turn.start)
            if overlap > 0, overlap > (best?.overlap ?? 0) { best = (turn.speakerKey, overlap) }
        }
        return best?.key
    }

    /// Reads our 16 kHz mono AAC clips back into one contiguous sample array,
    /// returning each clip's offset (seconds) on that combined timeline.
    static func loadSamples(clips: [AudioClipRef]) throws -> (samples: [Float], offsets: [String: TimeInterval]) {
        var samples: [Float] = []
        var offsets: [String: TimeInterval] = [:]
        for clip in clips.sorted(by: { $0.startedAt < $1.startedAt }) {
            let url = Storage.audioDirectory.appending(path: clip.fileName)
            guard FileManager.default.fileExists(atPath: url.path()) else { continue }
            let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                frameCapacity: AVAudioFrameCount(file.length)) else { continue }
            try file.read(into: buffer)
            offsets[clip.fileName] = Double(samples.count) / 16_000
            if let channel = buffer.floatChannelData?[0] {
                samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            }
        }
        return (samples, offsets)
    }
}

/// Fallback when FluidAudio isn't linked: everything is one unnamed speaker.
struct NoOpDiarizer: SpeakerDiarizing {
    func prepare() async throws {}
    func diarize(samples: [Float]) async throws -> [SpeakerTurn] { [] }
}

#if canImport(FluidAudio)
/// Offline (whole-conversation) diarization: most accurate, runs after a
/// conversation closes, ideally while charging. Models download once (~tens of MB).
actor FluidAudioDiarizer: SpeakerDiarizing {
    private var manager: OfflineDiarizerManager?

    func prepare() async throws {
        guard manager == nil else { return }
        let manager = OfflineDiarizerManager(config: OfflineDiarizerConfig())
        try await manager.prepareModels()
        self.manager = manager
    }

    func diarize(samples: [Float]) async throws -> [SpeakerTurn] {
        if manager == nil { try await prepare() }
        guard let manager, !samples.isEmpty else { return [] }
        let result = try await manager.process(audio: samples)
        return Diarization.normalize(result.segments.map {
            (id: "\($0.speakerId)",
             start: TimeInterval($0.startTimeSeconds),
             end: TimeInterval($0.endTimeSeconds))
        })
    }
}
#endif
