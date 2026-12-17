import AVFoundation
import XCTest
@testable import PhotoStudio

/// Videos drawn and saved as they are: their colours, the way up, a late picture, comparing, size and date.
final class FixVideoTests: XCTestCase {
    /// A video of `frames` pictures of 4 x 4 colours at 30 fps, tagged as an ordinary (Rec. 709) one unless `tags` is nil.
    private func movie(_ w: Int = 320, _ h: Int = 240, frames: Int = 12, start: Double = 0, sound: Bool = false, transform: CGAffineTransform = .identity,
                       primaries: String? = AVVideoColorPrimaries_ITU_R_709_2, metadata: [AVMetadataItem] = []) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fix-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.metadata = metadata
        var settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h]
        if let primaries {
            settings[AVVideoColorPropertiesKey] = [AVVideoColorPrimariesKey: primaries, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                                   AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.transform = transform
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for i in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &pb)
            let b = try XCTUnwrap(pb)
            CVPixelBufferLockBaseAddress(b, [])
            let p = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(b)
            for y in 0..<h {
                for x in 0..<w {
                    let place = (y * 4 / h) * 4 + x * 4 / w, at = y * row + x * 4   // 16 colours, each in one place only
                    p[at] = UInt8(30 + place * 12); p[at + 1] = UInt8(70 + place * 8); p[at + 2] = UInt8(210 - place * 10); p[at + 3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(b, [])
            adaptor.append(b, withPresentationTime: CMTime(seconds: start + Double(i) / 30, preferredTimescale: 600))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        return url
    }

    /// A frame as the player shows it, through `box`'s composition or the file's own.
    private func frame(_ url: URL, _ box: LookBox? = nil, at t: Double = 0.2) async throws -> RGBAImage {
        let cg = try await picture(url, box, at: t)
        return RGBAImage(cgImage: cg, exactWidth: cg.width, exactHeight: cg.height)
    }

    /// The same in the video's own numbers: turning strong P3 colours into ordinary ones makes a difference of 1 look like 8.
    private func own(_ url: URL, _ box: LookBox? = nil) async throws -> (label: String?, places: [[Int]]) {
        let cg = try await picture(url, box, at: 0.2)
        return (cg.colorSpace?.name as String?, places(RGBAImage(cgImage: try XCTUnwrap(cg.copy(colorSpace: RGBAImage.colorSpace)))))
    }

    private func picture(_ url: URL, _ box: LookBox?, at t: Double) async throws -> CGImage {
        let asset = AVURLAsset(url: url), g = AVAssetImageGenerator(asset: asset)
        g.appliesPreferredTrackTransform = true
        g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = box == nil ? .positiveInfinity : .zero
        if let box { g.videoComposition = try await VideoLook.composition(for: asset, box: box) }
        return try await g.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
    }

    /// The colours in the middle of `n` x `n` places, from the top left.
    private func places(_ img: RGBAImage, _ n: Int = 4) -> [[Int]] {
        (0..<n * n).map { i in
            let at = ((2 * (i / n) + 1) * img.height / (2 * n) * img.width + (2 * (i % n) + 1) * img.width / (2 * n)) * 4
            return (0..<3).map { Int(img.pixels[at + $0]) }
        }
    }

    private func most(_ a: [[Int]], _ b: [[Int]]) -> Int { zip(a.joined(), b.joined()).map { abs($0 - $1) }.max() ?? 255 }

    func testColoursStayAsTheyWere() async throws {
        for primaries in [AVVideoColorPrimaries_ITU_R_709_2, AVVideoColorPrimaries_P3_D65, nil] {
            let url = try await movie(1280, 720, primaries: primaries), name = primaries ?? "no tags"
            defer { try? FileManager.default.removeItem(at: url) }
            let original = try await own(url), ours = try await own(url, LookBox())
            XCTAssertEqual(ours.label, original.label, name)
            XCTAssertLessThanOrEqual(most(original.places, ours.places), 3, name)
            let compared = LookBox(adjust: { var a = Adjustments(); a.brightness = 1; return a }())
            let bright = try await own(url, compared)
            XCTAssertGreaterThan(most(original.places, bright.places), 20, name)
            compared.comparing = true
            let held = try await own(url, compared)
            XCTAssertLessThanOrEqual(most(original.places, held.places), 3, name)
        }
    }

    func testTurnedAndMirroredVideosAreTheRightWayUp() async throws {
        let w = CGFloat(320), h = CGFloat(240)
        let all: [(CGAffineTransform, CGImagePropertyOrientation)] = [
            (.identity, .up), (CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0), .right),
            (CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h), .down), (CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w), .left),
            (CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0), .upMirrored), (CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h), .downMirrored),
            (CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0), .leftMirrored), (CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: h, ty: w), .rightMirrored)]
        for (t, o) in all {
            XCTAssertEqual(VideoLook.orientation(t), o)
            let url = try await movie(transform: t)
            defer { try? FileManager.default.removeItem(at: url) }
            let original = try await frame(url), ours = try await frame(url, LookBox())
            XCTAssertEqual([ours.width, ours.height], [original.width, original.height], "\(o)")
            XCTAssertLessThanOrEqual(most(places(original), places(ours)), 12, "\(o)")
        }
    }

    func testAPictureThatStartsLateIsShownEarlyAndNeverFails() async throws {
        let url = try await movie(start: 0.3)
        defer { try? FileManager.default.removeItem(at: url) }
        let first = places(try await frame(url, at: 0.3))
        for t in [0, 0.1, 0.35] {
            let ours = places(try await frame(url, LookBox(), at: t))
            XCTAssertLessThanOrEqual(most(first, ours), 12, "At \(t)")
        }
    }

    func testComparingShowsTheWholeOriginalUnstretched() async throws {
        let url = try await movie(480, 240)   // twice as wide as it's high
        defer { try? FileManager.default.removeItem(at: url) }
        let box = LookBox()
        box.adjust.crop = .square
        box.comparing = true
        let shown = try await frame(url, box)
        XCTAssertEqual(shown.width, shown.height)
        // The original fills the middle half of the square; above and below it's black.
        let middle = RGBAImage(cgImage: try XCTUnwrap(shown.cgImage().cropping(to: CGRect(x: 0, y: shown.height / 4, width: shown.width, height: shown.height / 2))))
        let original = places(try await frame(url))
        XCTAssertLessThanOrEqual(most(original, places(middle)), 12)
        XCTAssertLessThan(places(shown, 16)[0].max() ?? 255, 8)
        XCTAssertLessThan(places(shown, 16)[255].max() ?? 255, 8)
    }

    func testABigVideoIsSavedAtItsOwnSizeUpTo4K() async throws {
        let url = try await movie(2160, 1216, frames: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let played = try await VideoLook.composition(for: asset, box: LookBox()), saved = try await VideoLook.export(asset, box: LookBox())
        XCTAssertEqual(played?.renderSize.width, 1920)
        XCTAssertEqual(saved?.videoComposition?.renderSize, CGSize(width: 2160, height: 1216))
    }

    func testASavedVideoKeepsItsDateAndPlace() async throws {
        func item(_ id: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let m = AVMutableMetadataItem()
            m.identifier = id; m.value = value as NSString; m.dataType = kCMMetadataBaseDataType_UTF8 as String
            return m
        }
        let url = try await movie(metadata: [item(.quickTimeMetadataCreationDate, "2024-05-06T07:08:09+0200"), item(.quickTimeMetadataLocationISO6709, "+10.0000+020.0000/"),
                                             item(.quickTimeUserDataLocationISO6709, "+10.0000+020.0000/")])
        defer { try? FileManager.default.removeItem(at: url) }
        let export = try await VideoLook.export(AVURLAsset(url: url), box: LookBox())
        let kept = try XCTUnwrap(export?.metadata)
        let dates = AVMetadataItem.metadataItems(from: kept, filteredByIdentifier: .quickTimeMetadataCreationDate)
        let date = try await dates.first?.load(.stringValue)
        XCTAssertEqual(date, "2024-05-06T07:08:09+0200")
        let values = try await AVURLAsset(url: url).load(.metadata).count
        XCTAssertEqual(kept.count, values)
        XCTAssertTrue(kept.contains { [.quickTimeMetadataLocationISO6709, .quickTimeUserDataLocationISO6709].contains($0.identifier) })
    }

    func testAFaceFoundAfreshIsStillThemButAStrangerIsNot() {
        /// The same for the same `who` and `change`, unlike anything else.
        func colours(_ who: UInt64, change: Float = 0) -> FaceColours {
            func noise(_ s: UInt64) -> [Float] {
                var x = s &* 0x9E3779B97F4A7C15 | 1
                return (0..<1434).map { _ in x ^= x << 13; x ^= x >> 7; x ^= x << 17; return Float(x % 2000) / 1000 - 1 }
            }
            let v = zip(noise(who), noise(99 + who * 1000)).map { $0 + change * $1 }
            return FaceColours(values: v, seen: [Float](repeating: 1, count: 478))
        }
        var roster = FaceRoster(), held: [Int: FaceRoster.Held] = [:]
        XCTAssertEqual(roster.name([(1, colours(1)), (2, colours(2))], held: &held), [0, 1])
        XCTAssertEqual(roster.name([(1, colours(1, change: 2))], held: &held), [0], "Followed while turning away")
        XCTAssertEqual(roster.name([(3, colours(1, change: 2))], held: &held), [0], "Looked for again after a flash")
        XCTAssertEqual(roster.name([(4, colours(3))], held: &held), [2], "A cut to someone else")
        XCTAssertEqual(roster.name([(5, colours(1))], held: &held), [0])
    }
}
