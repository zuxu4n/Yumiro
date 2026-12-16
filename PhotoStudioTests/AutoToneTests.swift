import XCTest
import CoreImage
@testable import PhotoStudio

final class AutoToneTests: XCTestCase {
    /// A dim, slightly blue gradient.
    private func dimPhoto() -> RGBAImage {
        var img = RGBAImage(width: 64, height: 64)
        for y in 0..<64 {
            for x in 0..<64 {
                let v = 20 + (x + y) / 2
                let i = (y * 64 + x) * 4
                img.pixels[i] = UInt8(v); img.pixels[i + 1] = UInt8(v + 2); img.pixels[i + 2] = UInt8(v + 6)
            }
        }
        return img
    }

    func testAutoBrightensADimPhotoAndCountsAsAnEdit() {
        let t = AutoTone.analyse(dimPhoto())
        XCTAssertGreaterThan(t.scale.y, 1, "A dim photo is stretched brighter")
        XCTAssertLessThan(t.gamma, 1, "and its mid-tones lifted")
        XCTAssertLessThan(t.scale.z, t.scale.x, "and its blue cast partly taken out")

        var a = Adjustments()
        XCTAssertTrue(a.isOff)
        a.auto = Adjustments.autoStart
        XCTAssertFalse(a.isOff)
        XCTAssertEqual(AdjustTool.auto.label(a.auto), "70")
        XCTAssertEqual(AdjustTool.auto.reset(a).auto, 0)
    }

    func testAVideosFadeFromBlackDoesNotChangeItsAuto() throws {
        let frame = dimPhoto().cgImage()
        var dark = RGBAImage(width: 64, height: 64)
        for i in stride(from: 0, to: dark.pixels.count, by: 4) { for c in 0..<3 { dark.pixels[i + c] = 2 } }
        let black = dark.cgImage()

        let plain = try XCTUnwrap(AutoTone.analyse([frame, frame, frame]))
        XCTAssertEqual(AutoTone.analyse([black, frame, frame, frame]), plain)
        XCTAssertNotNil(AutoTone.analyse([black, black]), "A video that's dark all through still gets a change.")
        XCTAssertNil(AutoTone.analyse([CGImage]()))
    }

    func testAutoAtZeroChangesNothing() {
        let img = CIImage(color: CIColor(red: 0.3, green: 0.4, blue: 0.5)).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        let t = AutoTone.analyse(dimPhoto())
        XCTAssertEqual(t.apply(img, strength: 0), img)
    }
}
