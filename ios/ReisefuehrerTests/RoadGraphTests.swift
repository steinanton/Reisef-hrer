import XCTest
@testable import Reisefuehrer

final class RoadGraphTests: XCTestCase {
    /// Kleines Netz: Autobahn nach Osten mit einer Ausfahrt nach Süden nach 1 km.
    ///   0 ——— 1 ——— 2 (Autobahn, Einbahn)
    ///         \\
    ///          3 (Ausfahrt) ——— 4 (Landstraße)
    private func graph() throws -> RoadGraph {
        let json = """
        {"v":1,"tile":"t","n":[[100,4783000,1240000],[101,4783000,1241330],[102,4783000,1244000],[103,4782700,1241600],[104,4781000,1241600]],
         "w":[[1,1,1,[0,1,2],"A 8"],[2,11,1,[1,3]],[3,3,0,[3,4]]]}
        """
        var g = RoadGraph()
        g.add(try JSONDecoder().decode(RoadGraph.Tile.self, from: Data(json.utf8)))
        return g
    }

    func testMatchesMotorwayInDrivingDirection() throws {
        let g = try graph()
        let e = try XCTUnwrap(g.match(lat: 47.83002, lon: 12.4050, heading: 90, accuracy: 10))
        XCTAssertEqual(g.edges[e].cls, 1)
        XCTAssertNil(g.match(lat: 47.83002, lon: 12.4050, heading: 270, accuracy: 10))   // Einbahn, Gegenrichtung
    }

    func testMotorwayMostLikelyStaysOnMotorway() throws {
        let g = try graph()
        let e = try XCTUnwrap(g.match(lat: 47.83, lon: 12.4050, heading: 90, accuracy: 10))
        let routes = g.predict(lat: 47.83, lon: 12.4050, edge: e, horizon: 5_000)
        XCTAssertEqual(routes.reduce(0) { $0 + $1.probability }, 1, accuracy: 0.001)
        let best = try XCTUnwrap(routes.max { $0.probability < $1.probability })
        XCTAssertGreaterThan(best.probability, 0.75)
        XCTAssertEqual(best.points.last!.lat, 47.83, accuracy: 0.001)   // weiter nach Osten
    }

    func testHistoryMakesUsualExitLikely() throws {
        let g = try graph()
        let e = try XCTUnwrap(g.match(lat: 47.83, lon: 12.4050, heading: 90, accuracy: 10))
        let exitKey = g.edges.first { $0.isLink }!.historyKey
        let routes = g.predict(lat: 47.83, lon: 12.4050, edge: e, horizon: 5_000) { $0 == exitKey ? 5 : 0 }
        let exitProb = routes.filter { $0.points.last!.lat < 47.825 }.reduce(0) { $0 + $1.probability }
        XCTAssertGreaterThan(exitProb, 0.2)   // ohne Gewohnheit unter 8 % (weggekürzt)
    }

    func testPassAlongPath() throws {
        let path = RoutePath(probability: 1, points: [(47.83, 12.40), (47.83, 12.44)])
        // Ort 1 km nördlich der Mitte, Reichweite 2 km.
        let mid = Geo.offset(47.83, 12.42, bearing: 0, meters: 1_000)
        let p = try XCTUnwrap(path.pass(lat: mid.lat, lon: mid.lon, r: 2_000))
        XCTAssertEqual(p.closest, 1_000, accuracy: 20)
        XCTAssertEqual(p.closestAt, path.length / 2, accuracy: 30)
        XCTAssertLessThan(p.enter, p.closestAt)
        XCTAssertGreaterThan(p.exit, p.closestAt)
        XCTAssertNil(path.pass(lat: mid.lat, lon: mid.lon, r: 500))
    }

    func testPlannerUsesRouteProbability() throws {
        let planner = StoryPlanner()
        let t = StoryTrigger(triggerId: UUID(), storyId: UUID(), storySlug: "s", title: "S", placeName: "P", tags: [],
                             lat: 47.80, lon: 12.42, radiusM: 1_500, bearingDeg: nil, bearingToleranceDeg: 70,
                             routeKm: nil, audioHash: "a", audioPath: "a.mp3", durationS: 60)
        let fix = Fix(lat: 47.83, lon: 12.40, course: 90, speed: 30)
        let east = RoutePath(probability: 0.8, points: [(47.83, 12.40), (47.83, 12.46)])
        let south = RoutePath(probability: 0.2, points: [(47.83, 12.40), (47.80, 12.42)])
        XCTAssertNil(planner.window(for: t, fix: fix, prev: nil, heading: 90, maxReach: 15_000, duration: 60, routes: [east, south]))
        let likelySouth = [RoutePath(probability: 0.3, points: east.points), RoutePath(probability: 0.7, points: south.points)]
        XCTAssertNotNil(planner.window(for: t, fix: fix, prev: nil, heading: 90, maxReach: 15_000, duration: 60, routes: likelySouth))
    }
}
