import Foundation

enum Geo {
    static let earthRadius = 6_371_000.0

    static func distance(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let dLat = (lat2 - lat1) * .pi / 180, dLon = (lon2 - lon1) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(lat1 * .pi / 180) * cos(lat2 * .pi / 180) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earthRadius * asin(min(1, sqrt(a)))
    }

    static func bearing(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let φ1 = lat1 * .pi / 180, φ2 = lat2 * .pi / 180, Δλ = (lon2 - lon1) * .pi / 180
        let y = sin(Δλ) * cos(φ2)
        let x = cos(φ1) * sin(φ2) - sin(φ1) * cos(φ2) * cos(Δλ)
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Kleinster Winkel zwischen zwei Richtungen (0…180).
    static func angleDiff(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return d > 180 ? 360 - d : d
    }

    /// Punkt in `meters` Entfernung in Richtung `bearing`.
    static func offset(_ lat: Double, _ lon: Double, bearing: Double, meters: Double) -> (lat: Double, lon: Double) {
        let δ = meters / earthRadius, θ = bearing * .pi / 180
        let φ1 = lat * .pi / 180, λ1 = lon * .pi / 180
        let φ2 = asin(sin(φ1) * cos(δ) + cos(φ1) * sin(δ) * cos(θ))
        let λ2 = λ1 + atan2(sin(θ) * sin(δ) * cos(φ1), cos(δ) - sin(φ1) * sin(φ2))
        return (φ2 * 180 / .pi, λ2 * 180 / .pi)
    }

    /// Abstand eines Punkts P von der Strecke A–B (lokal eben gerechnet, gut für < 50 km).
    static func distanceToSegment(pLat: Double, pLon: Double,
                                  aLat: Double, aLon: Double, bLat: Double, bLon: Double) -> Double {
        let k = cos(pLat * .pi / 180) * .pi / 180 * earthRadius
        let m = .pi / 180 * earthRadius
        let ax = (aLon - pLon) * k, ay = (aLat - pLat) * m
        let bx = (bLon - pLon) * k, by = (bLat - pLat) * m
        let dx = bx - ax, dy = by - ay
        let len2 = dx * dx + dy * dy
        var t = len2 > 0 ? -(ax * dx + ay * dy) / len2 : 0
        t = max(0, min(1, t))
        let cx = ax + t * dx, cy = ay + t * dy
        return sqrt(cx * cx + cy * cy)
    }
}
