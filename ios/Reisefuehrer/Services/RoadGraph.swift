import Foundation

/// Eine wahrscheinliche Strecke voraus: Punkte ab der aktuellen Position und ihre Wahrscheinlichkeit.
struct RoutePath: Equatable {
    var probability: Double
    var points: [(lat: Double, lon: Double)]

    static func == (a: RoutePath, b: RoutePath) -> Bool {
        a.probability == b.probability && a.points.count == b.points.count
            && zip(a.points, b.points).allSatisfy { $0.lat == $1.lat && $0.lon == $1.lon }
    }

    /// Gerade voraus (Rückfall ohne Straßendaten).
    static func straight(from lat: Double, _ lon: Double, heading: Double, meters: Double) -> RoutePath {
        let end = Geo.offset(lat, lon, bearing: heading, meters: meters)
        return RoutePath(probability: 1, points: [(lat, lon), end])
    }

    /// Wie die Strecke an einem Ort vorbeiführt (Meter ab jetzt): wann du in Reichweite `r` kommst,
    /// wann am nächsten, wie nah, und wann du die Reichweite wieder verlässt. nil = kommt nie in Reichweite.
    func pass(lat: Double, lon: Double, r: Double) -> (enter: Double, closestAt: Double, closest: Double, exit: Double)? {
        guard points.count >= 2 else { return nil }
        // Lokal eben rechnen, Ursprung im Ort.
        let k = cos(lat * .pi / 180) * .pi / 180 * Geo.earthRadius, m = .pi / 180 * Geo.earthRadius
        func xy(_ p: (lat: Double, lon: Double)) -> (Double, Double) { ((p.lon - lon) * k, (p.lat - lat) * m) }
        var s = 0.0
        var enter: Double?, exit: Double?
        var best = (at: 0.0, d: Double.infinity)
        var (ax, ay) = xy(points[0])
        if hypot(ax, ay) <= r { enter = 0 }
        for i in 1..<points.count {
            let (bx, by) = xy(points[i])
            let dx = bx - ax, dy = by - ay
            let len = hypot(dx, dy)
            if len > 0 {
                var t = -(ax * dx + ay * dy) / (len * len)
                t = max(0, min(1, t))
                let d = hypot(ax + t * dx, ay + t * dy)
                if d < best.d { best = (s + t * len, d) }
                // Schnittpunkte mit dem Kreis: |A + t·D| = r
                let a = len * len, b = 2 * (ax * dx + ay * dy), c = ax * ax + ay * ay - r * r
                let disc = b * b - 4 * a * c
                if disc >= 0 {
                    let sq = sqrt(disc)
                    let t1 = (-b - sq) / (2 * a), t2 = (-b + sq) / (2 * a)
                    if enter == nil, t1 >= 0, t1 <= 1 { enter = s + t1 * len }
                    if enter != nil, exit == nil, t2 >= 0, t2 <= 1, s + t2 * len > (enter ?? 0) { exit = s + t2 * len }
                }
                s += len
            }
            (ax, ay) = (bx, by)
        }
        guard let e = enter, best.d <= r else { return nil }
        return (e, best.at, best.d, exit ?? s)
    }

    var length: Double {
        zip(points, points.dropFirst()).reduce(0) { $0 + Geo.distance($1.0.lat, $1.0.lon, $1.1.lat, $1.1.lon) }
    }
}

/// Straßennetz aus OpenStreetMap-Kacheln (Edge Function „roads“): Straße erkennen und der Straße voraus folgen,
/// an Kreuzungen mit Wahrscheinlichkeiten. Reine Logik, damit sie sich testen lässt.
struct RoadGraph {
    struct Edge {
        let from: Int, to: Int
        /// 1 Autobahn … 6 kleine Straße.
        let cls: Int
        let isLink: Bool
        let wayId: Int64
        let forward: Bool
        let ref: String?
        let length: Double
        let bearing: Double
        var historyKey: String { "\(wayId)\(forward ? "+" : "-")" }
    }

    private(set) var lat: [Double] = []
    private(set) var lon: [Double] = []
    private(set) var out: [[Int]] = []
    private(set) var edges: [Edge] = []
    private var nodeIndex: [Int64: Int] = [:]
    private var ways = Set<Int64>()
    private var buckets: [Int64: [Int]] = [:]
    private(set) var tiles = Set<String>()

    var isEmpty: Bool { edges.isEmpty }

    static func tileKey(_ lat: Double, _ lon: Double) -> String {
        "\(Int((lat / 0.05).rounded(.down)))_\(Int((lon / 0.075).rounded(.down)))"
    }

    struct Tile: Decodable {
        struct Way: Decodable {
            let id: Int64, cls: Int, oneway: Int, nodes: [Int], ref: String?
            init(from decoder: Decoder) throws {
                var c = try decoder.unkeyedContainer()
                id = try c.decode(Int64.self); cls = try c.decode(Int.self); oneway = try c.decode(Int.self)
                nodes = try c.decode([Int].self)
                ref = c.isAtEnd ? nil : try c.decodeIfPresent(String.self)
            }
        }
        let tile: String
        let n: [[Int64]]
        let w: [Way]
    }

    mutating func add(_ t: Tile) {
        guard tiles.insert(t.tile).inserted else { return }
        var local: [Int] = []
        local.reserveCapacity(t.n.count)
        for row in t.n where row.count >= 3 {
            if let i = nodeIndex[row[0]] { local.append(i); continue }
            let i = lat.count
            nodeIndex[row[0]] = i
            lat.append(Double(row[1]) / 1e5); lon.append(Double(row[2]) / 1e5); out.append([])
            local.append(i)
        }
        for w in t.w where ways.insert(w.id).inserted {
            let cls = w.cls % 10, link = w.cls >= 10
            let ids = w.nodes.compactMap { $0 < local.count ? local[$0] : nil }
            for (a, b) in zip(ids, ids.dropFirst()) where a != b {
                if w.oneway >= 0 { addEdge(a, b, cls: cls, link: link, way: w.id, forward: true, ref: w.ref) }
                if w.oneway <= 0 { addEdge(b, a, cls: cls, link: link, way: w.id, forward: false, ref: w.ref) }
            }
        }
    }

    private static func bucket(_ lat: Double, _ lon: Double) -> Int64 {
        Int64((lat / 0.005).rounded(.down)) * 1_000_000 + Int64((lon / 0.007).rounded(.down))
    }

    private mutating func addEdge(_ a: Int, _ b: Int, cls: Int, link: Bool, way: Int64, forward: Bool, ref: String?) {
        let len = Geo.distance(lat[a], lon[a], lat[b], lon[b])
        let e = Edge(from: a, to: b, cls: cls, isLink: link, wayId: way, forward: forward, ref: ref,
                     length: len, bearing: Geo.bearing(lat[a], lon[a], lat[b], lon[b]))
        let id = edges.count
        edges.append(e)
        out[a].append(id)
        // Im Raster eintragen, lange Stücke alle 300 m.
        let steps = max(1, Int(len / 300))
        var seen = Set<Int64>()
        for s in 0...steps {
            let f = Double(s) / Double(steps)
            let key = Self.bucket(lat[a] + (lat[b] - lat[a]) * f, lon[a] + (lon[b] - lon[a]) * f)
            if seen.insert(key).inserted { buckets[key, default: []].append(id) }
        }
    }

    /// Auf welcher Straße (Kante, in Fahrtrichtung) bist du gerade? `previous`: die Kante beim letzten Mal.
    func match(lat p: Double, lon q: Double, heading: Double?, accuracy: Double, previous: Int? = nil) -> Int? {
        let maxDist = max(25, min(accuracy, 60) * 1.5)
        let b = Self.bucket(p, q)
        var best: (id: Int, cost: Double)?
        for dy in -1...1 { for dx in -1...1 {
            for id in buckets[b + Int64(dy) * 1_000_000 + Int64(dx)] ?? [] {
                let e = edges[id]
                let d = Geo.distanceToSegment(pLat: p, pLon: q, aLat: lat[e.from], aLon: lon[e.from], bLat: lat[e.to], bLon: lon[e.to])
                guard d <= maxDist else { continue }
                var cost = d
                if let h = heading {
                    let ang = Geo.angleDiff(h, e.bearing)
                    guard ang <= 60 else { continue }
                    cost += ang * 0.8
                }
                if let prev = previous, prev < edges.count {
                    let pe = edges[prev]
                    if prev == id || pe.wayId == e.wayId || pe.to == e.from { cost -= 12 }
                }
                if best == nil || cost < best!.cost { best = (id, cost) }
            }
        }}
        return best?.id
    }

    /// Wahrscheinlichkeitsbaum der Strecke voraus, ab Position (p, q) auf Kante `edge`.
    /// An Kreuzungen: gleiche Straße und Straßenart wahrscheinlicher, Abfahrten von der Autobahn selten,
    /// geradeaus wahrscheinlicher als abbiegen, und wo du schon oft langgefahren bist, wahrscheinlicher.
    /// Äste unter `minProbability` fallen weg; endet das Netz (Kachel fehlt), geht es gerade weiter.
    func predict(lat p: Double, lon q: Double, edge start: Int, horizon: Double, minProbability: Double = 0.08,
                 history: (String) -> Int = { _ in 0 }) -> [RoutePath] {
        struct Branch { var edge: Int; var prob: Double; var points: [(lat: Double, lon: Double)]; var dist: Double }
        let e0 = edges[start]
        var stack = [Branch(edge: start, prob: 1, points: [(p, q), (lat[e0.to], lon[e0.to])],
                            dist: Geo.distance(p, q, lat[e0.to], lon[e0.to]))]
        var leaves: [RoutePath] = []
        var budget = 4_000
        while var b = stack.popLast() {
            budget -= 1
            let cur = edges[b.edge]
            if b.dist >= horizon || budget <= 0 {
                leaves.append(RoutePath(probability: b.prob, points: b.points)); continue
            }
            let next = out[cur.to].filter { edges[$0].to != cur.from }
            if next.isEmpty {
                // Sackgasse oder Ende der geladenen Daten: gerade weiter.
                let end = Geo.offset(lat[cur.to], lon[cur.to], bearing: cur.bearing, meters: horizon - b.dist)
                b.points.append(end)
                leaves.append(RoutePath(probability: b.prob, points: b.points)); continue
            }
            if next.count == 1 {
                let n = edges[next[0]]
                b.edge = next[0]; b.points.append((lat[n.to], lon[n.to])); b.dist += n.length
                stack.append(b); continue
            }
            let weights = next.map { weight(from: cur, to: edges[$0], history: history) }
            let sum = weights.reduce(0, +)
            for (id, w) in zip(next, weights) {
                let prob = b.prob * w / sum
                guard prob >= minProbability else { continue }
                let n = edges[id]
                stack.append(Branch(edge: id, prob: prob, points: b.points + [(lat[n.to], lon[n.to])], dist: b.dist + n.length))
            }
        }
        // Weggefallene Äste: Rest anteilig auf die übrigen verteilen.
        let total = leaves.reduce(0) { $0 + $1.probability }
        return total > 0 ? leaves.map { var l = $0; l.probability /= total; return l } : leaves
    }

    func weight(from cur: Edge, to n: Edge, history: (String) -> Int) -> Double {
        let turn = Geo.angleDiff(cur.bearing, n.bearing)
        var w = turn < 30 ? 1.0 : turn < 60 ? 0.6 : turn < 120 ? 0.3 : 0.05
        if n.wayId == cur.wayId || (n.ref != nil && n.ref == cur.ref) { w *= 2 }
        if !cur.isLink {
            if n.isLink {
                w *= cur.cls <= 2 ? 0.12 : 0.3          // Autobahn: die meisten fahren an der Ausfahrt vorbei
            } else if n.cls == cur.cls {
                w *= 1
            } else if n.cls < cur.cls {
                w *= 0.7                                // auf eine größere Straße
            } else {
                w *= max(0.1, 0.45 - 0.1 * Double(n.cls - cur.cls - 1))   // auf eine kleinere Straße
            }
        }
        let h = min(history(n.historyKey), 5)
        if h > 0 { w *= 1 + 1.5 * Double(h) }
        return w
    }

    func edgeKey(_ id: Int) -> String { edges[id].historyKey }
}

/// Wo du schon langgefahren bist (Straße + Richtung, je Fahrt einmal gezählt), nur auf dem iPhone.
struct RouteHistory: Codable {
    var counts: [String: Int] = [:]
    var thisDrive: Set<String> = []

    mutating func startDrive() { thisDrive = [] }
    mutating func record(_ key: String) -> Bool {
        guard thisDrive.insert(key).inserted else { return false }
        counts[key, default: 0] += 1
        if counts.count > 50_000 { counts = counts.filter { $0.value > 1 } }
        return true
    }
    func count(_ key: String) -> Int { counts[key] ?? 0 }

    private static let key = "routeHistory"
    static func load() -> RouteHistory {
        guard let d = UserDefaults.standard.data(forKey: key),
              let h = try? JSONDecoder().decode(RouteHistory.self, from: d) else { return RouteHistory() }
        return h
    }
    func save() { if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) } }
}
