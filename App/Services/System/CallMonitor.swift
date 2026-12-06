import CallKit

/// Tells a phone or FaceTime call apart from another app taking the mic, for gap labels.
@MainActor
final class CallMonitor {
    private let observer = CXCallObserver()
    var isOnCall: Bool { observer.calls.contains { !$0.hasEnded } }
}
