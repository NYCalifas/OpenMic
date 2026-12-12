import AVFoundation
import os
import SoundAnalysis

import OpenMicCore

/// Apple's built-in sound classifier (SoundAnalysis, 300+ sounds, on device) scores each
/// second of a clip for speech and keyboard typing. Runs once per clip, after capture and
/// before transcription, so it costs nothing while the app just listens.
/// Audio never leaves the iPhone.
struct SoundAnalysisSpeechCheck: SpeechPresenceChecking {
    /// Labels that mean someone is talking.
    static let speechLabels: Set<String> = ["speech", "whispering", "shout", "yell", "babble",
                                            "children_shouting", "battle_cry", "singing", "laughter"]

    static func isTyping(_ label: String) -> Bool {
        label.contains("typing") || label.contains("typewriter") || label.contains("keyboard")
    }

    func check(fileURL: URL) async throws -> SpeechPresence {
        try await Task.detached(priority: .utility) {
            let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
            request.windowDuration = CMTime(seconds: 1.0, preferredTimescale: 48_000)
            request.overlapFactor = 0.5
            let observer = Collector()
            let analyzer = try SNAudioFileAnalyzer(url: fileURL)
            try analyzer.add(request, withObserver: observer)
            await analyzer.analyze()          // returns when the whole file is done
            if let error = observer.error { throw error }
            return SpeechPresence(windows: observer.windows)
        }.value
    }

    private final class Collector: NSObject, SNResultsObserving, @unchecked Sendable {
        private let lock = NSLock()
        private var collected: [SpeechPresence.Window] = []
        private var failure: Error?

        var windows: [SpeechPresence.Window] { lock.withLock { collected } }
        var error: Error? { lock.withLock { failure } }

        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            var speech = 0.0, typing = 0.0
            for item in result.classifications {
                if SoundAnalysisSpeechCheck.speechLabels.contains(item.identifier) {
                    speech = max(speech, item.confidence)
                } else if SoundAnalysisSpeechCheck.isTyping(item.identifier) {
                    typing = max(typing, item.confidence)
                }
            }
            let start = result.timeRange.start.seconds
            let window = SpeechPresence.Window(start: start, end: start + result.timeRange.duration.seconds,
                                               speech: speech, typing: typing)
            lock.withLock { collected.append(window) }
        }

        func request(_ request: SNRequest, didFailWithError error: Error) {
            lock.withLock { failure = error }
        }
    }
}
