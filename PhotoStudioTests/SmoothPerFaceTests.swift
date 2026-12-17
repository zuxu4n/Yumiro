import XCTest
import UIKit
@testable import PhotoStudio

/// Smooth skin has its own value on each face, in the photo editor, the video editor and the camera (the user, 2026-12-16).
@MainActor
final class SmoothPerFaceTests: XCTestCase {
    /// A round made-up face `r` wide each side of `centre` (fractions of the photo), with no eyes, brows or lips.
    private func face(_ centre: CGPoint, _ r: CGFloat = 0.16) -> FaceGeometry {
        let ring = (0..<16).map { i -> CGPoint in
            let t = CGFloat(i) * .pi / 8
            return CGPoint(x: centre.x + r * cos(t), y: centre.y + r * sin(t))
        }
        return FaceGeometry(box: CGRect(x: centre.x - r, y: centre.y - r, width: 2 * r, height: 2 * r), contour: ring,
                            leftEye: [], rightEye: [], leftBrow: [], rightBrow: [], outerLips: [], nose: [])
    }

    private lazy var two = [face(CGPoint(x: 0.27, y: 0.5)), face(CGPoint(x: 0.73, y: 0.5))]

    /// Skin-coloured noise, so smoothing has something to even out.
    private func noisyPhoto(_ side: Int) -> RGBAImage {
        var img = RGBAImage(width: side, height: side)
        var seed: UInt32 = 7
        for p in 0..<(side * side) {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let n = Int(seed >> 24) % 61 - 30
            img.pixels[p * 4] = UInt8(200 + n / 2); img.pixels[p * 4 + 1] = UInt8(150 + n); img.pixels[p * 4 + 2] = UInt8(120 + n)
            img.pixels[p * 4 + 3] = 255
        }
        return img
    }

    /// How much the pixels in a square about `centre` (fractions) changed, on average.
    private func change(_ a: RGBAImage, _ b: RGBAImage, at centre: CGPoint) -> Double {
        var sum = 0, n = 0
        let cx = Int(centre.x * CGFloat(a.width)), cy = Int(centre.y * CGFloat(a.height)), half = a.width / 20
        for y in (cy - half)...(cy + half) {
            for x in (cx - half)...(cx + half) {
                for c in 0..<3 { sum += abs(Int(a.pixels[(y * a.width + x) * 4 + c]) - Int(b.pixels[(y * a.width + x) * 4 + c])) }
                n += 3
            }
        }
        return Double(sum) / Double(n)
    }

    func testTheMaskIsEachFacesOwnStrength() {
        let off = FaceAnalyzer.skinMask(faces: two, strengths: [1, 0], width: 200, height: 200)
        XCTAssertGreaterThan(off[100 * 200 + 54], 200, "the first face at full strength")
        XCTAssertEqual(off[100 * 200 + 146], 0, "the second face at zero isn't smoothed at all")
        let half = FaceAnalyzer.skinMask(faces: two, strengths: [0.5, 1], width: 200, height: 200)
        XCTAssertEqual(Double(half[100 * 200 + 54]), 127.5, accuracy: 4)
        XCTAssertGreaterThan(half[100 * 200 + 146], 250)
        XCTAssertEqual(FaceAnalyzer.skinMask(faces: two, width: 200, height: 200), FaceAnalyzer.skinMask(faces: two, strengths: [1, 1], width: 200, height: 200),
                       "Retouch's masks, which give no strengths, stay as they were")
    }

    func testOnlyTheFacesWithSmoothAreSmoothed() {
        let img = noisyPhoto(240)
        var shapes = [FaceShape(), FaceShape()]
        shapes[0].smooth = 1
        let out = EditorModel.apply(img, faces: two, shapes: shapes)
        XCTAssertGreaterThan(change(img, out, at: CGPoint(x: 0.27, y: 0.5)), 4, "the first face is smoothed")
        XCTAssertEqual(change(img, out, at: CGPoint(x: 0.73, y: 0.5)), 0, "the second face is left as it was")
        XCTAssertEqual(change(img, EditorModel.apply(img, faces: two, shapes: shapes, smoothing: false), at: CGPoint(x: 0.27, y: 0.5)), 0)

        shapes[1].smooth = 0.3
        let both = EditorModel.apply(img, faces: two, shapes: shapes)
        let strong = change(img, both, at: CGPoint(x: 0.27, y: 0.5)), light = change(img, both, at: CGPoint(x: 0.73, y: 0.5))
        XCTAssertGreaterThan(light, 0.5)
        XCTAssertGreaterThan(strong, light * 1.5, "each face by its own amount")
    }

    private func photoData() throws -> Data {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100)).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        }
        return try XCTUnwrap(image.pngData())
    }

    func testEachFaceKeepsItsOwnSmoothInTheEditor() async throws {
        let model = EditorModel()
        await model.load(data: try photoData())
        model.showFaces(two)
        let size = model.previewSize
        func tap(_ x: CGFloat) { model.selectFace(at: CGPoint(x: x * size.width, y: 0.5 * size.height)) }

        model.tool = .smooth
        model.toolShown(.smooth)
        XCTAssertEqual(model.smooth, model.smoothStart, "Smooth starts at the same value on every face")
        tap(0.73)
        XCTAssertEqual(model.selectedFace, 1, "a tap on a face in Smooth picks it")
        XCTAssertEqual(model.smooth, model.smoothStart)

        model.sliderEditing(true)
        model.smooth = 0.8
        model.sliderEditing(false)
        tap(0.27)
        XCTAssertEqual(model.smooth, model.smoothStart, "the other face keeps its own value")
        tap(0.73)
        XCTAssertEqual(model.smooth, 0.8)
        XCTAssertTrue(model.smoothMoved)
        XCTAssertFalse(model.faceSlidersMoved, "Smooth isn't a Face slider")

        model.resetFaceSliders()
        XCTAssertEqual(model.smooth, 0.8, "the Face tool's Reset all leaves Smooth alone")

        await model.undo()   // the drag (Reset all changed nothing, so it isn't a step)
        XCTAssertEqual(model.selectedFace, 1)
        XCTAssertEqual(model.smooth, model.smoothStart)
        model.close()
    }

    func testTheVideoEditorAndCameraSmoothEachFaceByItsOwn() {
        let frame = noisyPhoto(64)
        var shapes = [FaceShape(), FaceShape()]
        XCTAssertNil(LiveRenderer.plan(faces: two, shapes: shapes, width: 640, height: 640, frame: frame).smoothMask)
        shapes[1].smooth = 0.6
        let plan = LiveRenderer.plan(faces: two, shapes: shapes, width: 640, height: 640, frame: frame)
        let mask = try! XCTUnwrap(plan.smoothMask)
        XCTAssertEqual(plan.strength, 1)
        XCTAssertEqual(mask[plan.maskH / 2 * plan.maskW + Int(0.27 * Double(plan.maskW))], 0)
        XCTAssertEqual(Double(mask[plan.maskH / 2 * plan.maskW + Int(0.73 * Double(plan.maskW))]), 153, accuracy: 4)

        // The camera still smooths everyone the same.
        let camera = LiveRenderer.plan(faces: two, look: LiveLook(smooth: 0.5), width: 640, height: 640, frame: frame)
        let both = try! XCTUnwrap(camera.smoothMask)
        XCTAssertEqual(both[camera.maskH / 2 * camera.maskW + Int(0.27 * Double(camera.maskW))], both[camera.maskH / 2 * camera.maskW + Int(0.73 * Double(camera.maskW))])

        var looks = VideoLooks()
        XCTAssertTrue(looks.isOff)
        looks[3].smooth = 0.2
        XCTAssertFalse(looks.isOff, "a video with one person smoothed has an edit")
    }
}
