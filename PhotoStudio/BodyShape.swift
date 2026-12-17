import Vision
import CoreGraphics

/// The Body tool's values, applied to every person found.
struct BodyShape: Equatable {
    var waist: Float = 0    // -1...1, slimmer or wider waist
    var legs: Float = 0     // -1...1, slimmer or fuller legs
    var taller: Float = 0   // 0...1, longer legs
    var isOff: Bool { abs(waist) <= 0.001 && abs(legs) <= 0.001 && taller <= 0.001 }
}

/// One person's joints from Apple Vision's body pose (normalised, top-left origin); nil where Vision wasn't sure.
/// Missing hips are filled in where the rest of the torso shows where they are (see BodyAnalyzer.completed).
struct BodyGeometry: Equatable {
    var neck: CGPoint?
    var shoulders: (CGPoint?, CGPoint?)
    var hips: (CGPoint?, CGPoint?)
    var knees: (CGPoint?, CGPoint?)
    var ankles: (CGPoint?, CGPoint?)
    var root: CGPoint? = nil           // the middle of the pelvis
    var hipsFromShoulders = false      // the hips are only an estimate from the shoulders (they're hidden or out of frame)

    static func == (a: BodyGeometry, b: BodyGeometry) -> Bool {
        a.neck == b.neck && a.shoulders == b.shoulders && a.hips == b.hips && a.knees == b.knees && a.ankles == b.ankles
            && a.root == b.root && a.hipsFromShoulders == b.hipsFromShoulders
    }

    /// The point Waist squeezes about: a third of the way from the hips up to the shoulders.
    var waistCentre: CGPoint? {
        guard let l = hips.0, let r = hips.1 else { return nil }
        let hip = CGPoint(x: (l.x + r.x) / 2, y: (l.y + r.y) / 2)
        let sh = [shoulders.0, shoulders.1].compactMap { $0 }
        guard let top = sh.isEmpty ? neck : CGPoint(x: sh.map(\.x).reduce(0, +) / CGFloat(sh.count), y: sh.map(\.y).reduce(0, +) / CGFloat(sh.count))
        else { return hip }
        return CGPoint(x: hip.x + (top.x - hip.x) * 0.32, y: hip.y + (top.y - hip.y) * 0.32)
    }

    /// Whether Waist has something to act on: a waist inside the photo.
    var hasWaist: Bool { waistCentre.map { (0.02...0.98).contains($0.x) && (0.02...0.98).contains($0.y) } ?? false }
    /// Whether Legs does: at least one thigh (a hip and its knee).
    var hasThigh: Bool { (hips.0 != nil && knees.0 != nil) || (hips.1 != nil && knees.1 != nil) }
    /// Whether Taller does: real hips and knees or feet below them.
    var hasLegs: Bool { !hipsFromShoulders && hips.0 != nil && hips.1 != nil && [knees.0, knees.1, ankles.0, ankles.1].contains { $0 != nil } }
}

enum BodyAnalyzer {
    /// The last time Vision failed outright (shown in the timings log), nil when it ran.
    nonisolated(unsafe) static var lastError: String?

    /// Every person's joints in `image`. `faces` are the faces found on it: if Vision finds nobody on the whole photo,
    /// it looks again on a crop around each face extended down to the bottom, where a person is bigger in the frame.
    static func detect(_ image: CGImage, faces: [CGRect] = []) -> [BodyGeometry] {
        lastError = nil
        var found = run(image, region: CGRect(x: 0, y: 0, width: 1, height: 1))
        if found.isEmpty {
            for f in faces {
                let r = CGRect(x: f.midX - f.width * 2.5, y: f.minY - f.height * 0.6, width: f.width * 5, height: 1)
                    .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                guard r.width > 0.05, r.height > 0.05 else { continue }
                found += run(image, region: r)
            }
        }
        return found
    }

    /// Vision on one region of `image` (normalised, top-left origin), with the joints mapped back to the whole photo.
    private static func run(_ image: CGImage, region r: CGRect) -> [BodyGeometry] {
        let W = CGFloat(image.width), H = CGFloat(image.height)
        let crop = CGRect(x: (r.minX * W).rounded(), y: (r.minY * H).rounded(), width: (r.width * W).rounded(), height: (r.height * H).rounded())
        guard let cg = r == CGRect(x: 0, y: 0, width: 1, height: 1) ? image : image.cropping(to: crop) else { return [] }
        let req = VNDetectHumanBodyPoseRequest()
        do {
            try VNImageRequestHandler(cgImage: cg, orientation: .up).perform([req])
        } catch {
            lastError = error.localizedDescription
            print("Body pose failed:", error)
            return []
        }
        let cw = CGFloat(cg.width) / W, ch = CGFloat(cg.height) / H, ox = crop.minX / W, oy = crop.minY / H
        return (req.results ?? []).compactMap { obs in
            guard let pts = try? obs.recognizedPoints(.all) else { return nil }
            func p(_ j: VNHumanBodyPoseObservation.JointName) -> CGPoint? {
                guard let q = pts[j], q.confidence > minConfidence else { return nil }
                let x = q.location.x, y = 1 - q.location.y
                return r == CGRect(x: 0, y: 0, width: 1, height: 1) ? CGPoint(x: x, y: y) : CGPoint(x: ox + x * cw, y: oy + y * ch)
            }
            let raw = BodyGeometry(neck: p(.neck), shoulders: (p(.leftShoulder), p(.rightShoulder)), hips: (p(.leftHip), p(.rightHip)),
                                   knees: (p(.leftKnee), p(.rightKnee)), ankles: (p(.leftAnkle), p(.rightAnkle)), root: p(.root))
            return completed(raw)
        }
    }

    static let minConfidence: Float = 0.1

    /// `b` with missing hips filled in from the rest of the torso, or nil if there's no torso to act on.
    /// - Both hips seen: kept, if they're below the shoulders.
    /// - One hip: mirrored across the line down from the shoulders. Vision's pelvis and neck are only the middles of its
    ///   hips and shoulders, and it counts a hidden one as the photo's corner, so with one hidden they're far off.
    /// - Only the pelvis centre: hips either side of it, as far apart as the shoulders suggest.
    /// - No hips at all: the waist line is estimated from the shoulders, down the torso (marked `hipsFromShoulders`).
    static func completed(_ raw: BodyGeometry) -> BodyGeometry? {
        var b = raw
        let sh = [b.shoulders.0, b.shoulders.1].compactMap { $0 }
        if sh.count == 1 { b.neck = nil }
        let top: CGPoint? = sh.count == 2 ? CGPoint(x: (sh[0].x + sh[1].x) / 2, y: (sh[0].y + sh[1].y) / 2) : (b.neck ?? sh.first)
        let shoulderW: CGFloat? = sh.count == 2 ? hypot(sh[1].x - sh[0].x, sh[1].y - sh[0].y) : nil
        // Joints above the shoulders can't be hips: drop them (Vision's low-confidence guesses can land anywhere).
        if let t = top {
            if let h = b.hips.0, h.y < t.y { b.hips.0 = nil }
            if let h = b.hips.1, h.y < t.y { b.hips.1 = nil }
            if let r = b.root, r.y < t.y { b.root = nil }
        }
        switch (b.hips.0, b.hips.1) {
        case let (l?, r?):
            // Hips wider than three shoulders apart are a mismatch: keep only the one nearer the shoulders.
            if let w = shoulderW, hypot(r.x - l.x, r.y - l.y) > 3 * w {
                let mid = top ?? CGPoint(x: (l.x + r.x) / 2, y: 0)
                if hypot(l.x - mid.x, l.y - mid.y) < hypot(r.x - mid.x, r.y - mid.y) { b.hips.1 = nil } else { b.hips.0 = nil }
                return completed(b)
            }
        case let (one?, nil), let (nil, one?):
            guard let t = top else { return nil }
            // A hip further to the side than the torso is long is a stray guess: the shoulders say more.
            if abs(one.x - t.x) > max(1.5 * (shoulderW ?? 0), one.y - t.y) { b.hips = (nil, nil); b.root = nil; return completed(b) }
            let c = CGPoint(x: t.x, y: one.y)   // straight down from the shoulders
            var other = CGPoint(x: 2 * c.x - one.x, y: 2 * c.y - one.y)
            if hypot(other.x - one.x, other.y - one.y) < 1e-3 {
                let half = (shoulderW ?? 0.1) * 0.35
                other = CGPoint(x: one.x + (one.x < c.x ? 2 * half : -2 * half), y: one.y)
            }
            if b.hips.0 == nil { b.hips.0 = other } else { b.hips.1 = other }
        case (nil, nil):
            if let root = b.root, let w = shoulderW, sh.count == 2 {
                let ax = (sh[1].x - sh[0].x) / w, ay = (sh[1].y - sh[0].y) / w
                b.hips = (CGPoint(x: root.x - ax * w * 0.35, y: root.y - ay * w * 0.35), CGPoint(x: root.x + ax * w * 0.35, y: root.y + ay * w * 0.35))
            } else if let w = shoulderW, sh.count == 2, let t = top {
                // The waist line from the shoulders: down the torso, about 1.5 shoulder widths, hips a bit narrower.
                let ax = (sh[1].x - sh[0].x) / w, ay = (sh[1].y - sh[0].y) / w
                var dx = -ay, dy = ax
                if dy < 0 { dx = -dx; dy = -dy }
                if let n = b.neck, n.y < t.y - 0.002 { let l = hypot(t.x - n.x, t.y - n.y); dx = (t.x - n.x) / l; dy = (t.y - n.y) / l }
                let hip = CGPoint(x: t.x + dx * w * 1.5, y: t.y + dy * w * 1.5)
                b.hips = (CGPoint(x: hip.x - ax * w * 0.4, y: hip.y - ay * w * 0.4), CGPoint(x: hip.x + ax * w * 0.4, y: hip.y + ay * w * 0.4))
                b.hipsFromShoulders = true
            } else {
                return nil   // no torso
            }
        }
        // Knees and feet must be below the hips.
        if let l = b.hips.0, let r = b.hips.1 {
            let hy = min(l.y, r.y)
            if let k = b.knees.0, k.y < hy { b.knees.0 = nil }
            if let k = b.knees.1, k.y < hy { b.knees.1 = nil }
            if let a = b.ankles.0, a.y < hy { b.ankles.0 = nil }
            if let a = b.ankles.1, a.y < hy { b.ankles.1 = nil }
        }
        return b
    }

    /// Warp handles for `shape` on every body in a w x h image. They go before the Face handles (see faceWarp).
    ///
    /// - Waist: a squeeze across the body just above the hips, reaching a little past the body's sides.
    /// - Legs: a squeeze across each thigh and each calf.
    /// - Taller: the rows between the hips and the lowest feet are stretched downwards, most at the knees and none at
    ///   the hips or feet, and the rows below the feet are pressed together to make room, so the photo keeps its size
    ///   (it needs some floor below the feet).
    static func ops(bodies: [BodyGeometry], shape: BodyShape, width w: Int, height h: Int) -> [WarpOp] {
        guard !shape.isOff, !bodies.isEmpty else { return [] }
        let W = Float(w), H = Float(h)
        func v(_ p: CGPoint) -> SIMD2<Float> { SIMD2(Float(p.x) * W, Float(p.y) * H) }
        func unit(_ d: SIMD2<Float>) -> SIMD2<Float> { let l = (d * d).sum().squareRoot(); return l > 1e-3 ? d / l : SIMD2(1, 0) }
        var ops: [WarpOp] = []
        for b in bodies {
            guard let lh = b.hips.0, let rh = b.hips.1 else { continue }
            let hipL = v(lh), hipR = v(rh), hipMid = (hipL + hipR) / 2
            let hipW = max(4, ((hipR - hipL) * (hipR - hipL)).sum().squareRoot())
            let across = unit(hipR - hipL)
            if abs(shape.waist) > 0.001, b.hasWaist {
                let shoulders = [b.shoulders.0, b.shoulders.1].compactMap { $0 }.map(v)
                let top = shoulders.isEmpty ? b.neck.map(v) : shoulders.reduce(SIMD2<Float>(0, 0), +) / Float(shoulders.count)
                let torso = top.map { ((hipMid - $0) * (hipMid - $0)).sum().squareRoot() } ?? hipW * 2.5
                let up = top.map { unit($0 - hipMid) } ?? SIMD2(across.y, -across.x)
                let c = hipMid + up * torso * 0.32
                ops.append(WarpOp(c: c, r: hipW * 1.5, kind: 3, m: across, s: shape.waist * 0.32, pad: torso * 0.45))
            }
            if abs(shape.legs) > 0.001 {
                for (hip, knee, ankle) in [(b.hips.0, b.knees.0, b.ankles.0), (b.hips.1, b.knees.1, b.ankles.1)] {
                    for (top, end) in [(hip, knee), (knee, ankle)] {
                        guard let top, let end else { continue }
                        let a = v(top), e = v(end)
                        let len = ((e - a) * (e - a)).sum().squareRoot()
                        guard len > 4 else { continue }
                        let along = unit(e - a)
                        ops.append(WarpOp(c: (a + e) / 2, r: hipW * 0.75, kind: 3, m: SIMD2(-along.y, along.x), s: shape.legs * 0.3, pad: len * 0.6))
                    }
                }
            }
        }
        if shape.taller > 0.001 {
            // The biggest person sets the stretch; it runs across the whole width so the background stays straight.
            let lowest = bodies.compactMap { b -> (hip: Float, feet: Float)? in
                guard b.hasLegs, let lh = b.hips.0, let rh = b.hips.1 else { return nil }
                let hip = Float(lh.y + rh.y) / 2 * H
                let feet = [b.ankles.0, b.ankles.1, b.knees.0, b.knees.1].compactMap { $0 }.map { Float($0.y) * H }.max() ?? hip
                return (hip, feet)
            }.max { ($0.feet - $0.hip) < ($1.feet - $1.hip) }
            if let l = lowest, l.feet > l.hip + 4 {
                let legs = l.feet - l.hip, room = H - l.hip
                // At most 12% longer legs, and no more than the space below the feet can give up without folding.
                let s = min(shape.taller * 0.12, 0.45 * max(0, room - legs) / legs)
                if s > 0.001 { ops.append(WarpOp(c: SIMD2(0, l.hip), r: room, kind: 7, m: SIMD2(0, 1), s: s, pad: legs)) }
            }
        }
        return ops
    }

    /// How much of the Taller stretch the photo allows (1 = all of it), so the panel can say when the feet are too
    /// close to the bottom.
    static func tallerRoom(bodies: [BodyGeometry], height h: Int) -> Float {
        let shape = BodyShape(taller: 1)
        guard let op = ops(bodies: bodies, shape: shape, width: 100, height: h).first(where: { $0.kind == 7 }) else { return 0 }
        return min(1, op.s / 0.12)
    }
}
