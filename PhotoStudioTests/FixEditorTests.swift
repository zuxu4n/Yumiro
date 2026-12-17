import XCTest
import UIKit
@testable import PhotoStudio

/// The editor screens' fixes from the full test of 2026-12-16.
@MainActor
final class FixEditorTests: XCTestCase {
    private func photo(_ w: Int, _ h: Int) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format).image { c in
            for y in stride(from: 0, to: h, by: max(1, h / 8)) {
                UIColor(hue: CGFloat(y) / CGFloat(h), saturation: 0.4, brightness: 0.7, alpha: 1).setFill()
                c.fill(CGRect(x: 0, y: y, width: w, height: h))
            }
        }
        return try XCTUnwrap(image.pngData())
    }

    private func face(_ x: CGFloat, _ y: CGFloat, width: CGFloat = 0.2, height: CGFloat = 0.2) -> FaceGeometry {
        FaceGeometry(box: CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height), contour: [], leftEye: [], rightEye: [],
                     leftBrow: [], rightBrow: [], outerLips: [], nose: [])
    }

    func testPaintedAreaFollowsThePhotoToAnotherSize() async throws {
        let model = EditorModel()
        await model.load(data: try photo(80, 120))
        model.healMode = .brush
        model.paint(to: CGPoint(x: 20, y: 30), erase: false)
        model.endStroke()
        XCTAssertEqual(model.selection.count, 80 * 120)

        let larger = try XCTUnwrap(model.working).scaled(toWidth: 160, height: 240)
        await model.setWorking(larger, redetectFaces: false)

        XCTAssertEqual(model.previewSize, CGSize(width: 160, height: 240))
        XCTAssertEqual(model.selection.count, 160 * 240, "Remove and Add shadow read the painted area at the photo's size.")
        XCTAssertGreaterThan(model.selection[60 * 160 + 40], 127)
        XCTAssertEqual(model.selection[200 * 160 + 120], 0)
        model.close()
    }

    func testRemovingAPersonForgetsOnlyTheirFaceAndUndoBringsItBack() async throws {
        let model = EditorModel()
        await model.load(data: try photo(100, 100))
        model.showFaces([face(0.25, 0.5), face(0.75, 0.5)])
        model.selectFace(at: CGPoint(x: 75, y: 50))
        model.makeupLips = 0.8
        model.selectFace(at: CGPoint(x: 25, y: 50))
        model.makeupLips = 0.3
        let before = model.undoStep(.whole(try XCTUnwrap(model.working)))
        model.pushUndo(before)

        model.forgetFaces { $0.x < 0.5 }

        XCTAssertEqual(model.faceCount, 1)
        XCTAssertEqual(model.makeupLips, 0.8, "The person who stays keeps their own makeup.")
        await model.undo()
        XCTAssertEqual(model.faceCount, 2)
        XCTAssertEqual(model.makeupLips, 0.3)
        model.forgetFaces { hypot($0.x - 0.25, $0.y - 0.5) < 0.03 }
        XCTAssertEqual(model.faceCount, 2, "Removing a spot on a face keeps the face.")
        model.close()
    }

    func testUndoingEverythingIsNotAnEdit() async throws {
        let model = EditorModel()
        await model.load(data: try photo(40, 40))
        model.sliderEditing(true)
        model.adjust.brightness = 0.5
        model.sliderEditing(false)
        XCTAssertTrue(model.edited)
        await model.undo()
        XCTAssertFalse(model.edited, "Back at the opened photo, closing has nothing to ask.")
        await model.redo()
        XCTAssertTrue(model.edited)
        model.close()
    }

    func testPickingAStyleAtZeroIsNotAStep() async throws {
        let model = EditorModel()
        await model.load(data: try photo(40, 40))
        model.showFaces([face(0.5, 0.5)])
        model.setLinerStyle(.bold)
        model.setHairShade(.copper)
        XCTAssertEqual(model.linerStyle, .bold)
        XCTAssertEqual(model.hairShade, .copper)
        XCTAssertFalse(model.canUndo)
        XCTAssertFalse(model.edited)

        model.makeupLiner = 0.5
        model.setLinerStyle(.natural)
        XCTAssertTrue(model.canUndo)
        model.close()
    }

    func testEveryPhotoStartsWithEnhancesOwnStrengthAndNoPeople() async throws {
        let model = EditorModel()
        await model.load(data: try photo(40, 40))
        model.enhanceStrength = 0.2
        model.people = (model.workingVersion, [[255]])
        await model.load(data: try photo(60, 40))
        XCTAssertEqual(model.enhanceStrength, model.enhanceStrengthDefault)
        XCTAssertTrue(model.knownPeople.isEmpty, "People from the last photo must not be outlined on this one.")
        model.close()
    }

    func testLargePhotoSaysItGetsSmaller() async throws {
        let model = EditorModel()
        await model.load(data: try photo(5200, 3000))
        XCTAssertEqual(model.working?.width, 4032)
        XCTAssertTrue(model.info.contains("15 MP"), model.info)
        XCTAssertTrue(model.info.contains("9 MP"), model.info)
        await model.load(data: try photo(400, 300))
        XCTAssertEqual(model.info, "")
        model.close()
    }

    func testWarpRubbedBackAndForthLeavesTheFaceAlone() async throws {
        let model = EditorModel()
        await model.load(data: try photo(200, 200))
        model.showFaces([face(0.5, 0.5, width: 0.6, height: 0.6)])
        let start = CGPoint(x: 100, y: 100)
        XCTAssertTrue(model.beginReshape(at: start))
        for k in 0...200 { model.moveReshape(to: CGPoint(x: 100 + 30 * sin(Double(k) * 0.2), y: 100)) }
        model.moveReshape(to: start)
        model.endReshape()
        XCTAssertFalse(model.selectedHasPushes)

        XCTAssertTrue(model.beginReshape(at: start))
        for k in 0...30 { model.moveReshape(to: CGPoint(x: 100 + k, y: 100)) }
        model.endReshape()
        XCTAssertTrue(model.selectedHasPushes)
        model.close()
    }

    func testTapPicksTheNearestFaceInPixelsOnATallPhoto() async throws {
        let model = EditorModel()
        await model.load(data: try photo(100, 300))
        // Two overlapping boxes: the tap is 15 px from the first face's middle and 24 px from the second's.
        model.showFaces([face(0.5, 0.5, width: 0.8, height: 0.4), face(0.64, 0.4333, width: 0.8, height: 0.4)])
        model.selectFace(at: CGPoint(x: 64, y: 154))
        XCTAssertEqual(model.selectedFace, 0)
        model.close()
    }
}
