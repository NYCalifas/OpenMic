import Foundation

/// State shared by the app and the widget extension (Control Center, Live Activity)
/// through the app group. Only small, non-sensitive values live here.
enum SharedStore {
    static let appGroup = "group.app.openmic.OpenMic"
    /// Posted (Darwin notification) when a control changes the mic outside the app.
    static let micRequestNotification = "app.openmic.micRequest"

    static var defaults: UserDefaults { UserDefaults(suiteName: appGroup) ?? .standard }

    /// The mic the user picked ("iPhone" or "AirPods").
    static var micChoiceRaw: String {
        get { defaults.string(forKey: "micChoice") ?? "iPhone" }
        set { defaults.set(newValue, forKey: "micChoice") }
    }

    static var isListening: Bool {
        get { defaults.bool(forKey: "isListening") }
        set { defaults.set(newValue, forKey: "isListening") }
    }

    static func postMicRequest() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(micRequestNotification as CFString), nil, nil, true)
    }
}
