import XCTest
@testable import PhotoStudio

final class CanvasZoomTests: XCTestCase {
    private let view = CGSize(width: 400, height: 600), picture = CGSize(width: 1080, height: 1920)

    /// The point of the canvas at zoom 1 that is under `p` on screen.
    private func under(_ p: CGPoint, _ z: CanvasZoom) -> CGPoint {
        CGPoint(x: (p.x - view.width / 2 - z.pan.width) / z.zoom, y: (p.y - view.height / 2 - z.pan.height) / z.zoom)
    }

    func testThePictureStaysUnderTheFingers() {
        var z = CanvasZoom()
        let from = CGPoint(x: 230, y: 250), to = CGPoint(x: 215, y: 280)
        let before = under(from, z)
        _ = z.twoFingers(0, .began, from, 1, view: view, picture: picture)
        _ = z.twoFingers(1, .began, from, nil, view: view, picture: picture)
        _ = z.twoFingers(0, .changed, to, 3, view: view, picture: picture)
        _ = z.twoFingers(1, .changed, to, nil, view: view, picture: picture)
        XCTAssertEqual(z.zoom, 3, accuracy: 0.001)
        XCTAssertEqual(under(to, z).x, before.x, accuracy: 0.01)
        XCTAssertEqual(under(to, z).y, before.y, accuracy: 0.01)
        XCTAssertFalse(z.twoFingers(0, .ended, to, 3, view: view, picture: picture), "The two-finger pan is still going")
        XCTAssertTrue(z.twoFingers(1, .ended, to, nil, view: view, picture: picture))
        XCTAssertFalse(z.pinching)
    }

    func testZoomStopsAtItsLimitsAndAHardlyZoomedPictureFitsAgain() {
        var z = CanvasZoom()
        let c = CGPoint(x: 200, y: 300)
        func pinch(_ scale: CGFloat) {
            _ = z.twoFingers(0, .began, c, 1, view: view, picture: picture)
            _ = z.twoFingers(0, .changed, c, scale, view: view, picture: picture)
            if z.twoFingers(0, .ended, c, scale, view: view, picture: picture) { z.settle(view: view, picture: picture) }
        }
        pinch(40)
        XCTAssertEqual(z.zoom, CanvasZoom.most)
        pinch(0.001)
        XCTAssertEqual(z.zoom, 1)
        XCTAssertEqual(z.pan, .zero)
        pinch(1.04)
        XCTAssertEqual(z.zoom, 1)
    }

    func testOneFingerMovesOnlyAZoomedPictureAndNotPastItsEdges() {
        var z = CanvasZoom()
        z.drag(by: CGSize(width: 50, height: 50), view: view, picture: picture)
        XCTAssertEqual(z.pan, .zero)
        _ = z.twoFingers(0, .began, CGPoint(x: 200, y: 300), 1, view: view, picture: picture)
        _ = z.twoFingers(0, .changed, CGPoint(x: 200, y: 300), 2, view: view, picture: picture)
        _ = z.twoFingers(0, .ended, CGPoint(x: 200, y: 300), 2, view: view, picture: picture)
        z.drag(by: CGSize(width: 10, height: -10), view: view, picture: picture)
        z.drag(by: CGSize(width: 40, height: -30), view: view, picture: picture)
        XCTAssertEqual(z.pan, CGSize(width: 30, height: -20), "It starts from where the finger was when the drag began to move it")
        z.drag(by: CGSize(width: 4000, height: -4000), view: view, picture: picture)
        // Fitted, this picture is 337.5 x 600, so at 2x it's 675 x 1200 in a 400 x 600 canvas.
        XCTAssertEqual(z.pan.width, 137.5, accuracy: 0.01)
        XCTAssertEqual(z.pan.height, -300, accuracy: 0.01)
        z.endDrag()
        // The canvas's left edge is now at the picture's left edge, and its middle a quarter of the way up from the bottom.
        let at = z.place(CGPoint(x: 0, y: 300), view: view, picture: picture)
        XCTAssertEqual(at.x, 0, accuracy: 0.001)
        XCTAssertEqual(at.y, 0.75, accuracy: 0.001)
        z.fit()
        XCTAssertFalse(z.zoomed)
        XCTAssertEqual(z.pan, .zero)
    }
}
