import ActivityKit
import AppIntents
import Foundation

/// Live Activity shown on the Lock Screen and in the Dynamic Island while listening,
/// and kept (in orange) while the user has paused.
struct ListeningActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var isListening: Bool
        /// Start of the current listening stretch (drives the timer).
        var since: Date
        /// "iPhone" or "AirPods": the mic in use right now.
        var mic: String
        /// AirPods connected, so the AirPods button can be used.
        var airPodsAvailable: Bool
        /// Set when the user tapped Pause: the card stays, in orange, and counts
        /// the paused time from here. Nil while listening or when iOS paused the mic.
        var pausedAt: Date?
    }
}

/// App-side handlers. Intents run in the app's process (Live Activity buttons);
/// the app fills these in at launch. If an intent runs elsewhere (a control in
/// the widget extension), it falls back to the shared store + a Darwin ping.
@MainActor
enum IntentBridge {
    static var setMic: (@MainActor (String) async -> Void)?
    static var setListening: (@MainActor (Bool) async -> Void)?
}

/// Switches between the iPhone mic and AirPods from the Live Activity.
struct SetMicIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Switch Microphone"
    static let isDiscoverable = false

    @Parameter(title: "Microphone") var mic: String

    init() {}
    init(mic: String) { self.mic = mic }

    @MainActor
    func perform() async throws -> some IntentResult {
        if let handler = IntentBridge.setMic {
            await handler(mic)
        } else {
            SharedStore.micChoiceRaw = mic
            SharedStore.postMicRequest()
        }
        return .result()
    }
}

/// Pause or resume listening from the Live Activity. `AudioRecordingIntent`
/// lets iOS start the microphone again while the app is in the background.
struct SetListeningIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Pause or Resume Listening"
    static let isDiscoverable = false

    @Parameter(title: "Listening") var listening: Bool

    init() {}
    init(listening: Bool) { self.listening = listening }

    @MainActor
    func perform() async throws -> some IntentResult {
        await IntentBridge.setListening?(listening)
        return .result()
    }
}
