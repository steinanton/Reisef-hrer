import Foundation

/// Entscheidet, welche Geschichten bei einer neuen Standortmessung starten.
/// Reine Logik ohne iOS-Abhängigkeiten, damit sie sich testen lässt.
struct TriggerEngine {
    /// Wie lange eine gespielte Geschichte gesperrt bleibt (Rückfahrt am selben Tag soll nicht alles wiederholen).
    var cooldown: TimeInterval = 6 * 3600
    /// Unter dieser Geschwindigkeit (m/s) gilt die Fahrtrichtung als unzuverlässig.
    var minSpeedForCourse: Double = 3
    /// Größte berücksichtigte GPS-Ungenauigkeit in Metern.
    var maxAccuracyBonus: Double = 100
    /// Kreis-Auslöser (ohne Fahrtrichtung, Punkt = Ort): erst erzählen, wenn der Ort nah vor dir liegt
    /// oder schräg seitlich, damit die Ansage „rechts/links“ stimmt; nie, wenn er schon hinter dir ist.
    var circleNear: Double = 1_500
    var circleMinAngle: Double = 40
    var circleMaxAngle: Double = 115

    private(set) var lastFix: Fix?
    /// Wirklich gehört (gespeichert, 6 h Sperre).
    private(set) var played: [UUID: Date] = [:]   // storyId -> Zeitpunkt
    /// In dieser Fahrt schon ausgelöst, aber (noch) nicht gehört: nicht erneut auslösen,
    /// aber auch nicht als gehört zählen.
    private(set) var fired: [UUID: Date] = [:]

    init(played: [UUID: Date] = [:]) { self.played = played }

    mutating func markPlayed(_ storyId: UUID, at date: Date = .now) { played[storyId] = date }
    mutating func resetPlayed() { played = [:]; fired = [:] }
    /// Ausgelöste, aber nicht gehörte Geschichte wieder freigeben.
    mutating func release(_ storyId: UUID) { fired[storyId] = nil }

    func isCoolingDown(_ storyId: UUID, now: Date) -> Bool {
        if let f = fired[storyId], now.timeIntervalSince(f) < cooldown { return true }
        // Gehörte Geschichten kommen nie wieder automatisch (Antons Entscheidung 12.12.); nochmal hören geht im Reiter „Gehört“.
        return played[storyId] != nil
    }

    /// Liefert neu ausgelöste Trigger in Fahrreihenfolge.
    mutating func update(with fix: Fix, triggers: [StoryTrigger]) -> [StoryTrigger] {
        defer { lastFix = fix }
        guard fix.accuracy >= 0, fix.accuracy < 200 else { return [] }
        let prev = lastFix.flatMap { p -> Fix? in
            // Nur verbinden, wenn die Lücke plausibel ist (kein Sprung über 5 km oder 5 min).
            let gap = Geo.distance(p.lat, p.lon, fix.lat, fix.lon)
            return (gap < 5_000 && fix.timestamp.timeIntervalSince(p.timestamp) < 300) ? p : nil
        }
        let heading = effectiveCourse(fix: fix, prev: prev)

        var hits: [(StoryTrigger, Double)] = []
        for t in triggers where !isCoolingDown(t.storyId, now: fix.timestamp) {
            // Autobahn: große Kreise voll nutzen; Landstraße und Ort: eher das Nahe erzählen.
            let maxReach: Double = fix.speed >= 25 ? 15_000 : fix.speed >= 14 ? 5_000 : 3_000
            let reach = min(Double(t.radiusM), maxReach) + min(fix.accuracy, maxAccuracyBonus)
            let d: Double
            if let p = prev {
                d = Geo.distanceToSegment(pLat: t.lat, pLon: t.lon, aLat: p.lat, aLon: p.lon, bLat: fix.lat, bLon: fix.lon)
            } else {
                d = Geo.distance(fix.lat, fix.lon, t.lat, t.lon)
            }
            guard d <= reach else { continue }
            if let b = t.bearingDeg {
                guard let h = heading, Geo.angleDiff(h, Double(b)) <= Double(t.bearingToleranceDeg) else { continue }
            } else if let h = heading {
                // Wo liegt der Ort, von hier aus gesehen?
                let rel = Geo.angleDiff(h, Geo.bearing(fix.lat, fix.lon, t.lat, t.lon))
                let here = Geo.distance(fix.lat, fix.lon, t.lat, t.lon)
                guard rel <= circleMaxAngle, here <= circleNear || rel >= circleMinAngle else { continue }
            }
            hits.append((t, t.routeKm ?? d))
        }
        let result = hits.sorted { $0.1 < $1.1 }.map(\.0)
        // Je Geschichte nur einmal, auch wenn sie mehrere Trigger hat.
        var seen = Set<UUID>()
        let unique = result.filter { seen.insert($0.storyId).inserted }
        for t in unique { fired[t.storyId] = fix.timestamp }
        return unique
    }

    /// Kann diese Geschichte von hier aus überhaupt noch auslösen? (Für die Anzeige „Nächste Geschichte“:
    /// gesperrt, falsche Fahrtrichtung oder schon hinter dir zählt nicht.)
    func canStillFire(_ t: StoryTrigger, lat: Double, lon: Double, heading: Double?, now: Date) -> Bool {
        if isCoolingDown(t.storyId, now: now) { return false }
        guard let h = heading else { return true }
        let d = Geo.distance(lat, lon, t.lat, t.lon)
        let rel = Geo.angleDiff(h, Geo.bearing(lat, lon, t.lat, t.lon))
        if let b = t.bearingDeg {
            guard Geo.angleDiff(h, Double(b)) <= Double(t.bearingToleranceDeg) else { return false }
            return d <= Double(t.radiusM) || rel <= 80
        }
        // Außerhalb des Kreises zählt nur, worauf du zufährst; seitlich oder hinten entfernst du dich.
        if d > Double(t.radiusM) { return rel <= 80 }
        return d < 150 || rel <= circleMaxAngle
    }

    private func effectiveCourse(fix: Fix, prev: Fix?) -> Double? {
        if fix.course >= 0, fix.speed >= minSpeedForCourse { return fix.course }
        if let p = prev, Geo.distance(p.lat, p.lon, fix.lat, fix.lon) > 30 {
            return Geo.bearing(p.lat, p.lon, fix.lat, fix.lon)
        }
        return nil
    }
}
