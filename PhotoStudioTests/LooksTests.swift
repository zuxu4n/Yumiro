import XCTest
@testable import PhotoStudio

final class LooksTests: XCTestCase {
    func testLooksMapColoursAndCountAsAnEdit() {
        let c = SIMD3<Float>(0.6, 0.4, 0.3)
        let mono = Look.mono.map(c)
        XCTAssertEqual(mono.x, mono.y, accuracy: 0.001, "Mono has no colour")
        XCTAssertEqual(mono.y, mono.z, accuracy: 0.001)
        XCTAssertGreaterThan(Look.golden.map(c).x - Look.golden.map(c).z, Look.cool.map(c).x - Look.cool.map(c).z, "Golden is warmer than Cool")
        for l in Look.allCases {
            let m = l.map(c)
            XCTAssertTrue((0...1).contains(m.x) && (0...1).contains(m.y) && (0...1).contains(m.z), l.rawValue)
        }
        XCTAssertEqual(Look.film.cube(0.5).count, Look.cubeSize * Look.cubeSize * Look.cubeSize * 16)

        var a = Adjustments()
        a.look = .film
        XCTAssertTrue(a.isOff, "A picked look at zero changes nothing")
        a.lookAmount = 0.8
        XCTAssertFalse(a.isOff)
        XCTAssertEqual(AdjustTool.looks.label(a.lookAmount), "80")
        XCTAssertEqual(AdjustTool.looks.reset(a).lookAmount, 0)

        // None is the start, and a None with an amount left over still changes nothing.
        XCTAssertNil(Adjustments().look)
        var none = Adjustments()
        none.lookAmount = 0.8
        XCTAssertTrue(none.isOff)
        XCTAssertFalse(none.lookOn)
    }
}
