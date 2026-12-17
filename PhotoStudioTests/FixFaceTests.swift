import XCTest
import CoreGraphics
import simd
@testable import PhotoStudio

/// Turned faces, strong Jaw settings, group photos, Warp's pushes and half-hidden bodies, on made-up faces and joints.
final class FixFaceTests: XCTestCase {
    private let side = 1000   // the made-up photo is square

    /// A face `width` wide about `centre` (fractions of the photo), turned clockwise by `degrees`. `mouth` shifts the mouth
    /// across the face, as on a head turned to one side (1 = half the face's width).
    private func face(at centre: CGPoint = CGPoint(x: 0.5, y: 0.5), width: CGFloat = 0.3, degrees: CGFloat = 0, mouth: CGFloat = 0, mesh: Bool = true) -> FaceGeometry {
        let a = degrees * .pi / 180
        func place(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: centre.x + (x * cos(a) - y * sin(a)) * width / 2, y: centre.y + (x * sin(a) + y * cos(a)) * width / 2)
        }
        var m = [CGPoint](repeating: place(0, 0), count: 478)
        for (i, k) in FaceAnalyzer.faceOval.enumerated() {
            let t = CGFloat(i) * .pi / 18
            m[k] = place(sin(t), -1.35 * cos(t))
        }
        for (e, s) in zip(FaceAnalyzer.meshEyes, [CGFloat(-1), 1]) {
            m[e.outer] = place(0.6 * s, -0.35); m[e.inner] = place(0.25 * s, -0.35); m[e.iris] = place(0.42 * s, -0.35)
            for (i, k) in e.upper.enumerated() { m[k] = place((0.56 - 0.045 * CGFloat(i)) * s, -0.42) }
            for (i, k) in e.lower.enumerated() { m[k] = place((0.56 - 0.045 * CGFloat(i)) * s, -0.3) }
            for i in 1...4 { m[e.iris + i] = place(0.42 * s + 0.03 * CGFloat(i - 2), -0.35) }
        }
        for (b, s) in zip(FaceAnalyzer.meshBrows, [CGFloat(-1), 1]) {
            for i in 0..<5 { m[b.upper[i]] = place((0.7 - 0.12 * CGFloat(i)) * s, -0.65); m[b.lower[i]] = place((0.7 - 0.12 * CGFloat(i)) * s, -0.58) }
        }
        for (k, x, y) in [(168, 0, -0.35), (6, 0, -0.25), (197, 0, -0.1), (195, 0, 0), (5, 0, 0.08), (4, 0, 0.14), (1, 0, 0.18), (2, 0, 0.26),
                          (98, -0.2, 0.22), (327, 0.2, 0.22)] as [(Int, CGFloat, CGFloat)] { m[k] = place(x, y) }
        for (lips, r) in [(FaceAnalyzer.outerLips, CGFloat(0.36)), (FaceAnalyzer.innerLips, 0.28)] {
            for (i, k) in lips.enumerated() { let t = CGFloat(i) * .pi / 10; m[k] = place(mouth - r * cos(t), 0.6 - 0.35 * r * sin(t)) }
        }
        let eyes = FaceAnalyzer.meshEyes.map { e in ([e.outer] + e.upper + [e.inner] + e.lower).map { m[$0] } }
        let brows = FaceAnalyzer.meshBrows.map { b in (b.upper + b.lower).map { m[$0] } }
        var f = FaceGeometry(box: CGRect(x: centre.x - width / 2, y: centre.y - width / 2, width: width, height: width),
                             contour: FaceAnalyzer.lowerOutline.map { m[$0] }, leftEye: eyes[0], rightEye: eyes[1], leftBrow: brows[0], rightBrow: brows[1],
                             outerLips: FaceAnalyzer.outerLips.map { m[$0] }, nose: [place(0, 0.1)])
        if mesh { f.mesh = m; f.meshDepth = [CGFloat](repeating: 0, count: 478) }
        return f
    }

    private func pixel(_ p: CGPoint) -> SIMD2<Float> { SIMD2(Float(p.x), Float(p.y)) * Float(side) }
    private func ops(_ faces: [FaceGeometry], _ shapes: [FaceShape]) -> [WarpOp] { FaceAnalyzer.warpOps(faces: faces, shapes: shapes, width: side, height: side) }
    /// How far the photo's content is drawn from at a mesh point (nothing where the picture stays).
    private func shift(_ f: FaceGeometry, _ k: Int, _ ops: [WarpOp]) -> SIMD2<Float> { FaceAnalyzer.sliderSource(pixel(f.mesh[k]), ops) - pixel(f.mesh[k]) }

    // MARK: Turned faces

    func testDownFollowsTheFace() {
        for degrees in [CGFloat(0), 45, 90, 92, 135, 180, 270] {
            let d = FaceAnalyzer.down(of: face(degrees: degrees), width: side, height: side), a = degrees * .pi / 180
            XCTAssertEqual(d.dx, -sin(a), accuracy: 0.001, "turned by \(degrees)")
            XCTAssertEqual(d.dy, cos(a), accuracy: 0.001, "turned by \(degrees)")
        }
    }

    func testSmoothCoversTheForeheadOfASidewaysFace() {
        for degrees in [CGFloat(0), 90, 180, 270] {
            let mask = FaceAnalyzer.skinMask(faces: [face(degrees: degrees)], width: 200, height: 200), a = degrees * .pi / 180
            // A point on the forehead, above the brows along the face's own up direction.
            let x = Int(100 + sin(a) * 0.95 * 30), y = Int(100 - cos(a) * 0.95 * 30)
            XCTAssertGreaterThan(mask[y * 200 + x], 200, "turned by \(degrees)")
        }
    }

    func testSlimWithoutAMeshNarrowsASidewaysFace() {
        var slim = FaceShape()
        slim.slim = -1
        let up = ops([face(mesh: false)], [slim]).filter { $0.kind == 0 }, lying = ops([face(degrees: 90, mesh: false)], [slim]).filter { $0.kind == 0 }
        XCTAssertFalse(up.isEmpty)
        XCTAssertTrue(up.allSatisfy { abs($0.m.y) < 0.01 && abs($0.m.x) > 1 }, "Upright: across the photo")
        XCTAssertTrue(lying.allSatisfy { abs($0.m.x) < 0.01 && abs($0.m.y) > 1 }, "Lying down: up and down the photo")
    }

    func testSmirkLiftsOneCornerOnATurnedFace() {
        for mouth in [CGFloat(-0.5), 0, 0.5] {
            let f = face(mouth: mouth)
            for (value, up, still) in [(Float(-1), 61, 291), (1, 291, 61)] {
                var s = FaceShape()
                s.smirk = value
                let o = ops([f], [s])
                XCTAssertGreaterThan(shift(f, up, o).y, 3, "The picked corner goes up")
                XCTAssertLessThan(simd_length(shift(f, still, o)), 0.5, "The other one stays")
            }
            var smile = FaceShape()
            smile.smile = 1
            let o = ops([f], [smile])
            XCTAssertGreaterThan(shift(f, 61, o).x, 0.5, "Smile widens on the left")
            XCTAssertLessThan(shift(f, 291, o).x, -0.5, "and on the right")
        }
    }

    // MARK: Strong Jaw settings

    /// The smallest step between neighbouring points' sources along lines out of the face, in steps: 0 or less is folded.
    private func tightest(_ f: FaceGeometry, _ o: [WarpOp]) -> Float {
        let c = pixel(f.mesh[0] == f.mesh[1] ? f.mesh[0] : CGPoint(x: f.box.midX, y: f.box.midY))
        var least: Float = 9
        for k in FaceAnalyzer.lowerOutline.dropFirst(2).dropLast(2) {
            let d = simd_normalize(pixel(f.mesh[k]) - c)
            let along = stride(from: Float(0), to: 320, by: 2).map { simd_dot(FaceAnalyzer.sliderSource(c + d * $0, o), d) }
            least = min(least, zip(along, along.dropFirst()).map { ($1 - $0) / 2 }.min()!)
        }
        return least
    }

    func testStrongJawSettingsDontFoldThePhoto() {
        let f = face()
        for v: Float in [-1, 1] {
            var s = FaceShape()
            s.slim = v
            XCTAssertGreaterThan(tightest(f, ops([f], [s])), 0.05, "Slim \(v)")
            s.jaw = v; s.jawSize = v; s.chin = v
            XCTAssertGreaterThan(tightest(f, ops([f], [s])), 0, "Slim, Width, Size and Chin at \(v)")
        }
    }

    func testSlimKeepsItsStrengthAtTheJaw() {
        let f = face()
        for v: Float in [-0.25, -0.5, -1] {
            var s = FaceShape()
            s.slim = v
            XCTAssertEqual(simd_length(shift(f, 172, ops([f], [s]))), -v * 0.09 * 300 * 0.98, accuracy: 1.5, "at \(v)")
        }
    }

    // MARK: Group photos

    func testEveryFaceInAGroupMoves() {
        var s = FaceShape()
        s.slim = -0.5; s.eyes = 0.5; s.eyeHeight = 0.5; s.noseSize = -0.5; s.lipSize = 0.5; s.browRaise = 0.5; s.jawSize = -0.5; s.perspective = 0.5; s.browShape = 0.5
        let faces = (0..<16).map { i in face(at: CGPoint(x: 0.125 + 0.25 * CGFloat(i % 4), y: 0.125 + 0.25 * CGFloat(i / 4)), width: 0.1 - 0.002 * CGFloat(i)) }
        let o = ops(faces, faces.map { _ in s })
        for (i, f) in faces.enumerated() {
            XCTAssertEqual(shift(f, 159, o).y, shift(f, 159, ops([f], [s])).y, accuracy: 0.01, "Face \(i) moves as it does alone")
            XCTAssertGreaterThan(simd_length(shift(f, 172, o)), 1)
        }
    }

    // MARK: Warp's pushes

    func testEachMarkerHoldsItsPushes() {
        var s = FaceShape()
        s.slim = -0.5
        s.pushes = (0..<100).map { i in FacePush(x: 0.4 + 0.002 * Float(i), y: 0.5 + 0.05 * sin(Float(i) / 9), r: 0.06, dx: 0.005, dy: 0.002) }
        let o = ops([face()], [s]), first = o.firstIndex { $0.kind == 2 }!
        XCTAssertEqual(o.filter { $0.kind == 2 }.count, 100)
        XCTAssertTrue(o[first...].allSatisfy { $0.kind == 2 || $0.kind == 6 }, "Pushes and their markers come last")
        var run: [WarpOp] = []
        for op in o[first...] {
            if op.kind == 2 { run.append(op); continue }
            XCTAssertEqual(Int(op.pad), run.count, "A marker counts the pushes before it")
            XCTAssertTrue(run.allSatisfy { simd_length($0.c - op.c) + $0.r <= op.r }, "and its circle holds them")
            run = []
        }
        XCTAssertTrue(run.isEmpty, "Every push has a marker after it")
    }

    // MARK: Half-hidden bodies

    private func body(neck: CGPoint?, shoulders: (CGPoint?, CGPoint?), hips: (CGPoint?, CGPoint?), knees: (CGPoint?, CGPoint?) = (nil, nil), root: CGPoint? = nil) -> BodyGeometry {
        BodyGeometry(neck: neck, shoulders: shoulders, hips: hips, knees: knees, ankles: (nil, nil), root: root)
    }

    func testAHiddenHipIsntTakenForThePhotosCorner() throws {
        // The right hip is hidden, so Vision's pelvis is halfway between the left one and the photo's corner.
        let b = try XCTUnwrap(BodyAnalyzer.completed(body(neck: CGPoint(x: 0.5, y: 0.2), shoulders: (CGPoint(x: 0.56, y: 0.2), CGPoint(x: 0.44, y: 0.2)),
                                                          hips: (CGPoint(x: 0.54, y: 0.55), nil), knees: (CGPoint(x: 0.54, y: 0.75), nil), root: CGPoint(x: 0.27, y: 0.275))))
        XCTAssertEqual(b.hips.1!.x, 0.46, accuracy: 0.001, "Mirrored below the shoulders")
        XCTAssertEqual(b.hips.1!.y, 0.55, accuracy: 0.001)
        for shape in [BodyShape(waist: 1), BodyShape(legs: 1)] {
            let o = BodyAnalyzer.ops(bodies: [b], shape: shape, width: side, height: side)
            XCTAssertFalse(o.isEmpty)
            XCTAssertTrue(o.allSatisfy { $0.r < 200 && $0.c.x > 400 && $0.c.x < 600 }, "Only the person moves")
        }
    }

    func testAHiddenShoulderDoesntMoveTheNeck() throws {
        let b = try XCTUnwrap(BodyAnalyzer.completed(body(neck: CGPoint(x: 0.25, y: 0.1), shoulders: (nil, CGPoint(x: 0.5, y: 0.2)),
                                                          hips: (nil, CGPoint(x: 0.46, y: 0.55)), root: CGPoint(x: 0.23, y: 0.275))))
        XCTAssertEqual(b.hips.0!.x, 0.54, accuracy: 0.001)
        XCTAssertNil(b.neck)
    }

    func testAHipFarFromTheTorsoIsDropped() throws {
        let b = try XCTUnwrap(BodyAnalyzer.completed(body(neck: CGPoint(x: 0.5, y: 0.3), shoulders: (CGPoint(x: 0.55, y: 0.3), CGPoint(x: 0.45, y: 0.3)),
                                                          hips: (CGPoint(x: 0.95, y: 0.4), nil), root: CGPoint(x: 0.475, y: 0.2))))
        XCTAssertTrue(b.hipsFromShoulders, "The waist comes from the shoulders instead")
        XCTAssertLessThan(abs(b.hips.0!.x - b.hips.1!.x), 0.15)
    }
}
