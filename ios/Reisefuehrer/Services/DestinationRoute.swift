import Foundation
import MapKit
import SwiftUI
import os

/// Optionales Ziel: Mit Ziel plant der Fahrplan genau entlang der Route von Apple Karten (kostenlos, kein Schlüssel).
@MainActor
final class DestinationRoute: ObservableObject {
    @Published private(set) var name: String?
    @Published private(set) var isRouting = false
    @Published private(set) var errorText: String?
    private var target: MKMapItem?
    private var points: [(lat: Double, lon: Double)] = []
    private var lastIndex = 0
    private var lastReroute: Date?
    static let log = Logger(subsystem: "de.steinberger.reisefuehrer", category: "ziel")

    var isSet: Bool { target != nil }

    func set(_ item: MKMapItem, from lat: Double?, _ lon: Double?) async {
        target = item
        name = item.name
        errorText = nil
        await route(fromLat: lat, lon)
    }

    func clear() {
        target = nil; name = nil; points = []; lastIndex = 0; errorText = nil
    }

    private func route(fromLat lat: Double?, _ lon: Double?) async {
        guard let target else { return }
        isRouting = true
        defer { isRouting = false }
        lastReroute = .now
        let req = MKDirections.Request()
        if let lat, let lon {
            req.source = MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: lat, longitude: lon)))
        } else {
            req.source = .forCurrentLocation()
        }
        req.destination = target
        req.transportType = .automobile
        do {
            let r = try await MKDirections(request: req).calculate()
            guard let route = r.routes.first else { errorText = "Keine Route gefunden."; return }
            let poly = route.polyline
            var coords = [CLLocationCoordinate2D](repeating: .init(), count: poly.pointCount)
            poly.getCoordinates(&coords, range: NSRange(location: 0, length: poly.pointCount))
            points = coords.map { ($0.latitude, $0.longitude) }
            lastIndex = 0
            Self.log.notice("ROUTE: \(Int(route.distance / 1000), privacy: .public) km, \(coords.count, privacy: .public) Punkte")
        } catch {
            errorText = "Route nicht berechnet: \(error.localizedDescription)"
        }
    }

    /// Rest der Route ab der aktuellen Position (bis `horizon` Meter), nil = kein Ziel oder gerade neben der Route.
    func remaining(from fix: Fix, horizon: Double) -> RoutePath? {
        guard target != nil, points.count >= 2 else { return nil }
        if let last = points.last, Geo.distance(fix.lat, fix.lon, last.lat, last.lon) < 300 {
            Self.log.notice("ZIEL ERREICHT")
            clear(); return nil
        }
        // Nächsten Routenpunkt suchen, ab dem letzten Treffer etwas zurück und weit voraus.
        var best = (i: -1, d: Double.infinity)
        let lo = max(0, lastIndex - 20), hi = min(points.count - 1, lastIndex + 3_000)
        for i in lo..<hi {
            let d = Geo.distanceToSegment(pLat: fix.lat, pLon: fix.lon, aLat: points[i].lat, aLon: points[i].lon,
                                          bLat: points[i + 1].lat, bLon: points[i + 1].lon)
            if d < best.d { best = (i, d) }
        }
        guard best.i >= 0, best.d <= 150 else {
            // Neben der Route: höchstens jede Minute neu berechnen.
            if !isRouting, (lastReroute.map { Date.now.timeIntervalSince($0) > 60 } ?? true) {
                Task { await route(fromLat: fix.lat, fix.lon) }
            }
            return nil
        }
        lastIndex = best.i
        var out: [(lat: Double, lon: Double)] = [(fix.lat, fix.lon)]
        var dist = 0.0
        var prev = (lat: fix.lat, lon: fix.lon)
        for p in points[(best.i + 1)...] {
            out.append(p)
            dist += Geo.distance(prev.lat, prev.lon, p.lat, p.lon)
            prev = p
            if dist >= horizon { break }
        }
        return RoutePath(probability: 1, points: out)
    }
}

/// Ziel suchen (Apple Karten), freiwillig vor oder während der Fahrt.
struct DestinationSearchView: View {
    @EnvironmentObject var trip: TripController
    @Environment(\.dismiss) private var dismiss
    @StateObject private var search = DestinationCompleter()

    var body: some View {
        NavigationStack {
            List {
                if trip.destination.isSet {
                    Button(role: .destructive) { trip.destination.clear(); dismiss() } label: {
                        Label("Ziel „\(trip.destination.name ?? "")“ entfernen", systemImage: "xmark.circle")
                    }
                }
                ForEach(search.results, id: \.self) { r in
                    Button {
                        Task {
                            if let item = await search.resolve(r) { await trip.setDestination(item) }
                            dismiss()
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.title).foregroundStyle(.primary)
                            if !r.subtitle.isEmpty { Text(r.subtitle).font(.footnote).foregroundStyle(.secondary) }
                        }
                    }
                }
                Section {
                    Text("Mit Ziel plane ich die Geschichten genau entlang deiner Route. Ohne Ziel folge ich der Straße und schätze an Kreuzungen, wohin du fährst.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .searchable(text: $search.query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Ort oder Adresse")
            .navigationTitle("Wohin?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } } }
        }
    }
}

@MainActor
final class DestinationCompleter: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var query = "" { didSet { completer.queryFragment = query } }
    @Published private(set) var results: [MKLocalSearchCompletion] = []
    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let r = completer.results
        Task { @MainActor in self.results = Array(r.prefix(12)) }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {}

    func resolve(_ c: MKLocalSearchCompletion) async -> MKMapItem? {
        try? await MKLocalSearch(request: .init(completion: c)).start().mapItems.first
    }
}
