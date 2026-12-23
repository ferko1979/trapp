import Foundation
import CoreLocation

/// Location with the "When In Use" permission. Updates stop in the background, except while a placing /
/// disarming countdown runs (PT3, `setBackground`) — then iOS shows its blue location indicator.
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

    /// PT3: keeps the app running with a locked screen. Must be switched on while the app is on the screen
    /// (that is enough with "When In Use"; "Always" is never requested). iOS may suspend an app that
    /// filters the updates by distance, so the filter is off meanwhile; GameViewModel has its own 5.5 m one.
    func setBackground(_ on: Bool) {
        manager.allowsBackgroundLocationUpdates = on
        manager.showsBackgroundLocationIndicator = on
        manager.distanceFilter = on ? kCLDistanceFilterNone : 3
    }

    var isAuthorized: Bool { authorization == .authorizedWhenInUse || authorization == .authorizedAlways }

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
