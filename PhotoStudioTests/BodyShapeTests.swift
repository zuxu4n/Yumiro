import XCTest
import CoreGraphics
@testable import PhotoStudio

final class BodyShapeTests: XCTestCase {
    /// A person standing in the middle, feet at 75% of the height.
    private let body = BodyGeometry(neck: CGPoint(x: 0.5, y: 0.2), shoulders: (CGPoint(x: 0.42, y: 0.22), CGPoint(x: 0.58, y: 0.22)),
                                    hips: (CGPoint(x: 0.45, y: 0.45), CGPoint(x: 0.55, y: 0.45)),
                                    knees: (CGPoint(x: 0.45, y: 0.6), CGPoint(x: 0.55, y: 0.6)),
                                    ankles: (CGPoint(x: 0.45, y: 0.75), CGPoint(x: 0.55, y: 0.75)))

    func testEachSliderMakesItsHandles() {
        XCTAssertTrue(BodyAnalyzer.ops(bodies: [body], shape: BodyShape(), width: 1000, height: 1000).isEmpty)
        let waist = BodyAnalyzer.ops(bodies: [body], shape: BodyShape(waist: 1), width: 1000, height: 1000)
        XCTAssertEqual(waist.map(\.kind), [3])
        XCTAssertGreaterThan(waist[0].s, 0, "Right is slimmer: the squeeze draws inward")
        let legs = BodyAnalyzer.ops(bodies: [body], shape: BodyShape(legs: 1), width: 1000, height: 1000)
        XCTAssertEqual(legs.count, 4, "Thigh and calf on each leg")
        let taller = BodyAnalyzer.ops(bodies: [body], shape: BodyShape(taller: 1), width: 1000, height: 1000)
        XCTAssertEqual(taller.map(\.kind), [7])
        XCTAssertEqual(taller[0].s, 0.12, accuracy: 0.001)
    }

    func testTallerNeedsFloorBelowTheFeet() {
        var b = body
        b.ankles = (CGPoint(x: 0.45, y: 0.99), CGPoint(x: 0.55, y: 0.99))
        XCTAssertLessThan(BodyAnalyzer.tallerRoom(bodies: [b], height: 1000), 0.1)
        XCTAssertEqual(BodyAnalyzer.tallerRoom(bodies: [body], height: 1000), 1, accuracy: 0.001)
    }
}
