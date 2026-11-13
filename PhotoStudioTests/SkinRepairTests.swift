import XCTest
import CoreGraphics
@testable import PhotoStudio

/// Retouch › Skin on a drawn face: plain skin with one red spot on a cheek.
final class SkinRepairTests: XCTestCase {
    private let size = 400

    /// A face filling the middle of the image, with Vision-style landmarks (normalised, top-left origin).
    private func face() -> FaceGeometry {
        func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat, from a0: CGFloat, to a1: CGFloat, _ n: Int) -> [CGPoint] {
            (0..<n).map { i in
                let a = a0 + (a1 - a0) * CGFloat(i) / CGFloat(n - 1)
                return CGPoint(x: cx + rx * cos(a), y: cy + ry * sin(a))
            }
        }
        return FaceGeometry(box: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.6),
                            contour: ellipse(0.5, 0.45, 0.25, 0.4, from: 0, to: .pi, 17),
                            leftEye: ellipse(0.38, 0.42, 0.05, 0.02, from: 0, to: 2 * .pi, 8),
                            rightEye: ellipse(0.62, 0.42, 0.05, 0.02, from: 0, to: 2 * .pi, 8),
                            leftBrow: [CGPoint(x: 0.32, y: 0.36), CGPoint(x: 0.38, y: 0.35), CGPoint(x: 0.44, y: 0.36)],
                            rightBrow: [CGPoint(x: 0.56, y: 0.36), CGPoint(x: 0.62, y: 0.35), CGPoint(x: 0.68, y: 0.36)],
                            outerLips: ellipse(0.5, 0.7, 0.07, 0.025, from: 0, to: 2 * .pi, 10),
                            nose: ellipse(0.5, 0.57, 0.04, 0.02, from: 0, to: 2 * .pi, 8))
    }

    /// Skin-coloured image with a soft red, darker spot centred at `spot` (pixels).
    private func photo(spot: CGPoint) -> RGBAImage {
        var img = RGBAImage(width: size, height: size)
        for y in 0..<size {
            for x in 0..<size {
                let d2 = Double((CGFloat(x) - spot.x) * (CGFloat(x) - spot.x) + (CGFloat(y) - spot.y) * (CGFloat(y) - spot.y))
                let k = exp(-d2 / (2 * 3.0 * 3.0))
                let i = (y * size + x) * 4
                img.pixels[i] = UInt8(210 - 25 * k)
                img.pixels[i + 1] = UInt8(165 - 70 * k)
                img.pixels[i + 2] = UInt8(140 - 55 * k)
            }
        }
        return img
    }

    private func luma(_ img: RGBAImage, _ x: Int, _ y: Int) -> Float {
        let i = (y * img.width + x) * 4
        return (0.299 * Float(img.pixels[i]) + 0.587 * Float(img.pixels[i + 1]) + 0.114 * Float(img.pixels[i + 2])) / 255
    }

    func testBlemishesFillASpotAndLeaveCleanSkin() throws {
        let spot = CGPoint(x: 150, y: 240)   // left cheek
        let img = photo(spot: spot)
        var r = FaceRetouch()
        r.blemish = 1
        let corr = try XCTUnwrap(SkinRepair.corrections(img, faces: [face()], retouch: [r]))
        let at = (Int(spot.y) * size + Int(spot.x)) * 4
        let deficit = luma(img, 200, 300) - luma(img, Int(spot.x), Int(spot.y))
        XCTAssertGreaterThan(corr[at], deficit * 0.6, "The spot's centre should be lifted most of the way to the skin around it")
        XCTAssertLessThan(corr[at + 2], 0, "The spot's redness should be taken out")
        let far = (300 * size + 260) * 4
        XCTAssertEqual(corr[far], 0, accuracy: 0.002, "Clean skin away from the spot stays as it is")

        let out = Retouch.apply(img, faces: [face()], retouch: [r])
        XCTAssertLessThan(abs(luma(out, Int(spot.x), Int(spot.y)) - luma(out, 200, 300)), deficit * 0.4)
    }

    func testSlidersAtZeroLeaveThePhotoAlone() {
        let img = photo(spot: CGPoint(x: 150, y: 240))
        XCTAssertNil(SkinRepair.corrections(img, faces: [face()], retouch: [FaceRetouch()]))
        let out = Retouch.apply(img, faces: [face()], retouch: [FaceRetouch()])
        XCTAssertEqual(out.pixels, img.pixels)
    }
}
