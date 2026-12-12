import Foundation
import os

/// Lädt Straßennetz-Kacheln (OpenStreetMap, über Supabase) rund um die Fahrt, hält sie auf dem Gerät
/// und berechnet daraus die wahrscheinlichen Strecken voraus.
@MainActor
final class RoadService {
    private(set) var graph = RoadGraph()
    private var history = RouteHistory.load()
    private var loading = Set<String>()
    private var failed: [String: Date] = [:]
    private var matched: Int?
    private var lastPredict: (at: Date, edge: Int, routes: [RoutePath])?
    private let api: SupabaseAPI?
    private let dir: URL
    static let log = Logger(subsystem: "de.steinberger.reisefuehrer", category: "strasse")

    init(api: SupabaseAPI?) {
        self.api = api
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        dir = base.appending(path: "roads-v1", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var d = dir; try? d.setResourceValues(values)
    }

    func startDrive() { history.startDrive(); matched = nil; lastPredict = nil }

    /// Kacheln um dich und entlang der Fahrtrichtung bis `ahead` Meter laden (im Hintergrund).
    func ensureTiles(lat: Double, lon: Double, heading: Double?, ahead: Double) {
        var keys: [String] = []
        for dy in -1...1 { for dx in -1...1 {
            keys.append(RoadGraph.tileKey(lat + Double(dy) * 0.05, lon + Double(dx) * 0.075))
        }}
        if let h = heading {
            var m = 4_000.0
            while m <= ahead {
                let p = Geo.offset(lat, lon, bearing: h, meters: m)
                for side in [-60.0, 0, 60] {
                    let q = Geo.offset(p.lat, p.lon, bearing: h + side, meters: side == 0 ? 0 : 3_000)
                    keys.append(RoadGraph.tileKey(q.lat, q.lon))
                }
                m += 4_000
            }
        }
        for key in keys where !graph.tiles.contains(key) && !loading.contains(key) {
            if let f = failed[key], Date.now.timeIntervalSince(f) < 120 { continue }
            loading.insert(key)
            Task { await load(key) }
        }
    }

    private func load(_ key: String) async {
        defer { loading.remove(key) }
        let file = dir.appending(path: "\(key).json")
        var data = try? Data(contentsOf: file)
        if data == nil, let api {
            data = try? await api.roadTile(key)
            if let data { try? data.write(to: file) }
        }
        guard let data, let tile = try? JSONDecoder().decode(RoadGraph.Tile.self, from: data) else {
            failed[key] = .now
            Self.log.notice("KACHEL FEHLT: \(key, privacy: .public)")
            return
        }
        graph.add(tile)
        lastPredict = nil
    }

    /// Wahrscheinliche Strecken voraus; leer, wenn du gerade auf keiner bekannten Straße bist.
    func routes(for fix: Fix, heading: Double?, horizon: Double) -> [RoutePath] {
        guard !graph.isEmpty, let h = heading, fix.speed >= 2 else { return [] }
        guard let e = graph.match(lat: fix.lat, lon: fix.lon, heading: h, accuracy: max(fix.accuracy, 5), previous: matched) else {
            matched = nil
            return []
        }
        if e != matched {
            matched = e
            if history.record(graph.edgeKey(e)) { history.save() }
        }
        // Nur alle 3 s oder bei neuer Straße neu rechnen.
        if let l = lastPredict, l.edge == e, Date.now.timeIntervalSince(l.at) < 3 {
            // Startpunkt auf die aktuelle Position setzen, der Rest bleibt.
            return l.routes.map { var r = $0; r.points[0] = (fix.lat, fix.lon); return r }
        }
        let routes = graph.predict(lat: fix.lat, lon: fix.lon, edge: e, horizon: horizon) { [history] in history.count($0) }
        lastPredict = (.now, e, routes)
        return routes
    }
}
