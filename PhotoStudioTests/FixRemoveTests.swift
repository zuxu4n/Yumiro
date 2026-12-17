import XCTest
@testable import PhotoStudio

/// Remove and Background without the models: selections made for another size of the photo, the border that keeps
/// LaMa's corners clear, and which flyaway hair is kept.
final class FixRemoveTests: XCTestCase {
    private func flat(_ w: Int, _ h: Int, _ v: UInt8 = 200) -> RGBAImage {
        var img = RGBAImage(width: w, height: h)
        for i in 0..<(w * h) { for c in 0..<3 { img.pixels[i * 4 + c] = v } }
        return img
    }

    private func mask(_ w: Int, _ h: Int, _ rects: [CGRect]) -> [UInt8] {
        var m = [UInt8](repeating: 0, count: w * h)
        for r in rects { for y in Int(r.minY)..<Int(r.maxY) { for x in Int(r.minX)..<Int(r.maxX) { m[y * w + x] = 255 } } }
        return m
    }

    // MARK: A selection that doesn't fit the photo

    func testSelectionOfAnotherSizeChangesNothing() throws {
        let img = flat(40, 30), wrong = [UInt8](repeating: 255, count: 20 * 15)
        XCTAssertEqual(ObjectRemoval.overlay(wrong, width: 40, height: 30).pixels, [UInt8](repeating: 0, count: 40 * 30 * 4))
        XCTAssertEqual(ObjectRemoval.fullSize(wrong, width: 40, height: 30, to: 80, 60), [UInt8](repeating: 0, count: 80 * 60))
        XCTAssertEqual(ObjectRemoval.shadows(of: wrong, in: img, people: []), [UInt8](repeating: 0, count: wrong.count))
        var out = img
        XCTAssertEqual(try ObjectRemoval.remove(&out, mask: wrong).areas, 0)
        XCTAssertEqual(out.pixels, img.pixels)
        let face = CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2)
        XCTAssertEqual(PersonCutout.split(wrong, at: .zero, faces: [face, face], width: 40, height: 30), wrong)
        let person = mask(40, 30, [CGRect(x: 10, y: 5, width: 8, height: 20)])
        XCTAssertEqual(ObjectRemoval.grow(person: person, others: [wrong], width: 40, height: 30),
                       ObjectRemoval.grow(person: person, others: [], width: 40, height: 30))
    }

    func testSelectionOfTheRightSizeStillWorks() {
        let sel = mask(40, 30, [CGRect(x: 10, y: 10, width: 10, height: 10)])
        XCTAssertEqual(Array(ObjectRemoval.overlay(sel, width: 40, height: 30).pixels[(15 * 40 + 15) * 4 ..< (15 * 40 + 15) * 4 + 4]), [255, 60, 90, 95])
        let full = ObjectRemoval.fullSize(sel, width: 40, height: 30, to: 80, 60)
        XCTAssertEqual(full[30 * 80 + 30], 255)
        XCTAssertEqual(full[5 * 80 + 5], 0)
    }

    // MARK: People joined into one cutout

    func testSplitLeavesTheFrontPersonWhole() {
        let w = 200, h = 200
        // Two people as one shape: one behind at the left, one in front, a little lower, at the right.
        let both = mask(w, h, [CGRect(x: 60, y: 30, width: 80, height: 170)])
        let back = CGRect(x: 0.35, y: 0.2, width: 0.15, height: 0.15), front = CGRect(x: 0.45, y: 0.4, width: 0.15, height: 0.15)
        let picked = PersonCutout.split(both, at: CGPoint(x: 105, y: 95), faces: [back, front], width: w, height: h)
        XCTAssertEqual(picked[150 * w + 75], 255, "Their own body, also under the other's face.")
        XCTAssertEqual(picked[150 * w + 135], 255)
        XCTAssertEqual(picked[50 * w + 70], 0, "The other's face isn't theirs.")
        let behind = PersonCutout.split(both, at: CGPoint(x: 85, y: 55), faces: [back, front], width: w, height: h)
        XCTAssertEqual(behind[55 * w + 85], 255)
        XCTAssertEqual(behind[150 * w + 105], 0)
        // Side by side, each keeps their own side.
        let beside = [CGRect(x: 0.3, y: 0.2, width: 0.1, height: 0.1), CGRect(x: 0.6, y: 0.2, width: 0.1, height: 0.1)]
        let left = PersonCutout.split(both, at: CGPoint(x: 70, y: 50), faces: beside, width: w, height: h)
        XCTAssertEqual([left[150 * w + 70], left[150 * w + 130]], [255, 0])
    }

    // MARK: Holes in a corner

    func testBorderOnlyWhereTheHoleReachesACorner() {
        func border(_ r: CGRect) -> HealEngine.Border { HealEngine.Border(hole: mask(320, 320, [r]), width: 320, height: 320, n: 512) }
        /// Which sides have one: left, top, right, bottom.
        func sides(_ r: CGRect) -> [Bool] { let b = border(r); return [b.left, b.top, b.right, b.bottom].map { $0 > 0 } }
        XCTAssertTrue(border(CGRect(x: 100, y: 100, width: 100, height: 100)).isNone)
        XCTAssertTrue(border(CGRect(x: 0, y: 100, width: 100, height: 100)).isNone, "The middle of an edge is fine as it is.")
        XCTAssertEqual(sides(CGRect(x: 0, y: 0, width: 80, height: 80)), [true, true, false, false])
        XCTAssertEqual(sides(CGRect(x: 240, y: 0, width: 80, height: 80)), [false, true, true, false])
        XCTAssertEqual(sides(CGRect(x: 0, y: 240, width: 80, height: 80)), [true, false, false, true])
        XCTAssertEqual(sides(CGRect(x: 240, y: 240, width: 80, height: 80)), [false, false, true, true])
        XCTAssertEqual(sides(CGRect(x: 0, y: 10, width: 80, height: 80)), [true, true, false, false], "Close to the corner counts too.")
        XCTAssertEqual(sides(CGRect(x: 0, y: 0, width: 320, height: 80)), [false, true, false, false], "A whole edge is mirrored across it only.")
        XCTAssertTrue(border(CGRect(x: 0, y: 0, width: 320, height: 320)).isNone)
    }

    func testMirrorPutsACornerHoleInTheMiddle() {
        let w = 90, h = 90, hole = mask(w, h, [CGRect(x: 0, y: 0, width: 30, height: 30)])
        var img = flat(w, h)
        for y in 0..<h { for x in 0..<w { img.pixels[(y * w + x) * 4] = UInt8(x); img.pixels[(y * w + x) * 4 + 1] = UInt8(y) } }
        let n = 136, border = HealEngine.Border(hole: hole, width: w, height: h, n: n), inner = border.inner(n)
        XCTAssertEqual([border.left, border.top, inner.width, inner.height], [40, 40, 96, 96])
        let (out, m) = HealEngine.mirrored(img, hole: hole, border)
        XCTAssertEqual([out.width, out.height, m.count], [w + 40, h + 40, (w + 40) * (h + 40)])
        for y in 0..<h { for x in 0..<w {
            let i = (y + 40) * out.width + x + 40
            XCTAssertEqual(m[i], hole[y * w + x])
            XCTAssertEqual(Array(out.pixels[i * 4 ..< i * 4 + 2]), [UInt8(x), UInt8(y)])
        } }
        XCTAssertEqual(m[5 * out.width + 5], 0, "The model's corner is clear of the hole.")
        XCTAssertEqual(m[30 * out.width + 30], 255, "The hole is mirrored too, so what's removed isn't kept beside it.")
        XCTAssertEqual(Array(out.pixels[(39 * out.width + 39) * 4 ..< (39 * out.width + 39) * 4 + 2]), [0, 0])
    }

    // MARK: Flyaway hair

    func testOnlyThinJoinedStrandsNearAHeadAreKept() {
        let w = 400, h = 400
        let people = mask(w, h, [CGRect(x: 150, y: 100, width: 100, height: 300)])
        let found = mask(w, h, [CGRect(x: 100, y: 120, width: 50, height: 2),                                        // a strand from the head
                                CGRect(x: 120, y: 140, width: 30, height: 2), CGRect(x: 100, y: 140, width: 18, height: 2),   // one that fades for 2 px
                                CGRect(x: 60, y: 160, width: 20, height: 2),                                          // a loose piece
                                CGRect(x: 250, y: 110, width: 30, height: 40),                                        // a wide patch beside the head
                                CGRect(x: 100, y: 360, width: 50, height: 2)])                                        // a line far below the head
        let head = CGRect(x: 0.4, y: 0.25, width: 0.2, height: 0.2)
        func at(_ m: [UInt8], _ x: Int, _ y: Int) -> UInt8 { m[y * w + x] }
        let near = BackgroundBlur.strands(found, people: people, width: w, height: h, heads: [head])
        XCTAssertGreaterThan(at(near, 120, 120), 200)
        XCTAssertGreaterThan(at(near, 105, 140), 200, "A strand may fade out for a few pixels.")
        XCTAssertEqual(at(near, 70, 160), 0)
        XCTAssertEqual(at(near, 265, 130), 0)
        XCTAssertEqual(at(near, 252, 112), 0)
        XCTAssertEqual(at(near, 120, 360), 0)
        // Without faces only the place is unknown: the other rules still hold.
        let anywhere = BackgroundBlur.strands(found, people: people, width: w, height: h)
        XCTAssertGreaterThan(at(anywhere, 120, 360), 200)
        XCTAssertEqual(at(anywhere, 70, 160), 0)
        XCTAssertEqual(at(anywhere, 265, 130), 0)
    }
}
