import Foundation
import CoreLocation

/// Foreground-only location (When In Use). Background tracking is out of scope for this round
/// (Android LocationTrackingService has no iOS counterpart yet — see PARITY.md).
@MainActor
final class LocationService: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var location: CLLocation?
    @Published private(set) var authorization: CLAuthorizationStatus
    /// M8: iOS has not asked yet and the rationale (LocationRationaleView) was never shown →
    /// the map shows it first; "Continue" calls rationaleAccepted() → system prompt.
    @Published private(set) var needsRationale = false
    private static let rationaleKey = "location_rationale_shown_v1"
    var onUpdate: ((CLLocation) -> Void)?

    private let manager = CLLocationManager()

    override init() {
        authorization = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 3
        manager.activityType = .fitness
        manager.pausesLocationUpdatesAutomatically = false
    }

    var isDenied: Bool { authorization == .denied || authorization == .restricted }

    func start() {
        switch manager.authorizationStatus {
        case .notDetermined:
            if UserDefaults.standard.bool(forKey: Self.rationaleKey) {
                manager.requestWhenInUseAuthorization()
            } else {
                needsRationale = true
            }
        case .authorizedWhenInUse, .authorizedAlways: manager.startUpdatingLocation()
        default: break
        }
    }

    func rationaleAccepted() {
        UserDefaults.standard.set(true, forKey: Self.rationaleKey)
        needsRationale = false
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else {
            start()
        }
    }

    func stop() { manager.stopUpdatingLocation() }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorization = status
            if status == .authorizedWhenInUse || status == .authorizedAlways { self.manager.startUpdatingLocation() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last, last.horizontalAccuracy >= 0 else { return }
        Task { @MainActor in
            self.location = last
            self.onUpdate?(last)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
