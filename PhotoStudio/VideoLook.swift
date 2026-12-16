import Accelerate
import AVFoundation
import CoreImage
import ImageIO
import Observation

/// The faces in one composed frame, with the lines beside each, in normalised top-left coordinates of a `size` picture.
struct FaceLines: Equatable {
    struct Face: Equatable {
        var id: Int   // the person, in the video's FaceRoster
        var box: CGRect
        var curves: [[CGPoint]]
    }
    var time: Double
    var size: CGSize
    var faces: [Face]   // biggest first

    /// The person whose face holds `p`, with the photo editor's reach: nearest centre first where faces overlap.
    func face(at p: CGPoint) -> Int? {
        func far(_ f: Face) -> CGFloat { hypot(f.box.midX - p.x, f.box.midY - p.y) }
        return faces.filter { $0.box.insetBy(dx: -$0.box.width * 0.15, dy: -$0.box.height * 0.15).contains(p) }.min { far($0) < far($1) }?.id
    }
}

/// Thread-safe settings for a video composition. The preview follows the sliders; an export owns a frozen copy.
final class LookBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _looks = VideoLooks()
    private var _roster = FaceRoster()
    private var _comparing = false
    private var _scrubbing = false
    private var _adjust = Adjustments()
    private var _autoTone: AutoTone?
    private var _guideView: CGSize?
    private var _lines: [FaceLines] = []   // oldest drawn first
    init(looks: VideoLooks = VideoLooks(), roster: FaceRoster = FaceRoster(), adjust: Adjustments = Adjustments(), autoTone: AutoTone? = nil) {
        _looks = looks
        _roster = roster
        _adjust = adjust
        _autoTone = autoTone
    }

    var adjust: Adjustments {
        get { lock.lock(); defer { lock.unlock() }; return _adjust }
        set { lock.lock(); _adjust = newValue; lock.unlock() }
    }
    /// Adjust › Auto's change for this video, the same on every frame.
    var autoTone: AutoTone? {
        get { lock.lock(); defer { lock.unlock() }; return _autoTone }
        set { lock.lock(); _autoTone = newValue; lock.unlock() }
    }
    var looks: VideoLooks {
        get { lock.lock(); defer { lock.unlock() }; return _looks }
        set { lock.lock(); _looks = newValue; lock.unlock() }
    }
    /// Everyone seen in the video so far. An export starts from a copy, so the sliders stay with the same people.
    var roster: FaceRoster { lock.lock(); defer { lock.unlock() }; return _roster }
    /// The people these faces of one frame are.
    func name(_ faces: [(track: Int, colours: FaceColours)], held: inout [Int: FaceRoster.Held]) -> [Int] {
        lock.lock(); defer { lock.unlock() }
        return _roster.name(faces, held: &held)
    }
    var comparing: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _comparing }
        set { lock.lock(); _comparing = newValue; lock.unlock() }
    }

    /// Whether a finger is moving through the video: faces are then followed quickly, and found afresh once it lets go.
    var scrubbing: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _scrubbing }
        set { lock.lock(); _scrubbing = newValue; lock.unlock() }
    }

    // MARK: The lines beside each face. The compositor works them out with the frame and the screen draws them over the
    // player, so they're never part of the picture or a saved video.

    /// The size the video is shown in, in points, or nil when no lines are wanted (an export never sets it).
    var guideView: CGSize? {
        get { lock.lock(); defer { lock.unlock() }; return _guideView }
        set { lock.lock(); _guideView = newValue; if newValue == nil { _lines = [] }; lock.unlock() }
    }

    /// Keeps a frame's lines until it's on screen: frames are drawn ahead of time. A frame drawn again replaces its lines.
    func record(_ lines: FaceLines) {
        lock.lock(); defer { lock.unlock() }
        guard _guideView != nil else { return }
        _lines.removeAll { abs($0.time - lines.time) < 0.0005 }
        _lines.append(lines)
        if _lines.count > 240 { _lines.removeFirst(_lines.count - 240) }
    }

    /// The lines for the frame on screen at `time`: the newest frame up to then, unless it's long gone.
    func lines(at time: Double) -> FaceLines? {
        lock.lock(); defer { lock.unlock() }
        return _lines.filter { $0.time <= time + 0.0005 && time - $0.time < 0.5 }.max { $0.time < $1.time }
    }
}

/// One instruction covering the whole video: which track to read, how to turn it upright, and the look.
final class LookInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let trackID: CMPersistentTrackID
    let orientation: CGImagePropertyOrientation
    let box: LookBox

    init(range: CMTimeRange, trackID: CMPersistentTrackID, orientation: CGImagePropertyOrientation, box: LookBox) {
        timeRange = range
        self.trackID = trackID
        self.orientation = orientation
        self.box = box
        requiredSourceTrackIDs = [NSNumber(value: trackID)]
    }
}

/// Draws the look on each video frame with the camera's engine: the frame is turned upright and sized to the
/// composition, the faces are tracked from frame to frame, and Smooth, Retouch and the Face warp run on the GPU.
/// AVFoundation makes one for the player and another for the export, each with its own tracking.
final class LookCompositor: NSObject, AVVideoCompositing {
    private let queue = DispatchQueue(label: "video.compose", qos: .userInitiated)
    private let renderer = LiveRenderer()
    private let tracker = LiveFaceTracker()
    private let ci = CIContext(mtlDevice: GPU.shared.device)
    private var lastTime = -Double.infinity   // the last frame its faces were followed in
    private var scrubbed = false              // the last one was drawn while scrubbing
    private var hadFaces = false
    private var held: [Int: FaceRoster.Held] = [:]   // who each followed face is
    private var shot: [Float] = []                   // the last frame, very small, to notice a cut
    private var lastLook = -Double.infinity          // when a cut last had its faces looked for
    private var drawn = 0, spent = 0.0, slowest = 0.0   // frames drawn and their milliseconds, for the timings log

    deinit {
        if drawn >= 60 { CameraController.log(["video_frames": Double(drawn), "video_ms": spent / Double(drawn), "video_slowest_ms": slowest]) }
    }

    let sourcePixelBufferAttributes: [String: any Sendable]? = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferMetalCompatibilityKey as String: true]

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async { [self] in
            let start = Date()
            defer {
                let ms = Date().timeIntervalSince(start) * 1000
                drawn += 1; spent += ms; slowest = max(slowest, ms)
            }
            guard let ins = request.videoCompositionInstruction as? LookInstruction,
                  let src = request.sourceFrame(byTrackID: ins.trackID),
                  let upright = request.renderContext.newPixelBuffer() else {
                request.finish(with: NSError(domain: "Yumiro", code: 1)); return
            }
            let w = CVPixelBufferGetWidth(upright), h = CVPixelBufferGetHeight(upright)
            var img = CIImage(cvPixelBuffer: src).oriented(ins.orientation)
            img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
            let comparing = ins.box.comparing
            var mirrored = false
            if !comparing {   // crop, turn, flip, light and colour
                let adjust = ins.box.adjust
                mirrored = adjust.mirrored
                if adjust.auto > 0.001, ins.box.autoTone == nil {   // none of the strip's frames came: this one decides for all
                    let k = 240 / max(img.extent.width, img.extent.height)
                    let small = img.transformed(by: CGAffineTransform(scaleX: k, y: k))
                    ins.box.autoTone = ci.createCGImage(small, from: small.extent.integral).flatMap { AutoTone.analyse([$0]) }
                }
                img = adjust.apply(img, autoTone: ins.box.autoTone)
            }
            img = img.transformed(by: CGAffineTransform(scaleX: CGFloat(w) / img.extent.width, y: CGFloat(h) / img.extent.height))
            ci.render(img, to: upright, bounds: CGRect(x: 0, y: 0, width: w, height: h), colorSpace: CGColorSpaceCreateDeviceRGB())

            let looks = ins.box.looks, plain = comparing || looks.isOff, guideView = ins.box.guideView
            if plain && guideView == nil { request.finish(withComposedVideoFrame: upright); return }
            let t = request.compositionTime.seconds
            let frame = LiveRenderer.rgba(upright)
            let quick = ins.box.scrubbing && lastTime.isFinite
            let small = Self.tiny(frame), cut = small.count == shot.count && vDSP.mean(vDSP.absolute(vDSP.subtract(small, shot))) > 18
            shot = small
            var lookNow = false
            if quick {
                tracker.forgetMotion()
            } else if scrubbed || t < lastTime || t - lastTime > 1 {
                tracker.restart(on: frame)   // the first frame, a jump, or the frame a finger stopped on
                lastLook = t
            } else if cut, t - lastLook > 0.25 {
                lookNow = true               // another shot, so other faces; not over and over in a fast pan
                lastLook = t
            }
            scrubbed = quick
            lastTime = t
            var found = tracker.follow(frame, time: t, lookNow: lookNow)
            if quick, found.isEmpty, hadFaces {   // moved too far to follow
                tracker.restart(on: frame)
                found = tracker.follow(frame, time: t)
            }
            hadFaces = !found.isEmpty
            let faces = found.map(\.face)
            let people = ins.box.name(found.map { ($0.track, FaceColours(of: $0.face, in: frame, mirrored: mirrored)) }, held: &held)
            let shapes = people.map { plain ? FaceShape() : looks[$0] }
            if let guideView {
                // As in the photo editor: they follow the shape sliders, and stay 14 points off the face on screen.
                let scale = min(guideView.width / CGFloat(w), guideView.height / CGFloat(h))
                ins.box.record(FaceLines(time: t, size: CGSize(width: w, height: h), faces: faces.indices.map { i in
                    FaceLines.Face(id: people[i], box: faces[i].box,
                                   curves: FaceAnalyzer.guideCurves(for: faces[i], width: w, height: h, shape: shapes[i], minGap: 14 / max(scale, 0.001)))
                }))
            }
            if plain { request.finish(withComposedVideoFrame: upright); return }
            let plan = LiveRenderer.plan(faces: faces, shapes: shapes, smooth: looks.smooth, width: w, height: h, frame: frame)
            let out = renderer.render(upright, plan: plan, into: request.renderContext.newPixelBuffer())
            request.finish(withComposedVideoFrame: out)
        }
    }

    /// The frame's brightness in 32 x 32 places, 0...255.
    private static func tiny(_ f: RGBAImage) -> [Float] {
        let n = 32, per = 3   // a few pixels from each place
        return f.pixels.withUnsafeBufferPointer { px in
            (0..<n * n).map { i in
                var sum: Float = 0
                for k in 0..<per * per {
                    let x = ((i % n) * per + k % per) * f.width / (n * per), y = ((i / n) * per + k / per) * f.height / (n * per)
                    let at = (y * f.width + x) * 4
                    sum += 0.3 * Float(px[at]) + 0.59 * Float(px[at + 1]) + 0.11 * Float(px[at + 2])
                }
                return sum / Float(per * per)
            }
        }
    }

    func cancelAllPendingVideoCompositionRequests() {}
}

/// Takes a player to the newest time asked for. While one seek is under way only the latest request is kept, so the
/// picture keeps up with a finger instead of working through every place it passed.
@MainActor final class SeekChaser {
    private let player: AVPlayer
    private var target: CMTime?
    private var seeking = false
    private var arrived: (() -> Void)?
    init(_ player: AVPlayer) { self.player = player }

    func seek(to seconds: Double) {
        arrived = nil
        target = CMTime(seconds: seconds, preferredTimescale: 6000)
        next()
    }

    /// Runs `body` once the last time asked for is reached, at once if it already is.
    func finish(_ body: @escaping () -> Void) {
        if seeking { arrived = body } else { body() }
    }

    private func next() {
        guard !seeking, let t = target else { return }
        target = nil
        seeking = true
        player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.seeking = false
                if self.target != nil { self.next(); return }
                let done = self.arrived
                self.arrived = nil
                done?()
            }
        }
    }
}

/// The small frames along the video's strip. On an iPhone 14 Pro half of them never came when they loaded as the video
/// started playing, probably because the player had the video decoder. So they're asked for before the video plays, the
/// missing ones are asked for again, and until then a place shows the nearest frame there is.
@MainActor @Observable final class StripFrames {
    private(set) var images: [CGImage?] = []
    private(set) var triedOnce = false   // every frame has been asked for at least once
    @ObservationIgnored private var lastError = 0

    /// Fetches the frames in these places, handing over each one as it comes.
    typealias Fetch = @MainActor (_ places: [Int], _ got: (Int, CGImage) -> Void) async -> Void

    func load(_ asset: AVAsset, duration: Double, count: Int) async {
        let start = Date(), share = duration / Double(count)
        var firstMissing = 0, passes = 0
        await load(count: count, pause: 0.3) { places, got in
            let g = AVAssetImageGenerator(asset: asset)
            g.appliesPreferredTrackTransform = true
            g.maximumSize = CGSize(width: 240, height: 240)
            // Each from the middle of its share of the video, give or take, so a nearby key frame will do.
            g.requestedTimeToleranceBefore = CMTime(seconds: share / 2, preferredTimescale: 600)
            g.requestedTimeToleranceAfter = g.requestedTimeToleranceBefore
            let times = places.map { CMTime(seconds: (Double($0) + 0.5) * share, preferredTimescale: 600) }
            for await r in g.images(for: times) {
                do {
                    let image = try r.image
                    if let i = times.firstIndex(of: r.requestedTime) { got(places[i], image) }
                } catch { self.lastError = (error as NSError).code }
            }
            passes += 1
            if passes == 1 { firstMissing = self.missing.count }
        }
        CameraController.log(["strip_frames": Double(count), "strip_missing_first": Double(firstMissing), "strip_missing": Double(missing.count),
                              "strip_passes": Double(passes), "strip_error": Double(lastError), "strip_ms": Date().timeIntervalSince(start) * 1000])
    }

    /// Asks for every missing frame, then again after a growing pause, up to 8 times.
    func load(count: Int, pause: Double, fetch: Fetch) async {
        images = Array(repeating: nil, count: count)
        triedOnce = false
        for attempt in 0..<8 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(pause * Double(attempt))) }
            if Task.isCancelled { return }
            await fetch(missing) { i, image in images[i] = image }
            triedOnce = true
            if missing.isEmpty { return }
        }
    }

    var missing: [Int] { images.indices.filter { images[$0] == nil } }

    /// The frame for a place, or the nearest one there is.
    func image(at i: Int) -> CGImage? {
        images.indices.filter { images[$0] != nil }.min { abs($0 - i) < abs($1 - i) }.flatMap { images[$0] }
    }
}

enum VideoLook {
    /// The longest side videos are drawn at. Bigger ones (4K) are drawn at this size, for speed.
    static let maxSide: CGFloat = 1920

    /// A video composition that draws `box`'s look on the asset's first video track, upright.
    static func composition(for asset: AVAsset, box: LookBox) async throws -> AVVideoComposition? {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        let (natural, transform, fps, duration) = try await (track.load(.naturalSize), track.load(.preferredTransform),
                                                             track.load(.nominalFrameRate), asset.load(.duration))
        let orientation = Self.orientation(transform)
        let turned = [.left, .right].contains(orientation)
        var size = box.adjust.outputSize(for: turned ? CGSize(width: natural.height, height: natural.width) : natural)
        let k = min(1, maxSide / max(size.width, size.height))
        size = CGSize(width: (size.width * k / 2).rounded() * 2, height: (size.height * k / 2).rounded() * 2)

        let c = AVMutableVideoComposition()
        c.customVideoCompositorClass = LookCompositor.self
        c.renderSize = size
        c.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, min(60, fps.rounded()))))
        c.instructions = [LookInstruction(range: CMTimeRange(start: .zero, duration: duration), trackID: track.trackID,
                                          orientation: orientation, box: box)]
        return c
    }

    /// Draws the paused frame again with the box's newest settings. A seek to the time the player is already at keeps the
    /// old picture, so the composition is put in again to make it draw; the seek then holds the exact frame.
    @MainActor static func redraw(_ item: AVPlayerItem) {
        guard let fresh = item.videoComposition?.mutableCopy() as? AVVideoComposition else { return }
        let time = item.currentTime()
        item.videoComposition = fresh
        item.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)
    }

    /// How a track's transform turns its frames, as an image orientation (phone videos are stored sideways).
    static func orientation(_ t: CGAffineTransform) -> CGImagePropertyOrientation {
        let angle = atan2(t.b, t.a) * 180 / .pi
        switch angle.rounded() {
        case 90: return .right
        case -90: return .left
        case 180, -180: return .down
        default: return .up
        }
    }
}
