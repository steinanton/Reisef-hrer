import Foundation
import CoreLocation

/// Ein Auslösepunkt mit allem, was zum Abspielen nötig ist (Antwort von `triggers_near`).
struct StoryTrigger: Codable, Identifiable, Hashable {
    let triggerId: UUID
    let storyId: UUID
    let storySlug: String
    let title: String
    let placeName: String
    let tags: [String]
    let lat: Double
    let lon: Double
    let radiusM: Int
    let bearingDeg: Int?
    let bearingToleranceDeg: Int
    let routeKm: Double?
    let audioHash: String
    let audioPath: String
    let durationS: Double?
    /// Wo der Ort wirklich liegt (kann vom Erzählbereich abweichen, z. B. Kehlsteinhaus, erzählt von der A8 aus).
    /// Fehlt bei älteren Server-Antworten: dann gilt der Punkt selbst.
    var placeLat: Double? = nil
    var placeLon: Double? = nil
    /// Bedeutungsstufe: "ort", "region" oder "wahrzeichen" (nil = unbekannt, wie Region behandelt).
    var significance: String? = nil
    /// Mehrere Geschichten zum selben Wahrzeichen (z. B. "obersalzberg") und ihre Reihenfolge.
    var bundle: String? = nil
    var bundleOrder: Int? = nil
    var isLandmark: Bool { significance == "wahrzeichen" }

    var id: UUID { triggerId }
    var place: (lat: Double, lon: Double) { (placeLat ?? lat, placeLon ?? lon) }
    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }

    enum CodingKeys: String, CodingKey {
        case triggerId = "trigger_id", storyId = "story_id", storySlug = "story_slug", title
        case placeName = "place_name", tags, lat, lon, radiusM = "radius_m"
        case bearingDeg = "bearing_deg", bearingToleranceDeg = "bearing_tolerance_deg"
        case routeKm = "route_km", audioHash = "audio_hash", audioPath = "audio_path", durationS = "duration_s"
        case placeLat = "place_lat", placeLon = "place_lon"
        case significance, bundle, bundleOrder = "bundle_order"
    }
}

/// Eine Standortmessung, unabhängig von CoreLocation (für Tests und die Testfahrt).
struct Fix: Equatable {
    var lat: Double
    var lon: Double
    /// Fahrtrichtung in Grad (0 = Nord), negativ = unbekannt.
    var course: Double
    /// Geschwindigkeit in m/s, negativ = unbekannt.
    var speed: Double
    var accuracy: Double
    var timestamp: Date

    init(lat: Double, lon: Double, course: Double = -1, speed: Double = -1, accuracy: Double = 10, timestamp: Date = .now) {
        self.lat = lat; self.lon = lon; self.course = course; self.speed = speed
        self.accuracy = accuracy; self.timestamp = timestamp
    }

    init(_ l: CLLocation) {
        self.init(lat: l.coordinate.latitude, lon: l.coordinate.longitude,
                  course: l.course, speed: l.speed, accuracy: l.horizontalAccuracy, timestamp: l.timestamp)
    }
}
