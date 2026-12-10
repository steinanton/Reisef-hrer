import XCTest
@testable import Reisefuehrer

final class InterestProfileTests: XCTestCase {
    private func story(_ tags: [String]) -> StoryTrigger {
        StoryTrigger(triggerId: UUID(), storyId: UUID(), storySlug: "s", title: "S", placeName: "P", tags: tags,
                     lat: 47.8, lon: 12.0, radiusM: 250, bearingDeg: nil, bearingToleranceDeg: 70,
                     routeKm: nil, audioHash: String(repeating: "c", count: 64), audioPath: "c.mp3", durationS: nil)
    }

    func testDisabledTopicBlocksStory() {
        var p = InterestProfile()
        p.disabled = ["katastrophe"]
        XCTAssertFalse(p.allows(story(["katastrophe"])))
        XCTAssertTrue(p.allows(story(["katastrophe", "geschichte"])))
        XCTAssertTrue(p.allows(story([])))
    }

    func testVoteLearnsAndChangingVoteUndoes() {
        var p = InterestProfile()
        let s = story(["technik"])
        p.record(vote: 1, for: s)
        XCTAssertEqual(p.weights["technik"], 1)
        p.record(vote: -1, for: s)
        XCTAssertEqual(p.weights["technik"], -1)
        XCTAssertFalse(p.allows(s), "abgelehnte Geschichte wird nicht mehr automatisch gespielt")
    }

    func testWeightsAreClamped() {
        var p = InterestProfile()
        for _ in 0..<6 { p.record(vote: 1, for: story(["sport"])) }
        XCTAssertEqual(p.weights["sport"], 3)
        XCTAssertGreaterThan(p.affinity(story(["sport"])), p.affinity(story(["kultur"])))
    }
}
