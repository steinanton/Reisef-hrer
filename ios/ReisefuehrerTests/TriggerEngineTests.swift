import XCTest
@testable import Reisefuehrer

final class TriggerEngineTests: XCTestCase {
    private func trigger(lat: Double = 47.83, lon: Double = 12.40, bearing: Int? = 90, km: Double = 1) -> StoryTrigger {
        StoryTrigger(triggerId: UUID(), storyId: UUID(), storySlug: "t", title: "T", placeName: "P", tags: [],
                     lat: lat, lon: lon, radiusM: 250, bearingDeg: bearing, bearingToleranceDeg: 70,
                     routeKm: km, audioHash: String(repeating: "a", count: 64), audioPath: "a.mp3", durationS: nil)
    }

    func testFiresWhenPassingInRightDirection() {
        var e = TriggerEngine()
        let t = trigger()
        let before = Geo.offset(t.lat, t.lon, bearing: 270, meters: 100)
        XCTAssertEqual(e.update(with: Fix(lat: before.lat, lon: before.lon, course: 90, speed: 30), triggers: [t]).count, 1)
    }

    func testIgnoresOppositeDirection() {
        var e = TriggerEngine()
        let t = trigger()
        XCTAssertTrue(e.update(with: Fix(lat: t.lat, lon: t.lon, course: 270, speed: 30), triggers: [t]).isEmpty)
    }

    func testFiresOnlyOnce() {
        var e = TriggerEngine()
        let t = trigger()
        _ = e.update(with: Fix(lat: t.lat, lon: t.lon, course: 90, speed: 30), triggers: [t])
        XCTAssertTrue(e.update(with: Fix(lat: t.lat, lon: t.lon, course: 90, speed: 30), triggers: [t]).isEmpty)
    }

    func testFiredIsNotHeard() {
        // Ausgelöst heißt nicht gehört: erst markPlayed zählt, release gibt wieder frei.
        var e = TriggerEngine()
        let t = trigger()
        let fix = Fix(lat: t.lat, lon: t.lon, course: 90, speed: 30)
        XCTAssertEqual(e.update(with: fix, triggers: [t]).count, 1)
        XCTAssertNil(e.played[t.storyId])
        e.release(t.storyId)
        XCTAssertEqual(e.update(with: fix, triggers: [t]).count, 1)
        e.markPlayed(t.storyId)
        e.release(t.storyId)
        XCTAssertTrue(e.update(with: fix, triggers: [t]).isEmpty)
    }

    func testCatchesTriggerBetweenSparseFixes() {
        // Zwei Messungen 1,5 km auseinander, der Punkt liegt dazwischen.
        var e = TriggerEngine()
        let t = trigger()
        let a = Geo.offset(t.lat, t.lon, bearing: 270, meters: 800)
        let b = Geo.offset(t.lat, t.lon, bearing: 90, meters: 700)
        let now = Date()
        XCTAssertTrue(e.update(with: Fix(lat: a.lat, lon: a.lon, course: 90, speed: 33, timestamp: now), triggers: [t]).isEmpty)
        XCTAssertEqual(e.update(with: Fix(lat: b.lat, lon: b.lon, course: 90, speed: 33, timestamp: now + 45), triggers: [t]).count, 1)
    }

    func testOrdersByRoute() {
        var e = TriggerEngine()
        let t1 = trigger(km: 2), t2 = trigger(km: 1)
        let fired = e.update(with: Fix(lat: t1.lat, lon: t1.lon, course: 90, speed: 30), triggers: [t1, t2])
        XCTAssertEqual(fired.map(\.routeKm), [1, 2])
    }

    func testDecodesServerResponse() throws {
        let json = """
        [{"trigger_id":"\(UUID())","story_id":"\(UUID())","story_slug":"a8-spuk","title":"Spuk","place_name":"Rosenheim",
          "tags":["kriminalfaelle-raetsel"],"lat":47.8,"lon":12.1,"radius_m":250,"bearing_deg":98,
          "bearing_tolerance_deg":70,"route_km":58.49,"audio_hash":"\(String(repeating: "b", count: 64))",
          "audio_path":"x.mp3","duration_s":null}]
        """
        let list = try JSONDecoder().decode([StoryTrigger].self, from: Data(json.utf8))
        XCTAssertEqual(list.first?.bearingDeg, 98)
    }
}
