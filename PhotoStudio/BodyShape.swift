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
struct BodyGeometry: Equatable {
    var neck: CGPoint?
    var shoulders: (CGPoint?, CGPoint?)
    var hips: (CGPoint?, CGPoint?)
    var knees: (CGPoint?, CGPoint?)
    var ankles: (CGPoint?, CGPoint?)

    static func == (a: BodyGeometry, b: BodyGeometry) -> Bool {
        a.neck == b.neck && a.shoulders == b.shoulders && a.hips == b.hips && a.knees == b.knees && a.ankles == b.ankles
    }
}

enum BodyAnalyzer {
    /// Every person's joints in `image`.
    static func detect(_ image: CGImage) -> [BodyGeometry] {
        let req = VNDetectHumanBodyPoseRequest()
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up)
        try? handler.perform([req])
        return (req.results ?? []).compactMap { obs in
            guard let pts = try? obs.recognizedPoints(.all) else { return nil }
            func p(_ j: VNHumanBodyPoseObservation.JointName) -> CGPoint? {
                guard let q = pts[j], q.confidence > 0.3 else { return nil }
                return CGPoint(x: q.location.x, y: 1 - q.location.y)
            }
            let b = BodyGeometry(neck: p(.neck), shoulders: (p(.leftShoulder), p(.rightShoulder)), hips: (p(.leftHip), p(.rightHip)),
                                 knees: (p(.leftKnee), p(.rightKnee)), ankles: (p(.leftAnkle), p(.rightAnkle)))
            return b.hips.0 != nil && b.hips.1 != nil ? b : nil   // the hips place every change
        }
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
            if abs(shape.waist) > 0.001 {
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
                guard let lh = b.hips.0, let rh = b.hips.1 else { return nil }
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
