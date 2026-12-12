import XCTest
@testable import Reisefuehrer

final class StoryPlannerTests: XCTestCase {
    private let planner = StoryPlanner()

    private func story(lat: Double = 47.83, lon: Double = 12.40, radius: Int = 4_000, bearing: Int? = nil,
                       duration: Double? = 90) -> StoryTrigger {
        StoryTrigger(triggerId: UUID(), storyId: UUID(), storySlug: "s", title: "S", placeName: "P", tags: [],
                     lat: lat, lon: lon, radiusM: radius, bearingDeg: bearing, bearingToleranceDeg: 70,
                     routeKm: nil, audioHash: "a", audioPath: "a.mp3", durationS: duration)
    }

    /// Ort direkt an der Straße, 5 km voraus, 120 km/h: Start so, dass der Ort im ersten Drittel kommt.
    func testIdealStartPutsPlaceInFirstThird() throws {
        let t = story()
        let p = Geo.offset(t.lat, t.lon, bearing: 270, meters: 5_000)
        let w = try XCTUnwrap(planner.window(for: t, fix: Fix(lat: p.lat, lon: p.lon, course: 90, speed: 33),
                                             prev: nil, heading: 90, maxReach: 15_000, duration: 90))
        XCTAssertEqual(w.ideal, 5_000 / 33 - 30, accuracy: 2)
        XCTAssertGreaterThan(w.ideal, w.earliest)
        XCTAssertEqual(w.latest, 5_000 / 33 + 20, accuracy: 2)
    }

    /// Ort schon 2 km hinter dir: kein Fenster mehr.
    func testPassedPlaceHasNoWindow() {
        let t = story()
        let p = Geo.offset(t.lat, t.lon, bearing: 90, meters: 2_000)
        XCTAssertNil(planner.window(for: t, fix: Fix(lat: p.lat, lon: p.lon, course: 90, speed: 33),
                                    prev: nil, heading: 90, maxReach: 15_000, duration: 90))
    }

    /// Ort 8 km seitlich, Reichweite 4 km: du kommst nicht nah genug.
    func testTooFarSidewaysHasNoWindow() {
        let t = story()
        let p = Geo.offset(t.lat, t.lon, bearing: 180, meters: 8_000)
        XCTAssertNil(planner.window(for: t, fix: Fix(lat: p.lat, lon: p.lon, course: 90, speed: 33),
                                    prev: nil, heading: 90, maxReach: 15_000, duration: 90))
    }

    /// Fester Punkt mit Fahrtrichtung: Gegenrichtung nie, richtige Richtung beim Erreichen.
    func testDirectionalStoryKeepsItsPoint() throws {
        let t = story(radius: 250, bearing: 90)
        let p = Geo.offset(t.lat, t.lon, bearing: 270, meters: 1_250)
        XCTAssertNil(planner.window(for: t, fix: Fix(lat: p.lat, lon: p.lon, course: 270, speed: 33),
                                    prev: nil, heading: 270, maxReach: 15_000, duration: 90))
        let w = try XCTUnwrap(planner.window(for: t, fix: Fix(lat: p.lat, lon: p.lon, course: 90, speed: 33),
                                             prev: nil, heading: 90, maxReach: 15_000, duration: 90, accuracyBonus: 0))
        XCTAssertEqual(w.ideal, 1_000 / 33, accuracy: 2)
    }

    /// Dichte Stadt: drei Geschichten wollen gleichzeitig, Pause 3 min. Die beste kommt, nicht die erste.
    func testPlanPrefersBestAndKeepsGap() {
        func w(_ value: Double, ideal: Double, latest: Double) -> StoryPlanner.Window {
            StoryPlanner.Window(trigger: story(), earliest: 0, ideal: ideal, latest: latest, duration: 60, closest: 500, value: value)
        }
        let first = w(7, ideal: 0, latest: 30), best = w(9, ideal: 20, latest: 60), later = w(8, ideal: 400, latest: 500)
        let plan = planner.plan([first, best, later], busyUntil: 0, gap: 180, speed: 10)
        XCTAssertEqual(plan.map(\.trigger.storyId), [best.trigger.storyId, later.trigger.storyId])
        XCTAssertEqual(plan[0].start, 20, accuracy: 0.1)
        XCTAssertGreaterThanOrEqual(plan[1].start, 20 + 60 + 180)
    }

    /// Während der Pause startet nichts; was erst danach erreichbar ist, bleibt im Plan.
    func testBusyUntilDelaysStart() {
        let a = StoryPlanner.Window(trigger: story(), earliest: 0, ideal: 0, latest: 30, duration: 60, closest: 0, value: 8)
        let b = StoryPlanner.Window(trigger: story(), earliest: 100, ideal: 150, latest: 200, duration: 60, closest: 0, value: 7)
        let plan = planner.plan([a, b], busyUntil: 120, gap: 60, speed: 30)
        XCTAssertEqual(plan.map(\.trigger.storyId), [b.trigger.storyId])
        XCTAssertEqual(plan[0].distance, 150 * 30, accuracy: 1)
    }

    /// Wahrzeichen 18 km seitlich (Obersalzberg von der A8): mit 30 km Reichweite erzählbar, mit 15 km nicht.
    func testLandmarkFarAwayHasWindow() {
        let t = story(radius: 30_000)
        let p = Geo.offset(t.lat, t.lon, bearing: 0, meters: 18_000)
        XCTAssertNotNil(planner.window(for: t, fix: Fix(lat: p.lat, lon: p.lon, course: 90, speed: 33),
                                       prev: nil, heading: 90, maxReach: 30_000, duration: 90))
        XCTAssertNil(planner.window(for: t, fix: Fix(lat: p.lat, lon: p.lon, course: 90, speed: 33),
                                    prev: nil, heading: 90, maxReach: 15_000, duration: 90))
    }

    /// Bekannt ab der dritten Fahrt, jede Fahrt zählt je Zelle einmal.
    func testFamiliarityCountsDrives() {
        var f = RouteFamiliarity()
        let now = Date()
        for i in 0..<2 {
            f.startDrive()
            f.visit(47.85, 12.3, at: now + Double(i) * 60)
            f.visit(47.851, 12.301, at: now + Double(i) * 60 + 5)
        }
        XCTAssertFalse(f.isKnown(47.85, 12.3))
        f.visit(47.85, 12.3, at: now + 3 * 3600)   // nach zwei Stunden Pause: neue Fahrt
        XCTAssertTrue(f.isKnown(47.85, 12.3))
        XCTAssertFalse(f.isKnown(48.5, 11.0))
    }
}
