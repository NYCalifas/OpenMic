import Foundation
import OpenMicCore
#if canImport(FluidAudio)
import CoreML
import FluidAudio
#endif

/// "Who spoke when" for a whole conversation.
///
/// Apple's Speech framework has no diarization API (as of iOS 27), so OpenMic uses
/// FluidAudio (Apache-2.0): pyannote Community-1 + WeSpeaker models compiled to
/// Core ML, run on the Neural Engine, fully on device.
///
/// Privacy and law: this produces anonymous turns ("Speaker 1/2/3") per conversation.
/// It does NOT store voiceprints of other people. Recognising named people across
/// conversations would create biometric identifiers (Illinois BIPA, Texas CUBI,
/// Washington) and needs their written consent. Only the owner enrolls as "Me" (Phase 2).
enum Diarization {
    static func makeDefault() -> SpeakerDiarizing {
        #if canImport(FluidAudio)
        FluidAudioDiarizer()
        #else
        NoOpDiarizer()
        #endif
    }
}

/// Fallback when FluidAudio isn't linked: everything is one unlabeled speaker.
struct NoOpDiarizer: SpeakerDiarizing {
    func prepare() async throws {}
    func diarize(samples: [Float]) async throws -> [SpeakerTurn] { [] }
}

#if canImport(FluidAudio)
/// Offline (whole-conversation) diarization: most accurate; runs after a conversation
/// closes, ideally while charging. Models download once (tens of MB).
actor FluidAudioDiarizer: SpeakerDiarizing {
    /// FluidAudio's manager isn't Sendable. It only mutates while `prepareModels()`
    /// runs (inside this actor), so handing the prepared instance to `process` is safe.
    private struct PreparedManager: @unchecked Sendable {
        let manager: OfflineDiarizerManager
    }

    private var prepared: PreparedManager?
    /// The job running now. Actors let a second call start while the first awaits, so
    /// without this a speaker change ran voice checks and voice learning on the same
    /// FluidAudio manager at once (and loaded the models twice). Jobs now run one at a time.
    private var last: Task<Void, Never>?

    /// Runs `work` after every earlier job has finished.
    private func serially<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let previous = last
        let job = Task<T, Error> {
            await previous?.value
            return try await work()
        }
        last = Task { _ = try? await job.value }
        return try await job.value
    }

    func prepare() async throws {
        try await serially { try await self.prepareNow() }
    }

    private func prepareNow() async throws {
        guard prepared == nil else { return }
        let manager = OfflineDiarizerManager(config: OfflineDiarizerConfig())
        // Neural Engine and CPU only, no GPU. Each voice sample has a different length, and
        // on the GPU Core ML built and kept a new compute graph for every new length. Checking
        // voices after a speaker change on a long conversation piled up hundreds of graphs
        // until iOS closed the app for memory (iPhone Duo log, 2026-12-13).
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        do {
            try await manager.prepareModels(configuration: configuration)
        } catch {
            throw OpenMicError.diarizationUnavailable
        }
        prepared = PreparedManager(manager: manager)
    }

    func diarize(samples: [Float]) async throws -> [SpeakerTurn] {
        try await diarizeWithVoices(samples: samples).turns
    }

    func diarizeWithVoices(samples: [Float]) async throws -> (turns: [SpeakerTurn], voices: [String: [Float]]) {
        try await serially { try await self.diarizeNow(samples: samples) }
    }

    private func diarizeNow(samples: [Float]) async throws -> (turns: [SpeakerTurn], voices: [String: [Float]]) {
        if prepared == nil { try await prepareNow() }
        guard let prepared, !samples.isEmpty else { return ([], [:]) }
        let result: DiarizationResult
        do {
            result = try await prepared.manager.process(audio: samples)
        } catch OfflineDiarizationError.noSpeechDetected {
            // A window with no clear speech (noise, music, a long pause) is not a failure:
            // return no turns so labeling moves on to the next window instead of stopping.
            return ([], [:])
        }
        let turns = SpeakerTurns.normalize(result.segments.map {
            (id: "\($0.speakerId)", start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds))
        })
        // Average each speaker's segment embeddings (keys match `normalize`'s order).
        var sums: [String: [Float]] = [:]
        let keyFor = Dictionary(zip(result.segments.sorted { $0.startTimeSeconds < $1.startTimeSeconds }
                                        .filter { $0.endTimeSeconds > $0.startTimeSeconds }
                                        .map { "\($0.speakerId)" },
                                    turns.map(\.speakerKey)), uniquingKeysWith: { first, _ in first })
        for segment in result.segments {
            guard let key = keyFor["\(segment.speakerId)"], !segment.embedding.isEmpty else { continue }
            sums[key] = sums[key].map { zip($0, segment.embedding).map(+) } ?? segment.embedding
        }
        return (turns, sums)
    }
}
#endif
