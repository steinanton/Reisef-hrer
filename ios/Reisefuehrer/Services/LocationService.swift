import Foundation
import CoreLocation

/// Standort im Vorder- und Hintergrund. Liefert jede Messung an `onFix`.
@MainActor
final class LocationService: NSObject, ObservableObject {
    @Published private(set) var authorization: CLAuthorizationStatus
    @Published private(set) var lastLocation: CLLocation?
    @Published private(set) var isRunning = false

    var onFix: ((Fix) -> Void)?

    private let manager = CLLocationManager()
    private var backgroundSession: CLBackgroundActivitySession?

    override init() {
        authorization = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.activityType = .automotiveNavigation
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = 15
        manager.pausesLocationUpdatesAutomatically = false
    }

    func requestPermission() {
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse: manager.requestAlwaysAuthorization()
        default: break
        }
    }

    /// Einmal den Standort holen, ohne Fahrt (für Entfernungen und die Karte beim Öffnen).
    /// Löst keine Geschichten aus, weil `onFix` nur während einer Fahrt aufgerufen wird.
    func requestOnce() {
        if lastLocation == nil, let l = manager.location { lastLocation = l }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: manager.requestLocation()
        default: break
        }
    }

    func start() {
        requestPermission()
        // Hält die Standortabfrage im Hintergrund am Leben (blaue Anzeige in der Statusleiste).
        backgroundSession = CLBackgroundActivitySession()
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        isRunning = true
    }

    func stop() {
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        backgroundSession?.invalidate()
        backgroundSession = nil
        isRunning = false
    }
}

extension LocationService: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorization = status
            // Direkt nach „Beim Verwenden“ einmal nach „Immer“ fragen (iOS zeigt das nur ein einziges Mal;
            // danach hilft nur der Hinweis mit Link zu den Einstellungen auf der Startseite).
            if status == .authorizedWhenInUse, !UserDefaults.standard.bool(forKey: "askedAlwaysLocation") {
                UserDefaults.standard.set(true, forKey: "askedAlwaysLocation")
                self.manager.requestAlwaysAuthorization()
            }
            if !self.isRunning { self.requestOnce() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            for l in locations {
                self.lastLocation = l
                if self.isRunning { self.onFix?(Fix(l)) }
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        print("Standortfehler: \(error)")
    }
}
