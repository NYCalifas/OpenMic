import AVFoundation
import Observation

/// Whether headphones with a mic (AirPods) are connected, for the mic switch.
@MainActor
@Observable
final class AudioRouteMonitor {
    private(set) var headsetConnected = false
    private(set) var headsetName: String?
    @ObservationIgnored var onChange: (@MainActor () -> Void)?
    @ObservationIgnored private var observer: NSObjectProtocol?

    init() {
        refresh()
        observer = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
                self?.onChange?()
            }
        }
    }

    func refresh() {
        let bluetooth: Set<AVAudioSession.Port> = [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE]
        let session = AVAudioSession.sharedInstance()
        let port = session.currentRoute.outputs.first { bluetooth.contains($0.portType) }
            ?? session.availableInputs?.first { bluetooth.contains($0.portType) }
        headsetConnected = port != nil
        headsetName = port?.portName
    }
}
