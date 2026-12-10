import Foundation

/// Testfahrt am Schreibtisch: fährt die Auslösepunkte der Reihe nach ab.
/// Während eine Geschichte läuft, „steht“ das Auto, damit nichts verloren geht.
@MainActor
final class SimulatedDrive {
    private var path: [(lat: Double, lon: Double)] = []
    private var segment = 0
    private var along = 0.0
    private var timer: Timer?

    /// Simulierte Geschwindigkeit in m/s und Zeitraffer-Faktor.
    var speed = 33.0      // ~120 km/h
    var timeFactor = 15.0
    var isPaused: () -> Bool = { false }
    var onFix: ((Fix) -> Void)?

    private(set) var isRunning = false

    /// Baut eine Strecke: je Auslösepunkt 600 m davor, der Punkt selbst, 300 m danach.
    func start(triggers: [StoryTrigger]) {
        // Geschichten aus der Pipeline haben keinen Streckenkilometer: dann Luftlinie ab München.
        func km(_ t: StoryTrigger) -> Double { t.routeKm ?? Geo.distance(48.0888, 11.6164, t.lat, t.lon) / 1000 }
        let ordered = triggers.sorted { km($0) < km($1) }
        path = ordered.flatMap { t -> [(lat: Double, lon: Double)] in
            let b = Double(t.bearingDeg ?? 90)
            return [Geo.offset(t.lat, t.lon, bearing: b + 180, meters: 600), (t.lat, t.lon),
                    Geo.offset(t.lat, t.lon, bearing: b, meters: 300)]
        }
        guard path.count > 1 else { return }
        segment = 0; along = 0; isRunning = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick(dt: 0.5) }
        }
    }

    func stop() {
        timer?.invalidate(); timer = nil; isRunning = false
    }

    private func tick(dt: Double) {
        guard isRunning, !isPaused() else { return }
        var remaining = speed * timeFactor * dt
        while segment < path.count - 1 {
            let a = path[segment], b = path[segment + 1]
            let len = Geo.distance(a.lat, a.lon, b.lat, b.lon)
            if along + remaining < len { along += remaining; break }
            remaining -= (len - along); along = 0; segment += 1
            // An jedem Auslösepunkt einen Zwischenstand melden, damit keiner übersprungen wird.
            emit(at: path[segment], from: a)
            if isPaused() { return }
        }
        guard segment < path.count - 1 else { stop(); return }
        let a = path[segment], b = path[segment + 1]
        let len = max(Geo.distance(a.lat, a.lon, b.lat, b.lon), 0.001)
        let f = along / len
        emit(at: (a.lat + (b.lat - a.lat) * f, a.lon + (b.lon - a.lon) * f), from: a)
    }

    private func emit(at p: (lat: Double, lon: Double), from a: (lat: Double, lon: Double)) {
        let course = Geo.bearing(a.lat, a.lon, p.lat, p.lon)
        onFix?(Fix(lat: p.lat, lon: p.lon, course: course, speed: speed, accuracy: 5, timestamp: .now))
    }
}
