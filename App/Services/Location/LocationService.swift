import OpenMicCore
import CoreLocation
import Foundation
import MapKit
import Observation
import os

/// Where a conversation happened, captured with minimal battery cost.
///
/// Strategy (cheapest first):
/// 1. **Visit monitoring** (`startMonitoringVisits`) — iOS reports arrivals/departures
///    at places using signals it already collects. Near-zero extra power.
/// 2. **Significant-change monitoring** — cell-tower level updates (~500 m) as a fallback.
/// 3. **One-shot fix** (`requestLocation`, ~100 m accuracy) only when a conversation
///    starts and the cached location is older than 15 minutes.
///
/// No continuous GPS and no `location` background mode: the app is already alive
/// in the background through the audio mode while it listens.
///
/// Privacy: coordinates and place names stay on this iPhone (SwiftData). Off by default
/// until the user turns it on; needs "Always" permission to tag while the phone is locked.
@MainActor
@Observable
final class LocationService: NSObject {
    struct Fix: Sendable {
        let latitude: Double
        let longitude: Double
        let timestamp: Date
        var location: CLLocation { CLLocation(latitude: latitude, longitude: longitude) }
    }

    private(set) var authorization: CLAuthorizationStatus = .notDetermined
    private(set) var lastFix: Fix?
    /// Counted for the battery test.
    private(set) var fixCount = 0

    /// The Places switch (Settings › Location). Stored so views update when it changes.
    private(set) var isEnabled = UserDefaults.standard.bool(forKey: SettingsKey.locationTagging)
    var canTagInBackground: Bool { authorization == .authorizedAlways }
    var isAuthorized: Bool { authorization == .authorizedAlways || authorization == .authorizedWhenInUse }
    var isDenied: Bool { authorization == .denied || authorization == .restricted }

    /// What the user sees: iOS permission plus our own Places switch.
    var permissionLabel: String {
        switch authorization {
        case .authorizedAlways: "Always"
        case .authorizedWhenInUse: "While Using"
        case .denied, .restricted: "Off in iOS Settings"
        default: "Not asked yet"
        }
    }

    private let manager = CLLocationManager()
    private let log = Logger(subsystem: "app.openmic", category: "location")
    private var waiters: [CheckedContinuation<Fix?, Never>] = []
    private var geocodeCache: [String: String] = [:]

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.pausesLocationUpdatesAutomatically = true
        authorization = manager.authorizationStatus
        if isEnabled { startMonitoring() }
    }

    /// Re-reads the status, e.g. after the user comes back from the Settings app.
    func refreshAuthorization() { authorization = manager.authorizationStatus }

    // MARK: Permission & lifecycle

    /// iOS asks "While Using" first, then offers "Always" later on its own schedule.
    /// If permission was already given (e.g. an earlier install), iOS shows no prompt
    /// and Places simply turns on; if it was denied, the caller shows Open Settings.
    func enable() {
        UserDefaults.standard.set(true, forKey: SettingsKey.locationTagging)
        isEnabled = true
        switch authorization {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse: manager.requestAlwaysAuthorization()
        default: break
        }
        startMonitoring()
    }

    func disable() {
        UserDefaults.standard.set(false, forKey: SettingsKey.locationTagging)
        isEnabled = false
        manager.stopMonitoringVisits()
        manager.stopMonitoringSignificantLocationChanges()
    }

    private func startMonitoring() {
        guard authorization == .authorizedAlways || authorization == .authorizedWhenInUse else { return }
        manager.startMonitoringVisits()
        if authorization == .authorizedAlways { manager.startMonitoringSignificantLocationChanges() }
    }

    // MARK: Tagging

    /// Best location for a conversation starting now. Uses the cache when fresh,
    /// otherwise asks for a single ~100 m fix (times out after 10 s).
    func currentFix() async -> Fix? {
        guard isEnabled, authorization == .authorizedAlways || authorization == .authorizedWhenInUse else { return nil }
        if let lastFix, Date.now.timeIntervalSince(lastFix.timestamp) < 15 * 60 { return lastFix }

        return await withCheckedContinuation { continuation in
            waiters.append(continuation)
            if waiters.count == 1 { manager.requestLocation() }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(10))
                self.resolveWaiters(with: self.lastFix)
            }
        }
    }

    /// "Corner Café" or "123 Main St, Springfield". Cached per ~100 m cell so we don't
    /// hit MapKit's rate limit, and so the same place gets the same name.
    func placeName(for fix: Fix) async -> String? {
        let cell = String(format: "%.3f,%.3f", fix.latitude, fix.longitude)
        if let cached = geocodeCache[cell] { return cached }
        guard let request = MKReverseGeocodingRequest(location: fix.location),
              let item = (try? await request.mapItems)?.first else { return nil }
        let name = item.name ?? item.address?.shortAddress ?? item.address?.fullAddress
        if let name { geocodeCache[cell] = name }
        return name
    }

    private func record(_ location: CLLocation) {
        lastFix = Fix(latitude: location.coordinate.latitude,
                      longitude: location.coordinate.longitude,
                      timestamp: location.timestamp)
        fixCount += 1
        resolveWaiters(with: lastFix)
    }

    private func resolveWaiters(with fix: Fix?) {
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume(returning: fix) }
    }
}

extension LocationService: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorization = status
            if self.isEnabled { self.startMonitoring() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last, last.horizontalAccuracy >= 0, last.horizontalAccuracy < 1_000 else { return }
        Task { @MainActor in self.record(last) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didVisit visit: CLVisit) {
        let location = CLLocation(coordinate: visit.coordinate,
                                  altitude: 0,
                                  horizontalAccuracy: visit.horizontalAccuracy,
                                  verticalAccuracy: -1,
                                  timestamp: visit.arrivalDate == .distantPast ? .now : visit.arrivalDate)
        Task { @MainActor in self.record(location) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            self.log.debug("Location unavailable: \(error.localizedDescription)")
            self.resolveWaiters(with: self.lastFix)
        }
    }
}

extension LocationService: LocationProviding {
    func fixForConversation() async -> LocationFix? {
        await currentFix().map { LocationFix(latitude: $0.latitude, longitude: $0.longitude) }
    }

    func placeName(for fix: LocationFix) async -> String? {
        await placeName(for: Fix(latitude: fix.latitude, longitude: fix.longitude, timestamp: .now))
    }
}
