import AppIntents
import Foundation

/// Control Center toggle: on = AirPods, off = iPhone.
struct SetMicControlIntent: SetValueIntent {
    static let title: LocalizedStringResource = "OpenMic Microphone"
    static let isDiscoverable = false

    @Parameter(title: "Use AirPods") var value: Bool

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        let mic = value ? "AirPods" : "iPhone"
        if let handler = IntentBridge.setMic {
            await handler(mic)
        } else {
            SharedStore.micChoiceRaw = mic
            SharedStore.postMicRequest()       // the listening app applies it
        }
        return .result()
    }
}
