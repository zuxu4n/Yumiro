import XCTest
import CoreGraphics
@testable import PhotoStudio

/// Blemishes, Hair, Eyeliner and Blush on a drawn face: plain skin, dark eyes and brows, hair above.
final class FixSkinHairTests: XCTestCase {
    private let size = 400
    private typealias RGB = (Double, Double, Double)
    private let skin: RGB = (210, 165, 140)

    private func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat, from a0: CGFloat = 0, to a1: CGFloat = 2 * .pi, _ n: Int) -> [CGPoint] {
        (0..<n).map { i in
            let a = a0 + (a1 - a0) * CGFloat(i) / CGFloat(n - 1)
            return CGPoint(x: cx + rx * cos(a), y: cy + ry * sin(a))
        }
    }

    /// A face filling the middle of the image (normalised, top-left origin), with the mesh points the tools use.
    private func face(scale k: CGFloat = 1) -> FaceGeometry {
        var mesh = [CGPoint](repeating: CGPoint(x: 0.5, y: 0.55), count: 478)
        for (i, m) in FaceAnalyzer.faceOval.enumerated() {
            let a = -CGFloat.pi / 2 + CGFloat(i) / CGFloat(FaceAnalyzer.faceOval.count) * 2 * .pi
            mesh[m] = CGPoint(x: 0.5 + 0.25 * cos(a), y: 0.5 + 0.35 * sin(a))
        }
        for (e, cx) in zip(FaceAnalyzer.meshEyes, [CGFloat(0.38), 0.62]) {
            let out: CGFloat = cx < 0.5 ? -1 : 1
            mesh[e.outer] = CGPoint(x: cx + out * 0.05, y: 0.42); mesh[e.inner] = CGPoint(x: cx - out * 0.05, y: 0.42)
            for (j, (u, l)) in zip(e.upper, e.lower).enumerated() {
                let t = CGFloat(j + 1) / 8, x = cx + out * (0.05 - 0.1 * t), d = 0.02 * sin(t * .pi)
                mesh[u] = CGPoint(x: x, y: 0.42 - d); mesh[l] = CGPoint(x: x, y: 0.42 + d)
            }
        }
        for (b, cx) in zip(FaceAnalyzer.meshBrows, [CGFloat(0.38), 0.62]) {
            let out: CGFloat = cx < 0.5 ? -1 : 1
            for j in 0..<5 {
                let x = cx + out * (0.06 - 0.03 * CGFloat(j))
                mesh[b.upper[j]] = CGPoint(x: x, y: 0.345); mesh[b.lower[j]] = CGPoint(x: x, y: 0.365)
            }
        }
        mesh[168] = CGPoint(x: 0.5, y: 0.40); mesh[197] = CGPoint(x: 0.5, y: 0.50); mesh[4] = CGPoint(x: 0.5, y: 0.56)
        mesh[50] = CGPoint(x: 0.36, y: 0.56); mesh[280] = CGPoint(x: 0.64, y: 0.56)
        var f = FaceGeometry(box: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.6), contour: ellipse(0.5, 0.45, 0.25, 0.4, from: 0, to: .pi, 17),
                             leftEye: ellipse(0.38, 0.42, 0.05, 0.02, 8), rightEye: ellipse(0.62, 0.42, 0.05, 0.02, 8),
                             leftBrow: [CGPoint(x: 0.32, y: 0.355), CGPoint(x: 0.38, y: 0.345), CGPoint(x: 0.44, y: 0.355), CGPoint(x: 0.38, y: 0.365)],
                             rightBrow: [CGPoint(x: 0.56, y: 0.355), CGPoint(x: 0.62, y: 0.345), CGPoint(x: 0.68, y: 0.355), CGPoint(x: 0.62, y: 0.365)],
                             outerLips: ellipse(0.5, 0.7, 0.07, 0.025, 10), nose: ellipse(0.5, 0.57, 0.04, 0.02, 8), mesh: mesh)
        guard k != 1 else { return f }
        func s(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * k, y: p.y * k) }
        f.box = CGRect(x: f.box.minX * k, y: f.box.minY * k, width: f.box.width * k, height: f.box.height * k)
        f.contour = f.contour.map(s); f.leftEye = f.leftEye.map(s); f.rightEye = f.rightEye.map(s); f.leftBrow = f.leftBrow.map(s)
        f.rightBrow = f.rightBrow.map(s); f.outerLips = f.outerLips.map(s); f.nose = f.nose.map(s); f.mesh = f.mesh.map(s)
        return f
    }

    /// `side` square, each pixel from its normalised place, with a little grain so colours vary as in a photo.
    private func draw(_ side: Int, _ colour: (CGFloat, CGFloat) -> RGB) -> RGBAImage {
        var img = RGBAImage(width: side, height: side)
        for y in 0..<side {
            for x in 0..<side {
                let c = colour((CGFloat(x) + 0.5) / CGFloat(side), (CGFloat(y) + 0.5) / CGFloat(side)), i = (y * side + x) * 4
                let grain = Double((x * 7 + y * 13) % 5) - 2
                for (k, v) in [c.0, c.1, c.2].enumerated() { img.pixels[i + k] = UInt8(max(0, min(255, v + grain))) }
            }
        }
        return img
    }

    private func pixel(_ img: RGBAImage, _ x: CGFloat, _ y: CGFloat) -> RGB {
        let i = (Int(y * CGFloat(img.height)) * img.width + Int(x * CGFloat(img.width))) * 4
        return (Double(img.pixels[i]), Double(img.pixels[i + 1]), Double(img.pixels[i + 2]))
    }
    private func light(_ c: RGB) -> Double { 0.299 * c.0 + 0.587 * c.1 + 0.114 * c.2 }
    private func near(_ a: RGB, _ b: RGB, _ d: Double) -> Bool { abs(a.0 - b.0) <= d && abs(a.1 - b.1) <= d && abs(a.2 - b.2) <= d }

    // MARK: Blemishes

    /// Skin with `spots`: where, how big (in pixels), and what's left of red, green and blue in their middle.
    private func spotted(_ spots: [(CGPoint, CGFloat, RGB)], fold: Bool = false) -> RGBAImage {
        draw(size) { x, y in
            var c = skin
            for (p, r, m) in spots {
                let d = hypot(x - p.x, y - p.y) * CGFloat(size) / r, k = Double(max(0, min(1, (1.3 - d) / 0.6)))
                c = (c.0 * (1 - k + k * m.0), c.1 * (1 - k + k * m.1), c.2 * (1 - k + k * m.2))
            }
            if fold {   // a soft dark line across the cheek, as beside the mouth
                let d = abs((x - 0.36) * 0.8 - (y - 0.6) * 0.6) * CGFloat(size), k = Double(max(0, 1 - d / 5)) * (y > 0.5 && y < 0.7 ? 1 : 0)
                c = (c.0 * (1 - 0.2 * k), c.1 * (1 - 0.3 * k), c.2 * (1 - 0.3 * k))
            }
            return c
        }
    }

    func testBlemishesTakesPimplesAndLeavesMolesFrecklesAndFolds() {
        let place = CGPoint(x: 0.66, y: 0.62), one = [FaceRetouch(blemish: 1)]
        func left(_ m: RGB) -> Double {   // how much of the spot is still there
            let img = spotted([(place, 3.5, m)]), out = Retouch.apply(img, faces: [face()], retouch: one)
            let clean = light(skin)
            return (clean - light(pixel(out, place.x, place.y))) / (clean - light(pixel(img, place.x, place.y)))
        }
        XCTAssertLessThan(left((0.9, 0.62, 0.66)), 0.3, "A red spot goes")
        XCTAssertGreaterThan(left((0.45, 0.39, 0.38)), 0.9, "A mole stays")
        XCTAssertGreaterThan(left((0.86, 0.74, 0.65)), 0.85, "A freckle stays")
        let folded = spotted([], fold: true)
        let out = Retouch.apply(folded, faces: [face()], retouch: one)
        XCTAssertTrue(near(pixel(out, 0.36, 0.6), pixel(folded, 0.36, 0.6), 4), "A fold stays")
    }

    func testBlemishesLooksAgainAfterATinySpotIsRemoved() {
        let one = [FaceRetouch(blemish: 1)], clean = spotted([])
        for x in stride(from: CGFloat(0.6), to: 0.7, by: 0.0125) {
            let p = CGPoint(x: x, y: 0.61)
            _ = Retouch.apply(spotted([(p, 2, (0.9, 0.62, 0.66))]), faces: [face()], retouch: one)
            let out = Retouch.apply(clean, faces: [face()], retouch: one)
            XCTAssertTrue(near(pixel(out, p.x, p.y), pixel(clean, p.x, p.y), 3), "No light dot where the spot was")
        }
    }

    // MARK: Hair

    /// Hair over the forehead and the eyes' height, with bare skin, eyes and brows showing through, and the model's mask over all of it.
    private func haired(_ hair: RGB) -> (RGBAImage, [UInt8]) {
        let img = draw(size) { x, y in
            for cx in [CGFloat(0.38), 0.62] {
                if pow((x - cx) / 0.05, 2) + pow((y - 0.42) / 0.02, 2) < 1 { return abs(x - cx) < 0.018 ? (40, 28, 24) : (225, 220, 218) }
                if abs(x - cx) < 0.06, abs(y - 0.355) < 0.01 { return (60, 42, 36) }
            }
            let shine = 0.75 + 0.5 * Double((x * 40).truncatingRemainder(dividingBy: 1))
            if y < 0.28 || abs(x - 0.5) > 0.27 || (abs(x - 0.5) < 0.012 && y < 0.5) { return (hair.0 * shine, hair.1 * shine, hair.2 * shine) }
            return skin
        }
        var mask = [UInt8](repeating: 0, count: HairColor.side * HairColor.side)
        for y in 0..<(HairColor.side / 2) { for x in 0..<HairColor.side { mask[y * HairColor.side + x] = 255 } }
        return (img, mask)
    }

    func testHairColourStaysOffEyesBrowsAndSkinButNotOffAStrand() {
        let (img, mask) = haired((38, 30, 28))
        let out = HairColor.apply(img, mask: mask, shade: .copper, amount: 1, faces: [face()])
        for (x, y, what) in [(0.38, 0.42, "eye"), (0.34, 0.42, "eye's white"), (0.62, 0.355, "brow"), (0.45, 0.45, "skin")] as [(CGFloat, CGFloat, String)] {
            XCTAssertTrue(near(pixel(out, x, y), pixel(img, x, y), 6), "The \(what) keeps its colour")
        }
        for (x, y) in [(0.5, 0.1), (0.5, 0.4)] as [(CGFloat, CGFloat)] {
            let c = pixel(out, x, y)
            XCTAssertGreaterThan(c.0, pixel(img, x, y).0 + 30, "Hair, also over the nose, is coloured"); XCTAssertGreaterThan(c.0, c.2 * 1.6)
        }
        XCTAssertEqual(HairColor.apply(img, mask: mask, shade: .copper, amount: 0, faces: [face()]).pixels, img.pixels)
    }

    func testShadesReachTheirColourFromFarAway() {
        func mean(_ hair: RGB, _ shade: HairShade) -> RGB {
            let (img, mask) = haired(hair), out = HairColor.apply(img, mask: mask, shade: shade, amount: 1, faces: [face()])
            var s: RGB = (0, 0, 0)
            for k in 0..<60 { let c = pixel(out, 0.1 + CGFloat(k) * 0.0133, 0.15); s = (s.0 + c.0 / 60, s.1 + c.1 / 60, s.2 + c.2 / 60) }
            return s
        }
        let black = mean((190, 160, 120), .black)
        XCTAssertLessThan(light(black), 50, "Black on blonde hair is black, not grey")
        let blonde = mean((30, 24, 22), .blonde)
        XCTAssertGreaterThan(light(blonde), 95, "Blonde on black hair is light")
        XCTAssertGreaterThan(blonde.2, blonde.0 * 0.4, "and not mustard")
    }

    func testHairIsOnlyFoundAroundAFaceOrOnAPerson() {
        let (img, mask) = haired((38, 30, 28))
        XCTAssertTrue(HairColor.isHair(mask, in: img, faces: [face()]))
        XCTAssertFalse(HairColor.isHair([UInt8](repeating: 0, count: mask.count), in: img, faces: [face()]))
        let wall = draw(size) { x, y in (120 + 60 * Double(x), 110, 90 + 40 * Double(y)) }
        XCTAssertFalse(HairColor.isHair(mask.map { $0 > 0 ? 150 : 0 }, in: wall, faces: []), "A wall the model isn't sure about")
        XCTAssertFalse(HairColor.isHair(mask, in: wall, faces: []), "A wall without a person")
    }

    // MARK: Eyeliner and Blush

    /// A face's eyes with a dark lash line, `bridge` drawn over the nose.
    private func eyed(_ side: Int, scale k: CGFloat = 1, bridge: (CGFloat, CGFloat) -> Bool = { _, _ in false }) -> RGBAImage {
        draw(side) { x0, y0 in
            let x = x0 / k, y = y0 / k
            if bridge(x, y) { return (30, 28, 28) }
            for cx in [CGFloat(0.38), 0.62] {
                let e = pow((x - cx) / 0.05, 2) + pow((y - 0.42) / 0.02, 2)
                if e < 1 { return abs(x - cx) < 0.018 ? (40, 28, 24) : (225, 220, 218) }
                if e < 1.25, y < 0.42 { return (50, 35, 30) }
            }
            return skin
        }
    }

    func testEyelinerKnowsGlassesFromAStrandOfHair() {
        let f = face()
        XCTAssertTrue(EyeLiner.wearsGlasses(f, eyed(size) { x, y in abs(y - 0.45) < 0.008 && x > 0.2 && x < 0.8 }), "A frame across the nose")
        XCTAssertFalse(EyeLiner.wearsGlasses(f, eyed(size) { x, y in abs((x - 0.5) - (y - 0.45) * 0.5) < 0.006 && y < 0.5 }), "A strand down the nose")
        XCTAssertFalse(EyeLiner.wearsGlasses(f, eyed(size)))
    }

    func testEyelinerSkipsTheSameSmallFacesInPreviewAndSavedPhoto() {
        for k in [CGFloat(0.08), 0.12] {   // eyes 13 and 19 pixels wide in the preview
            let f = face(scale: k), r = [FaceRetouch(liner: 1)]
            let drawn = [1600, 3200].map { s -> Bool in let img = eyed(s, scale: k); return EyeLiner.apply(img, faces: [f], retouch: r).pixels != img.pixels }
            XCTAssertEqual(drawn, [k > 0.1, k > 0.1])
        }
    }

    func testBlushStaysOffHairOnTheCheek() {
        let img = draw(size) { x, y in abs(x - 0.36) < 0.02 ? (40, 32, 30) : skin }
        let out = Retouch.apply(img, faces: [face()], retouch: [FaceRetouch(blush: 1)])
        XCTAssertTrue(near(pixel(out, 0.36, 0.56), pixel(img, 0.36, 0.56), 1), "Hair on the cheek keeps its colour")
        XCTAssertGreaterThan(pixel(out, 0.64, 0.56).0 - pixel(out, 0.64, 0.56).1, pixel(img, 0.64, 0.56).0 - pixel(img, 0.64, 0.56).1 + 5, "The other cheek gets Blush")
    }
}
