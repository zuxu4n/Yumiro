import XCTest
import SwiftUI
import CoreImage
import ImageIO
import UIKit
import UniformTypeIdentifiers
@testable import PhotoStudio

/// Contrast, flips, Reset Rotate, crops of very long pictures, see-through pictures and the details a saved photo keeps.
final class FixAdjustTests: XCTestCase {
    /// A picture drawn pixel by pixel.
    private func picture(_ w: Int, _ h: Int, _ colour: (Int, Int) -> (Int, Int, Int)) -> RGBAImage {
        var img = RGBAImage(width: w, height: h)
        for y in 0..<h {
            for x in 0..<w {
                let c = colour(x, y), i = (y * w + x) * 4
                img.pixels[i] = UInt8(c.0); img.pixels[i + 1] = UInt8(c.1); img.pixels[i + 2] = UInt8(c.2)
            }
        }
        return img
    }

    private func shown(_ img: RGBAImage, _ a: Adjustments) -> RGBAImage { RGBAImage(cgImage: a.apply(img.cgImage())) }

    private func mirrored(_ img: RGBAImage, across: Bool) -> RGBAImage {
        picture(img.width, img.height) { x, y in
            let i = ((across ? y : img.height - 1 - y) * img.width + (across ? img.width - 1 - x : x)) * 4
            return (Int(img.pixels[i]), Int(img.pixels[i + 1]), Int(img.pixels[i + 2]))
        }
    }

    /// The mean difference of two pictures, 0...255, or 255 when their sizes differ.
    private func difference(_ a: RGBAImage, _ b: RGBAImage) -> Double {
        guard a.width == b.width, a.height == b.height else { return 255 }
        return Double(zip(a.pixels, b.pixels).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.pixels.count)
    }

    // MARK: Contrast

    func testContrastIsStrongButKeepsShadowsAndHighlights() {
        let ramp = picture(256, 4) { x, _ in (x, x, x) }
        func greys(_ contrast: Float) -> [Int] {
            var a = Adjustments()
            a.contrast = contrast
            let o = shown(ramp, a)
            return (0..<256).map { Int(o.pixels[(256 + $0) * 4]) }
        }
        let same = greys(0), more = greys(1), less = greys(-1)
        XCTAssertEqual(same, Array(0..<256), "None changes nothing")
        for g in [more, less, greys(0.5), greys(-0.5)] {
            XCTAssertEqual(Double(g[128]), 128, accuracy: 2, "Middle grey stays")
            XCTAssertTrue(zip(g, g.dropFirst()).allSatisfy { $0 <= $1 }, "No grey overtakes a lighter one")
        }
        XCTAssertEqual(more[0], 0)
        XCTAssertEqual(more[255], 255)
        XCTAssertGreaterThan(more[16], 2, "Deep shadows don't turn black")
        XCTAssertLessThan(more[239], 253, "nor highlights white")
        XCTAssertLessThan(more[64], 50)
        XCTAssertGreaterThan(more[192], 206)
        XCTAssertLessThan(less[0], 26, "Black stays dark")
        XCTAssertGreaterThan(less[255], 229, "and white light")
        XCTAssertGreaterThan(less[64], 78)
        XCTAssertLessThan(less[192], 178)
    }

    // MARK: Flips

    /// Darker to the right and lighter downwards, with a block in one corner, so any wrong turn or tilt shows.
    private func scene(_ w: Int, _ h: Int) -> RGBAImage {
        picture(w, h) { x, y in x < w / 4 && y < h / 5 ? (250, 20, 20) : (230 - 180 * x / w, 40 + 180 * y / h, 120) }
    }

    func testFlipMirrorsWhatIsShown() {
        let photo = scene(120, 80)
        let crops: [(CropRatio, CGRect?)] = [(.original, nil), (.square, nil), (.free, CGRect(x: 0.1, y: 0.2, width: 0.4, height: 0.5))]
        for turns in 0..<4 {
            for before in 0..<4 {
                for straighten: Float in [0, 0.4, -1] {
                    for (crop, rect) in crops {
                        var a = Adjustments()
                        a.turns = turns
                        a.flipped = before % 2 == 1
                        a.flippedV = before > 1
                        a.straighten = straighten
                        a.crop = crop
                        a.cropRect = rect
                        let was = shown(photo, a)
                        for across in [true, false] {
                            var b = a
                            b.flip(across: across)
                            XCTAssertLessThan(difference(shown(photo, b), mirrored(was, across: across)), 1,
                                              "\(across ? "Across" : "Up/down") after \(turns) turns, flips \(before), straighten \(straighten), \(crop.rawValue)")
                            b.flip(across: across)
                            XCTAssertLessThan(difference(shown(photo, b), was), 0.5, "A second flip puts it back")
                        }
                    }
                }
            }
        }
    }

    // MARK: Reset Rotate

    func testResetRotateKeepsTheCropsShape() {
        let photo = CGSize(width: 2208, height: 1242)
        var a = Adjustments()
        a.turns = 1
        a.crop = .square
        a.cropRect = Adjustments.dragged(a.cropFrame(for: CGSize(width: 1242, height: 2208)), .move, by: CGVector(dx: 0, dy: -0.1), keepShape: true)
        let size = AdjustTool.rotate.reset(a).outputSize(for: photo)
        XCTAssertEqual(size.width / size.height, 1, accuracy: 0.002)
        XCTAssertTrue(AdjustTool.rotate.reset(a).geometryOff)
    }

    func testResetRotateKeepsTheSamePartAfterAFlip() {
        let part = CGRect(x: 0.1, y: 0.2, width: 0.4, height: 0.5)
        var a = Adjustments()
        a.crop = .free
        a.cropRect = part
        a.flip(across: true)
        a.straighten = 0.3
        let r = AdjustTool.rotate.reset(a)
        XCTAssertTrue(r.geometryOff)
        XCTAssertEqual(r.cropRect!.minX, part.minX, accuracy: 1e-9)
        XCTAssertEqual(r.cropRect!.minY, part.minY, accuracy: 1e-9)
    }

    // MARK: Very long pictures

    func testTheCropFrameStaysOnVeryLongPicturesAndKeepsItsShape() {
        for size in [CGSize(width: 585, height: 6000), CGSize(width: 6000, height: 585), CGSize(width: 1170, height: 12000), CGSize(width: 4032, height: 3024)] {
            for crop in CropRatio.allCases where crop.value != nil {
                var a = Adjustments()
                a.crop = crop
                let full = a.cropFrame(for: size)
                for corner in [CropHandle.side(1, 1), .side(-1, -1), .side(1, -1), .side(-1, 1)] {
                    var f = full
                    for (dx, dy) in [(0.01, 0.0), (-0.3, -0.3), (0.2, -0.1), (0.9, 0.9), (-0.9, -0.9), (0.05, 0.05)] {
                        f = Adjustments.dragged(f, corner, by: CGVector(dx: dx, dy: dy), keepShape: true)
                        XCTAssertTrue(CGRect(x: 0, y: 0, width: 1, height: 1).insetBy(dx: -1e-9, dy: -1e-9).contains(f), "\(size) \(crop.rawValue) \(f)")
                        XCTAssertEqual(f.width * size.width / (f.height * size.height), crop.value!, accuracy: 1e-6)
                    }
                }
                let smaller = Adjustments.dragged(full, .side(1, 1), by: CGVector(dx: -0.9, dy: -0.9), keepShape: true)
                XCTAssertLessThan(smaller.width, full.width * 0.6, "It can be made smaller")
            }
        }
    }

    // MARK: See-through pictures

    func testSeeThroughPicturesOpenOnWhite() throws {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = false
        let png = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 10), format: f).pngData { c in
            UIColor(red: 1, green: 0, blue: 0, alpha: 1).setFill()
            c.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
            UIColor(red: 1, green: 0, blue: 0, alpha: 0.5).setFill()
            c.fill(CGRect(x: 10, y: 0, width: 10, height: 10))
        }
        let ui = try XCTUnwrap(UIImage(data: png))
        for img in [RGBAImage(cgImage: try XCTUnwrap(ui.normalizedCGImage(maxSide: 4032))), RGBAImage(cgImage: try XCTUnwrap(ui.cgImage))] {
            func green(_ x: Int) -> Double { Double(img.pixels[(5 * 30 + x) * 4 + 1]) }
            XCTAssertEqual(green(5), 0, accuracy: 1, "Red stays red")
            XCTAssertEqual(green(15), 128, accuracy: 2, "half of it is pink")
            XCTAssertEqual(green(25), 255, "and nothing is white")
        }
    }

    // MARK: Details

    /// A photo file as a phone writes it, with things that must not be copied.
    private func cameraPhoto(_ type: UTType = .jpeg, offset: String? = "+09:00") -> Data {
        var exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: "2024:03:05 18:07:09", kCGImagePropertyExifExposureTime: 0.008,
                                     kCGImagePropertyExifFNumber: 1.8, kCGImagePropertyExifISOSpeedRatings: [125], kCGImagePropertyExifFocalLength: 6.5,
                                     kCGImagePropertyExifLensModel: "Main lens", kCGImagePropertyExifCameraOwnerName: "Somebody",
                                     kCGImagePropertyExifBodySerialNumber: "SN12345", kCGImagePropertyExifUserComment: "A note"]
        exif[kCGImagePropertyExifOffsetTimeOriginal] = offset
        let all: [CFString: Any] = [kCGImagePropertyOrientation: 6, kCGImagePropertyExifDictionary: exif,
                                    kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Maker", kCGImagePropertyTIFFModel: "Model 1", kCGImagePropertyTIFFArtist: "Somebody"],
                                    kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 35.6, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 139.7, kCGImagePropertyGPSLongitudeRef: "E"]]
        let out = NSMutableData(), dst = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dst, scene(60, 40).cgImage(), all as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dst))
        return out as Data
    }

    private func properties(_ d: Data) -> [CFString: Any] {
        CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(d as CFData, nil)!, 0, nil) as? [CFString: Any] ?? [:]
    }

    private func pixels(_ d: Data) -> RGBAImage { RGBAImage(cgImage: UIImage(data: d)!.cgImage!) }

    func testASavedPhotoKeepsItsDateAndCameraButNothingPrivate() throws {
        let details = PhotoDetails(cameraPhoto())
        XCTAssertEqual(details.taken, ISO8601DateFormatter().date(from: "2024-03-05T18:07:09+09:00"))
        let saved = scene(50, 70).uiImage()
        for picture in [try XCTUnwrap(saved.jpegData(compressionQuality: 0.95)), try XCTUnwrap(saved.pngData())] {
            let out = details.added(to: picture), p = properties(out)
            let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:], tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            XCTAssertEqual(exif[kCGImagePropertyExifDateTimeOriginal] as? String, "2024:03:05 18:07:09")
            XCTAssertEqual(exif[kCGImagePropertyExifOffsetTimeOriginal] as? String, "+09:00")
            XCTAssertEqual(exif[kCGImagePropertyExifLensModel] as? String, "Main lens")
            XCTAssertEqual(exif[kCGImagePropertyExifExposureTime] as? Double ?? 0, 0.008, accuracy: 1e-6)
            XCTAssertEqual(exif[kCGImagePropertyExifFNumber] as? Double ?? 0, 1.8, accuracy: 1e-6)
            XCTAssertEqual(exif[kCGImagePropertyExifISOSpeedRatings] as? [Int], [125])
            XCTAssertEqual(exif[kCGImagePropertyExifFocalLength] as? Double ?? 0, 6.5, accuracy: 1e-6)
            XCTAssertEqual(tiff[kCGImagePropertyTIFFMake] as? String, "Maker")
            XCTAssertEqual(tiff[kCGImagePropertyTIFFModel] as? String, "Model 1")

            XCTAssertEqual(p[kCGImagePropertyOrientation] as? Int ?? 1, 1)
            XCTAssertEqual(p[kCGImagePropertyPixelWidth] as? Int, 50)
            XCTAssertEqual(p[kCGImagePropertyPixelHeight] as? Int, 70)
            XCTAssertNil(p[kCGImagePropertyGPSDictionary])
            for secret in ["Somebody", "SN12345", "A note", "139.7"] { XCTAssertNil(out.range(of: Data(secret.utf8)), "\(secret) must not be in the file") }
            XCTAssertEqual(pixels(out).pixels, pixels(picture).pixels, "The picture isn't compressed again")
            XCTAssertEqual(p[kCGImagePropertyProfileName] as? String, properties(picture)[kCGImagePropertyProfileName] as? String)
        }
    }

    func testPhotosWithoutDetailsAreSavedAsBefore() throws {
        let plain = try XCTUnwrap(scene(20, 10).uiImage().jpegData(compressionQuality: 0.95))
        let none = PhotoDetails(plain)
        XCTAssertNil(none.taken)
        XCTAssertEqual(none.added(to: plain), plain)
        XCTAssertNil(PhotoDetails(Data([1, 2, 3])).taken)
        XCTAssertEqual(PhotoDetails(cameraPhoto()).added(to: Data([1, 2, 3])), Data([1, 2, 3]))
    }

    func testADateWithoutItsTimeZoneIsInThisPhonesOwn() {
        var c = DateComponents()
        (c.year, c.month, c.day, c.hour, c.minute, c.second) = (2024, 3, 5, 18, 7, 9)
        XCTAssertEqual(PhotoDetails(cameraPhoto(offset: nil)).taken, Calendar(identifier: .gregorian).date(from: c))
    }

    /// Picking a tool must not move the row of tools or resize the picture above it.
    @MainActor
    func testEveryAdjustToolTakesTheSameRoom() {
        var edited = Adjustments()
        edited.brightness = 1; edited.auto = 0.7; edited.look = .film; edited.lookAmount = 0.8; edited.straighten = 0.5; edited.turns = 1
        for width: CGFloat in [288, 343, 361, 370, 408] {
            for size in [DynamicTypeSize.small, .large, .xxxLarge] {
                for a in [Adjustments(), edited] {
                    let heights = AdjustTool.allCases.map { t in
                        UIHostingController(rootView: AdjustPanel(adjust: .constant(a), tool: .constant(t)).dynamicTypeSize(size))
                            .sizeThatFits(in: CGSize(width: width, height: 1000)).height
                    }
                    XCTAssertEqual(Set(heights).count, 1, "\(width) pt, \(size): \(heights)")
                    if size <= .large { XCTAssertEqual(heights[0], 160, accuracy: 0.5, "fits the editor's 184 pt panel") }
                }
            }
        }
    }

    func testTheAdjustRowShowsThereIsMore() {
        for row in stride(from: CGFloat(280), through: 1000, by: 1) {
            let w = AdjustPanel<EmptyView>.toolWidth(in: row), seen = row / w
            XCTAssertGreaterThanOrEqual(w, 54)
            XCTAssertTrue(abs(seen - 8) < 0.01 || abs(seen - seen.rounded(.down) - 0.5) < 0.01, "\(row): \(seen)")
            // Between them, the two ends of the row show every tool whole.
            let start = AdjustPanel<EmptyView>.toolsInView(from: 0, width: row), end = AdjustPanel<EmptyView>.toolsInView(from: 8 * w - row, width: row)
            XCTAssertEqual(start.lowerBound, 0); XCTAssertEqual(end.upperBound, 8)
            XCTAssertLessThanOrEqual(end.lowerBound, start.upperBound, "\(row)")
        }
    }
}
