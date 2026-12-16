import XCTest
@testable import PhotoStudio

final class FaceRosterTests: XCTestCase {
    /// Someone's colours: the same for the same `who`, unlike anyone else's. `change` is how much they differ this time.
    private func colours(_ who: UInt64, change: Float = 0, _ seed: UInt64 = 99) -> FaceColours {
        func noise(_ s: UInt64) -> [Float] {
            var x = s &* 0x9E3779B97F4A7C15 | 1
            return (0..<1434).map { _ in x ^= x << 13; x ^= x >> 7; x ^= x << 17; return Float(x % 2000) / 1000 - 1 }
        }
        let v = zip(noise(who), noise(seed &+ who &* 1000)).map { $0 + change * $1 }
        let mean = v.reduce(0, +) / 1434, spread = (v.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / 1434).squareRoot()
        return FaceColours(values: v.map { ($0 - mean) / spread }, seen: [Float](repeating: 1, count: 478))
    }

    func testOnlyPointsBothViewsShowAreCompared() {
        var side = colours(1)
        for i in 0..<200 { side.seen[i] = 0; for k in 0..<3 { side.values[k * 478 + i] = 9 } }   // hidden: whatever was in front
        XCTAssertEqual(side.distance(to: colours(1)), 0, accuracy: 0.001)
        XCTAssertGreaterThan(side.distance(to: colours(2)), 0.5)
        for i in 0..<400 { side.seen[i] = 0 }
        XCTAssertEqual(side.distance(to: colours(1)), 2, "Too little of the face to tell")
    }

    func testTwoPeopleKeepTheirNumbersThroughACutThatSwapsThem() {
        var roster = FaceRoster(), held: [Int: FaceRoster.Held] = [:]
        XCTAssertEqual(roster.name([(1, colours(1)), (2, colours(2))], held: &held), [0, 1])
        XCTAssertEqual(roster.name([(1, colours(1, change: 0.2)), (2, colours(2, change: 0.2))], held: &held), [0, 1])
        // A cut: new tracks, the other way round, then one alone, then both again.
        XCTAssertEqual(roster.name([(3, colours(2, change: 0.2)), (4, colours(1))], held: &held), [1, 0])
        XCTAssertEqual(roster.name([(5, colours(2))], held: &held), [1])
        // The tracker slid from one person onto the other without noticing.
        XCTAssertEqual(roster.name([(5, colours(1))], held: &held), [0])
        // An export starts from a copy with a tracker of its own.
        var copy = roster, fresh: [Int: FaceRoster.Held] = [:]
        XCTAssertEqual(copy.name([(1, colours(2)), (2, colours(1))], held: &fresh), [1, 0])
    }

    func testAVideoOfOnePersonNeverLosesThem() {
        var roster = FaceRoster(), held: [Int: FaceRoster.Held] = [:]
        XCTAssertEqual(roster.name([(1, colours(1))], held: &held), [0])
        XCTAssertEqual(roster.name([], held: &held), [])
        XCTAssertEqual(roster.name([(2, colours(1, change: 3))], held: &held), [0], "However different they look")
    }

    func testWhoeverLooksRightGetsTheNumberWhenASecondPersonWalksIn() {
        var roster = FaceRoster(), held: [Int: FaceRoster.Held] = [:]
        XCTAssertEqual(roster.name([(1, colours(1))], held: &held), [0])
        XCTAssertEqual(roster.name([(2, colours(2))], held: &held), [0], "Nobody else has been seen yet")
        XCTAssertEqual(roster.name([(2, colours(2)), (3, colours(1))], held: &held), [1, 0])
    }

    func testAStrangerDoesNotTakeSomeoneElsesPlace() {
        var roster = FaceRoster(), held: [Int: FaceRoster.Held] = [:]
        _ = roster.name([(1, colours(1)), (2, colours(2))], held: &held)
        XCTAssertEqual(roster.name([(1, colours(1)), (3, colours(3))], held: &held), [0, 2])
        XCTAssertEqual(roster.name([(4, colours(2))], held: &held), [1])
    }

    func testSomeoneTakenForANewPersonIsThemselvesAgainOnceTheyLookIt() {
        var roster = FaceRoster(), held: [Int: FaceRoster.Held] = [:]
        _ = roster.name([(1, colours(1)), (2, colours(2))], held: &held)
        XCTAssertEqual(roster.name([(3, colours(2, change: 2))], held: &held), [2], "Too different to tell")
        var who = -1
        for turn in [1.4, 1, 0.7, 0.45, 0.2, 0] as [Float] { who = roster.name([(3, colours(2, change: turn))], held: &held)[0] }   // turning back
        XCTAssertEqual(who, 1)
        XCTAssertEqual(roster.name([(4, colours(2, change: 2))], held: &held), [1], "Now they're known from that side too")
    }

    func testATapPicksTheFaceUnderItNearestFirst() {
        func face(_ id: Int, _ x: CGFloat) -> FaceLines.Face { FaceLines.Face(id: id, box: CGRect(x: x, y: 0.4, width: 0.2, height: 0.2), curves: []) }
        let lines = FaceLines(time: 0, size: CGSize(width: 1080, height: 1920), faces: [face(4, 0.2), face(7, 0.38)])
        XCTAssertEqual(lines.face(at: CGPoint(x: 0.25, y: 0.5)), 4)
        XCTAssertEqual(lines.face(at: CGPoint(x: 0.40, y: 0.5)), 7, "Where they overlap, the nearer middle wins")
        XCTAssertEqual(lines.face(at: CGPoint(x: 0.60, y: 0.5)), 7, "A little outside still counts")
        XCTAssertNil(lines.face(at: CGPoint(x: 0.8, y: 0.5)))
    }
}
