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

    // MARK: Partial bodies (Vision often sees only part of a person)

    private let shoulders = (Optional(CGPoint(x: 0.4, y: 0.3)), Optional(CGPoint(x: 0.6, y: 0.3)))

    func testUpperBodyOnlyEstimatesTheWaistButNotLegs() throws {
        let b = try XCTUnwrap(BodyAnalyzer.completed(BodyGeometry(neck: CGPoint(x: 0.5, y: 0.25), shoulders: shoulders,
                                                                   hips: (nil, nil), knees: (nil, nil), ankles: (nil, nil))))
        XCTAssertTrue(b.hipsFromShoulders)
        XCTAssertTrue(b.hasWaist, "A waist is estimated down the torso")
        XCTAssertGreaterThan(b.waistCentre!.y, 0.3, "below the shoulders")
        XCTAssertFalse(b.hasThigh)
        XCTAssertFalse(b.hasLegs, "Taller needs real hips")
        XCTAssertEqual(BodyAnalyzer.ops(bodies: [b], shape: BodyShape(waist: 1), width: 1000, height: 1000).map(\.kind), [3])
        XCTAssertTrue(BodyAnalyzer.ops(bodies: [b], shape: BodyShape(taller: 1), width: 1000, height: 1000).isEmpty)
    }

    func testOneHipIsMirroredAcrossThePelvis() throws {
        let b = try XCTUnwrap(BodyAnalyzer.completed(BodyGeometry(neck: CGPoint(x: 0.5, y: 0.25), shoulders: shoulders,
                                                                   hips: (CGPoint(x: 0.45, y: 0.55), nil), knees: (CGPoint(x: 0.45, y: 0.7), nil),
                                                                   ankles: (nil, nil), root: CGPoint(x: 0.5, y: 0.55))))
        XCTAssertEqual(b.hips.1!.x, 0.55, accuracy: 0.001)
        XCTAssertFalse(b.hipsFromShoulders)
        XCTAssertTrue(b.hasThigh, "One hip with its knee is a thigh")
        XCTAssertTrue(b.hasLegs)
    }

    func testPelvisWithoutHipsAndHipsAboveShouldersAreHandled() throws {
        let fromRoot = try XCTUnwrap(BodyAnalyzer.completed(BodyGeometry(neck: nil, shoulders: shoulders, hips: (nil, nil),
                                                                          knees: (nil, nil), ankles: (nil, nil), root: CGPoint(x: 0.5, y: 0.6))))
        XCTAssertEqual(fromRoot.hips.0!.y, 0.6, accuracy: 0.001)
        XCTAssertLessThan(fromRoot.hips.0!.x, fromRoot.hips.1!.x)
        XCTAssertFalse(fromRoot.hipsFromShoulders)
        // A "hip" above the shoulders is a stray guess: dropped, and the waist comes from the shoulders instead.
        let stray = try XCTUnwrap(BodyAnalyzer.completed(BodyGeometry(neck: CGPoint(x: 0.5, y: 0.25), shoulders: shoulders,
                                                                       hips: (CGPoint(x: 0.45, y: 0.1), CGPoint(x: 0.55, y: 0.1)),
                                                                       knees: (nil, nil), ankles: (nil, nil))))
        XCTAssertTrue(stray.hipsFromShoulders)
        XCTAssertGreaterThan(stray.hips.0!.y, 0.3)
        // Nothing but a neck isn't a torso.
        XCTAssertNil(BodyAnalyzer.completed(BodyGeometry(neck: CGPoint(x: 0.5, y: 0.2), shoulders: (nil, nil), hips: (nil, nil),
                                                         knees: (nil, nil), ankles: (nil, nil))))
    }
}
