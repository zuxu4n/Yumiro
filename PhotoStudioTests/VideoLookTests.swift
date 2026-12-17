import AVFoundation
import XCTest
@testable import PhotoStudio

final class VideoLookTests: XCTestCase {
    func testExportSettingsAreIndependentOfPreviewAndComparison() {
        let preview = LookBox()
        preview.looks[0].smooth = 0.65
        preview.looks[1].eyes = 0.25
        preview.adjust.crop = .square
        preview.adjust.turns = 1
        preview.comparing = true

        preview.autoTone = AutoTone(gamma: 0.8)

        let export = LookBox(looks: preview.looks, roster: preview.roster, adjust: preview.adjust, autoTone: preview.autoTone)
        let expectedLooks = preview.looks
        let expectedAdjust = preview.adjust
        preview.looks = VideoLooks()
        preview.adjust = Adjustments()
        preview.autoTone = nil
        preview.comparing = false

        XCTAssertFalse(export.comparing, "Hold to compare must never remove effects from an export.")
        XCTAssertEqual(export.looks, expectedLooks)
        XCTAssertEqual(export.adjust, expectedAdjust)
        XCTAssertEqual(export.autoTone, AutoTone(gamma: 0.8), "The saved video needs the Auto that was previewed.")
    }

    func testFaceLinesFollowTheFrameOnScreenAndStayOutOfExports() {
        func lines(_ t: Double, _ x: CGFloat) -> FaceLines {
            FaceLines(time: t, size: CGSize(width: 720, height: 1280), faces: [
                FaceLines.Face(id: 0, box: CGRect(x: x, y: 0.4, width: 0.2, height: 0.2), curves: [[CGPoint(x: x, y: 0.4), CGPoint(x: x, y: 0.6)]])])
        }
        let box = LookBox()
        box.record(lines(0, 0.1))
        XCTAssertNil(box.lines(at: 0), "Nothing is kept when no lines are wanted, as in an export.")

        box.guideView = CGSize(width: 390, height: 560)
        box.record(lines(1.0, 0.2))
        box.record(lines(1.1, 0.3))   // drawn ahead of time
        XCTAssertEqual(box.lines(at: 1.05), lines(1.0, 0.2))
        box.record(lines(1.0, 0.4))   // the paused frame, drawn again after a slider moved
        XCTAssertEqual(box.lines(at: 1.0), lines(1.0, 0.4))
        XCTAssertNil(box.lines(at: 3), "Lines from long before must not linger.")

        box.guideView = nil
        XCTAssertNil(box.lines(at: 1.05))
        XCTAssertNil(LookBox(looks: box.looks, adjust: box.adjust).guideView)
    }

    func testEveryFaceSliderIsInOnePlaceWithItsOwnName() {
        XCTAssertEqual(FaceArea.allCases.map(\.rawValue), ["Face", "Jaw", "Nose", "Eyes", "Mouth", "Eyebrows"])
        let shown = FaceArea.allCases.flatMap(\.features)
        XCTAssertEqual(shown.count, FaceFeature.allCases.count)
        XCTAssertEqual(Set(shown), Set(FaceFeature.allCases))
        for a in FaceArea.allCases {
            XCTAssertEqual(Set(a.subtabs).count, a.subtabs.count, "\(a.rawValue) has two sliders with one name")
        }
    }

    /// The photo and video editors share the Face panel but keep the values in different places.
    @MainActor func testEveryFaceSliderMeansTheSameOnPhotosAndVideos() {
        for a in FaceArea.allCases {
            for option in a.subtabs {
                guard let f = a.feature(option) else { XCTFail("\(a.rawValue) › \(option) has no slider"); continue }
                XCTAssertEqual(f.title, option)
                let model = EditorModel()
                model[keyPath: f.value] = 0.5
                var shape = FaceShape()
                shape[keyPath: f.shape] = 0.5
                XCTAssertEqual(model.sliderShape(keeping: FaceShape()), shape, "\(a.rawValue) › \(option)")
            }
        }
    }

    func testEveryFaceSliderMovesTheFaceBothWays() {
        // A plain face-like cloud of points is enough: each slider must make handles, towards each end it offers.
        let mesh = (0..<478).map { i -> CGPoint in
            let angle = Double(i) * 2.4, r = 0.2 * (Double(i) / 478).squareRoot()
            return CGPoint(x: 0.5 + r * cos(angle), y: 0.5 + r * sin(angle))
        }
        let face = LiveFaceTracker.geometry(mesh: mesh, depth: [CGFloat](repeating: 0, count: 478))
        for f in FaceFeature.allCases where f != .position {
            for end in [f.range.lowerBound, f.range.upperBound] where end != 0 {
                var look = LiveLook()
                look.shape[keyPath: f.shape] = end
                let plan = LiveRenderer.plan(faces: [face], look: look, width: 400, height: 400, frame: RGBAImage(width: 400, height: 400))
                XCTAssertFalse(plan.ops.isEmpty, "\(f.rawValue) at \(end) does nothing")
            }
        }
    }

    @MainActor func testStripAsksAgainForFramesItWasRefusedAndNeverShowsAGap() async {
        func picture(_ w: Int) -> CGImage { RGBAImage(width: w, height: 1).cgImage() }   // the width says which frame it is
        let strip = StripFrames()
        var asked: [[Int]] = []
        await strip.load(count: 8, pause: 0.01) { places, got in
            asked.append(places)
            // Refuse the second half twice, as when the player takes the decoder.
            for i in places where i < 4 || asked.count > 2 { got(i, picture(i + 1)) }
            if asked.count == 1 { XCTAssertEqual((0..<8).map { strip.image(at: $0)?.width }, [1, 2, 3, 4, 4, 4, 4, 4]) }
        }
        XCTAssertEqual(asked, [Array(0..<8), [4, 5, 6, 7], [4, 5, 6, 7]])
        XCTAssertTrue(strip.missing.isEmpty)
        XCTAssertEqual((0..<8).map { strip.image(at: $0)?.width }, Array(1...8))
    }

    // MARK: Adjust on a real video

    /// A mid-grey video of `seconds` at 30 fps.
    private func greyMovie(seconds: Double = 2) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("grey-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let w = 320, h = 240
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                                                                           AVVideoWidthKey: w, AVVideoHeightKey: h])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for i in 0..<Int(seconds * 30) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &pb)
            let b = try XCTUnwrap(pb)
            CVPixelBufferLockBaseAddress(b, [])
            memset(CVPixelBufferGetBaseAddress(b), 110, CVPixelBufferGetDataSize(b))
            CVPixelBufferUnlockBaseAddress(b, [])
            adaptor.append(b, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return url
    }

    /// The green value in the middle of the newest frame the player has drawn, waiting for one that passes `until`.
    @MainActor private func middle(_ out: AVPlayerItemVideoOutput, _ item: AVPlayerItem, until: (Int) -> Bool) async throws -> Int? {
        var last: Int?
        for _ in 0..<60 {
            if let pb = out.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil) {
                CVPixelBufferLockBaseAddress(pb, .readOnly)
                let p = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
                let v = Int(p[CVPixelBufferGetHeight(pb) / 2 * CVPixelBufferGetBytesPerRow(pb) + CVPixelBufferGetWidth(pb) / 2 * 4 + 1])
                CVPixelBufferUnlockBaseAddress(pb, .readOnly)
                last = v
                if until(v) { return v }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        return last
    }

    @MainActor func testBrightnessShowsWhilePlayingAndPaused() async throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("The simulator's player can't run a custom compositor (error -12784). Run this on an iPhone.")
        #else
        let url = try await greyMovie(seconds: 8)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url), box = LookBox()
        let item = AVPlayerItem(asset: asset)
        item.videoComposition = try await VideoLook.composition(for: asset, box: box)
        let out = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(out)
        let player = AVPlayer(playerItem: item)
        player.play()
        for _ in 0..<100 where item.status == .unknown { try await Task.sleep(for: .milliseconds(100)) }
        let first = try await middle(out, item) { $0 > 0 }
        let base = try XCTUnwrap(first)

        box.adjust.brightness = 1
        let playing = try await middle(out, item) { $0 > base + 15 }
        XCTAssertGreaterThan(playing ?? 0, base + 15, "Brightness must show while the video plays.")

        player.pause()
        try await Task.sleep(for: .milliseconds(300))
        box.adjust.brightness = -1
        let time = player.currentTime().seconds
        VideoLook.redraw(item)
        let paused = try await middle(out, item) { $0 < base - 15 }
        XCTAssertLessThan(paused ?? 255, base - 15, "Brightness must show on the paused frame.")
        XCTAssertEqual(player.currentTime().seconds, time, accuracy: 0.02, "Redrawing must not move the paused frame.")
        #endif
    }

    /// Draws frames straight through the compositor, as the export does.
    func testBrightnessChangesComposedFrames() async throws {
        let url = try await greyMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        func green(_ adjust: Adjustments) async throws -> Int {
            let g = AVAssetImageGenerator(asset: asset)
            g.videoComposition = try await VideoLook.composition(for: asset, box: LookBox(adjust: adjust))
            g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
            let cg = try await g.image(at: CMTime(value: 15, timescale: 30)).image
            let img = RGBAImage(cgImage: cg, exactWidth: cg.width, exactHeight: cg.height)
            return Int(img.pixels[(img.height / 2 * img.width + img.width / 2) * 4 + 1])
        }
        var up = Adjustments(), down = Adjustments()
        up.brightness = 1; down.brightness = -1
        let base = try await green(Adjustments()), light = try await green(up), dark = try await green(down)
        XCTAssertGreaterThan(light, base + 15)
        XCTAssertLessThan(dark, base - 15)
    }
}
