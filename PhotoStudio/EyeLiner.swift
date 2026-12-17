import CoreGraphics
import Accelerate
import Foundation

/// Makeup › Eyeliner, drawn at the photo's own resolution (preview or full size) so it stays crisp.
///
/// For each eye: the mesh's upper-lid points are moved onto the dark lash line along each point's normal (the mesh
/// comes from a 256 px crop, so on a 12 MP photo its points can sit a few pixels off), smoothed, and joined by a
/// Catmull-Rom curve. The liner is a band above that curve, thin at the inner corner and thickest over the outer third,
/// ending in a short tapered wing that leaves the outer corner upwards and outwards (each eye's own way). Its edge is
/// anti-aliased and softened in proportion to its width, the eye's opening is cleared from it, and it darkens the
/// pixels under it rather than painting over them, so lashes and skin texture show through. An eye that's closed,
/// too small or turned too far away is skipped rather than drawn badly.
enum EyeLiner {
    /// `img` with each face's liner at its Retouch value.
    static func apply(_ img: RGBAImage, faces: [FaceGeometry], retouch: [FaceRetouch]) -> RGBAImage {
        var out = img
        for (i, f) in faces.enumerated() where i < retouch.count && retouch[i].liner > 0.001 && f.mesh.count == 478 {
            if wearsGlasses(f, img) { continue }   // the frame throws the lid landmarks off, so the line lands on the frame
            let eyes = FaceAnalyzer.meshEyes.map { eye($0, f, img) }
            let widths = eyes.map { $0?.width ?? 0 }
            for e in eyes.compactMap({ $0 }) {
                // A face turned far to one side: its far eye is foreshortened and its lid line unreliable.
                if e.width < 0.55 * (widths.max() ?? 0) { continue }
                draw(e, style: LinerStyle(rawValue: retouch[i].linerStyle) ?? .winged, strength: retouch[i].liner, on: &out)
            }
        }
        return out
    }

    /// Whether a glasses frame crosses the bridge of the nose: a band much darker than the nose's own skin, on the
    /// face's middle line between the inner eye corners and at the same height on both sides of it. Strands of hair
    /// over the nose cross it here and there, not all the way.
    static func wearsGlasses(_ f: FaceGeometry, _ img: RGBAImage) -> Bool {
        let W = CGFloat(img.width), H = CGFloat(img.height)
        func px(_ k: Int) -> CGPoint { CGPoint(x: f.mesh[k].x * W, y: f.mesh[k].y * H) }
        let top = px(168), bottom = px(197), tip = px(4)   // the bridge between the eyes, and the nose tip
        let left = px(133), right = px(362)                // the inner eye corners
        let skin = luma(img, CGPoint(x: (bottom.x + tip.x) / 2, y: (bottom.y + tip.y) / 2))
        /// The darkest of steps `range` down the bridge, on a line `side` of the way between the eyes from the middle.
        func darkest(_ side: CGFloat, _ range: ClosedRange<Int>) -> (step: Int, y: CGFloat) {
            range.map { s in
                let t = CGFloat(s) / 24
                return (s, luma(img, CGPoint(x: top.x + (bottom.x - top.x) * t + (right.x - left.x) * side,
                                             y: top.y + (bottom.y - top.y) * t + (right.y - left.y) * side)))
            }.min { $0.1 < $1.1 }!
        }
        let middle = darkest(0, 0...24)
        guard middle.y < skin * 0.55 else { return false }
        let near = max(0, middle.step - 5)...min(24, middle.step + 5)
        return [-0.2, -0.1, 0.1, 0.2].allSatisfy { darkest($0, near).y < skin * 0.55 }
    }

    struct Eye {
        var lid: [CGPoint]       // the upper lash line from the inner corner to the outer, image pixels
        var opening: [CGPoint]   // the eye's opening, image pixels
        var lower: [CGPoint]     // the lower lid from the outer corner in, image pixels
        var centre: CGPoint
        var width: CGFloat       // corner to corner, pixels
        var contrast: CGFloat    // how unreliable the lid looked: the snap's average move as a fraction of the width, plus 1 if it mostly found no lash line
    }

    /// One eye's lash line, snapped to the photo; nil when it shouldn't be drawn.
    static func eye(_ e: FaceAnalyzer.MeshEye, _ f: FaceGeometry, _ img: RGBAImage) -> Eye? {
        let W = CGFloat(img.width), H = CGFloat(img.height)
        func px(_ k: Int) -> CGPoint { CGPoint(x: f.mesh[k].x * W, y: f.mesh[k].y * H) }
        let inner = px(e.inner), outer = px(e.outer)
        let width = hypot(outer.x - inner.x, outer.y - inner.y)
        // Too small to draw a line on. Measured as in the preview (1600 pixels at most), so the saved photo agrees.
        guard width >= 14 * max(1, max(W, H) / 1600) else { return nil }
        var lid = ([e.inner] + e.upper.reversed() + [e.outer]).map(px)
        let lower = e.lower.map(px)
        let opening = lid + lower
        let centre = CGPoint(x: opening.map(\.x).reduce(0, +) / CGFloat(opening.count), y: opening.map(\.y).reduce(0, +) / CGFloat(opening.count))
        // How open: the upper lid's furthest point from the corner line, against the eye's width.
        let ax = (outer.x - inner.x) / width, ay = (outer.y - inner.y) / width
        let lift = lid.map { abs(($0.x - inner.x) * ay - ($0.y - inner.y) * ax) }.max() ?? 0
        let drop = lower.map { abs(($0.x - inner.x) * ay - ($0.y - inner.y) * ax) }.max() ?? 0
        guard (lift + drop) / width > 0.14 else { return nil }   // closed or nearly so

        // Snap the inner points to the lash line: walking out from inside the eye along each point's normal, the
        // darkest place before the first clear rise to lighter skin. Starting inside means a glasses frame or a crease
        // further out is never reached, even where the mesh has placed the lid too high.
        var moves = [CGFloat](repeating: 0, count: lid.count)
        let start = -width * 0.14, stop = width * 0.025, step = max(0.5, width / 70)   // hugs the eye: barely outward, so heavy lashes don't lift it
        for k in 1..<(lid.count - 1) {
            let n = normal(lid, k, away: centre)
            var minY: CGFloat = 2, at: CGFloat = 0, rose = false
            var d = start
            while d <= stop {
                let y = luma(img, CGPoint(x: lid[k].x + n.x * d, y: lid[k].y + n.y * d))
                if y < minY { minY = y; at = d }
                else if y > minY + 0.07 && at > start + step { rose = true; break }
                d += step
            }
            if rose { moves[k] = at }
        }
        // How far the snap had to move the lid, and how often it found no lash line at all: both large means the
        // landmarks are off here (they slipped, or something covers the eye), and the eye is skipped.
        let found = moves.dropFirst().dropLast().filter { $0 != 0 }.count
        let shift = moves.map { abs($0) }.reduce(0, +) / CGFloat(max(1, lid.count - 2)) / width
        let contrast = shift + (found < (lid.count - 2) / 2 ? 1 : 0)
        var smooth = moves
        for k in 1..<(lid.count - 1) { smooth[k] = (moves[k - 1] + 2 * moves[k] + moves[k + 1]) / 4 }
        for k in 1..<(lid.count - 1) {
            let n = normal(lid, k, away: centre)
            lid[k] = CGPoint(x: lid[k].x + n.x * smooth[k], y: lid[k].y + n.y * smooth[k])
        }
        return Eye(lid: lid, opening: catmullRom(opening + [opening[0]], 6), lower: [outer] + lower, centre: centre, width: width, contrast: contrast)
    }

    /// The unit normal at point k of a line, on the side away from `away`.
    private static func normal(_ p: [CGPoint], _ k: Int, away: CGPoint) -> CGPoint {
        let a = p[max(0, k - 1)], b = p[min(p.count - 1, k + 1)]
        let tx = b.x - a.x, ty = b.y - a.y
        let l = max(1e-6, hypot(tx, ty))
        var n = CGPoint(x: -ty / l, y: tx / l)
        if (p[k].x - away.x) * n.x + (p[k].y - away.y) * n.y < 0 { n = CGPoint(x: -n.x, y: -n.y) }
        return n
    }

    /// Brightness at a point, averaged over 3 x 3 pixels of the preview (more on a bigger photo, so both see the same).
    private static func luma(_ img: RGBAImage, _ p: CGPoint) -> CGFloat {
        let cx = Int(p.x.rounded()), cy = Int(p.y.rounded())
        let r = max(1, (max(img.width, img.height) * 3 / 1600 - 1) / 2)
        var sum = 0, n = 0
        for y in (cy - r)...(cy + r) where y >= 0 && y < img.height {
            for x in (cx - r)...(cx + r) where x >= 0 && x < img.width {
                let i = (y * img.width + x) * 4
                sum += 299 * Int(img.pixels[i]) + 587 * Int(img.pixels[i + 1]) + 114 * Int(img.pixels[i + 2])
                n += 1
            }
        }
        return n == 0 ? 1 : CGFloat(sum) / CGFloat(n) / 255_000
    }

    /// A Catmull-Rom curve through the points, `per` samples between each pair.
    static func catmullRom(_ p: [CGPoint], _ per: Int) -> [CGPoint] {
        guard p.count > 2 else { return p }
        var out: [CGPoint] = []
        for i in 0..<(p.count - 1) {
            let p0 = p[max(0, i - 1)], p1 = p[i], p2 = p[i + 1], p3 = p[min(p.count - 1, i + 2)]
            for s in 0..<per {
                let t = CGFloat(s) / CGFloat(per), t2 = t * t, t3 = t2 * t
                func c(_ a: CGFloat, _ b: CGFloat, _ cc: CGFloat, _ d: CGFloat) -> CGFloat {
                    0.5 * (2 * b + (-a + cc) * t + (2 * a - 5 * b + 4 * cc - d) * t2 + (-a + 3 * b - 3 * cc + d) * t3)
                }
                out.append(CGPoint(x: c(p0.x, p1.x, p2.x, p3.x), y: c(p0.y, p1.y, p2.y, p3.y)))
            }
        }
        out.append(p[p.count - 1])
        return out
    }

    /// The liner's outline: along the lash line, a wing, and back along its top edge. The width grows from a point at
    /// the inner corner to `style.thickness` of the eye's width over the outer third. The wing leaves the outer corner
    /// along the eye's own axis turned `style.wingAngle` upwards (away from the eye, so each eye gets its own mirror
    /// image), reaches `style.wingLength` of the eye's width and ends in a sharp point.
    static func outline(_ e: Eye, style: LinerStyle) -> [CGPoint] {
        let curve = catmullRom(e.lid, 8)
        let maxW = e.width * style.thickness
        var lowerEdge: [CGPoint] = [], upperEdge: [CGPoint] = []
        for k in curve.indices {
            let t = CGFloat(k) / CGFloat(curve.count - 1)
            let s = min(max(t / 0.65, 0), 1)
            let w = maxW * (0.08 + 0.92 * s * s * (3 - 2 * s))
            let n = normal(curve, k, away: e.centre)
            lowerEdge.append(curve[k])
            upperEdge.append(CGPoint(x: curve[k].x + n.x * w, y: curve[k].y + n.y * w))
        }
        let end = curve[curve.count - 1], start = curve[0]
        let al = max(1e-6, hypot(end.x - start.x, end.y - start.y))
        let ax = (end.x - start.x) / al, ay = (end.y - start.y) / al        // along the eye, inner to outer corner
        var up = CGPoint(x: -ay, y: ax)
        if up.y > 0 { up = CGPoint(x: -up.x, y: -up.y) }                    // upwards in the photo
        let a = style.wingAngle * .pi / 180
        let dx = ax * cos(a) + up.x * sin(a), dy = ay * cos(a) + up.y * sin(a)
        let len = e.width * style.wingLength
        let tip = CGPoint(x: end.x + dx * len, y: end.y + dy * len)
        // The wing's top edge bows slightly inward, so the point is fine and the wing flicks up rather than bulging.
        let top = upperEdge[upperEdge.count - 1]
        let bow = CGPoint(x: (top.x + tip.x) / 2 - up.x * maxW * 0.25, y: (top.y + tip.y) / 2 - up.y * maxW * 0.25)
        return lowerEdge + [tip, bow] + upperEdge.reversed()
    }

    /// Bold's soft line under the outer part of the lower lid, from the outer corner about halfway in.
    static func lowerLine(_ e: Eye, style: LinerStyle) -> [CGPoint]? {
        guard style.lowerLid, e.lower.count > 3 else { return nil }
        let curve = catmullRom(Array(e.lower.prefix(e.lower.count * 11 / 20 + 1)), 8)
        let maxW = e.width * 0.035
        var inner: [CGPoint] = [], outer: [CGPoint] = []
        for k in curve.indices {
            let t = CGFloat(k) / CGFloat(curve.count - 1)       // 0 at the outer corner
            let w = maxW * (1 - t * t)
            let n = normal(curve, k, away: e.centre)
            inner.append(curve[k])
            outer.append(CGPoint(x: curve[k].x + n.x * w, y: curve[k].y + n.y * w))
        }
        return inner + outer.reversed()
    }

    private static func draw(_ e: Eye, style: LinerStyle, strength k: Float, on img: inout RGBAImage) {
        let poly = outline(e, style: style)
        let lowerPoly = lowerLine(e, style: style)
        let all = poly + (lowerPoly ?? [])
        let pad = Int(e.width * 0.06) + 3
        let x0 = max(0, Int(all.map(\.x).min()!) - pad), x1 = min(img.width, Int(all.map(\.x).max()!) + pad)
        let y0 = max(0, Int(all.map(\.y).min()!) - pad), y1 = min(img.height, Int(all.map(\.y).max()!) + pad)
        let w = x1 - x0, h = y1 - y0
        guard w > 2, h > 2 else { return }
        func fill(_ pts: [CGPoint]) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: w * h)
            bytes.withUnsafeMutableBytes { buf in
                guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
                ctx.setShouldAntialias(true)
                ctx.translateBy(x: 0, y: CGFloat(h))
                ctx.scaleBy(x: 1, y: -1)
                ctx.setFillColor(gray: 1, alpha: 1)
                ctx.beginPath()
                ctx.addLines(between: pts.map { CGPoint(x: $0.x - CGFloat(x0), y: $0.y - CGFloat(y0)) })
                ctx.closePath()
                ctx.fillPath()
            }
            return bytes
        }
        func blurred(_ m: [UInt8], _ k: Int) -> [UInt8] {
            guard k > 1 else { return m }
            var src = m, out = [UInt8](repeating: 0, count: w * h)
            src.withUnsafeMutableBytes { sb in
                out.withUnsafeMutableBytes { db in
                    var s = vImage_Buffer(data: sb.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
                    var d = vImage_Buffer(data: db.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
                    vImageTentConvolve_Planar8(&s, &d, nil, 0, 0, UInt32(k | 1), UInt32(k | 1), 0, vImage_Flags(kvImageEdgeExtend))
                }
            }
            return out
        }
        // A crisp line, like liquid liner: the anti-aliased edge plus at most a pixel or two of softening on big photos.
        let line = blurred(fill(poly), Int(e.width * 0.006))
        // Bold's lower line is smudged, like pencil.
        let low = lowerPoly.map { blurred(fill($0), max(3, Int(e.width * 0.03))) }
        let open = fill(e.opening)   // never on the eye itself
        for y in 0..<h {
            for x in 0..<w {
                let p = y * w + x
                let cover = max(Float(line[p]), Float(low?[p] ?? 0) * 0.75) / 255
                let m = cover * Float(255 - open[p]) / 255 * k   // the slider fades it; the shape stays
                guard m > 0.002 else { continue }
                let i = ((y0 + y) * img.width + x0 + x) * 4
                for c in 0..<3 {
                    let v = Float(img.pixels[i + c]) / 255
                    let ink = min(v, 0.03 + v * 0.07)   // near-black ink; a trace of the skin's light keeps it from looking cut out
                    img.pixels[i + c] = UInt8(max(0, min(255, (v + (ink - v) * m) * 255 + 0.5)))
                }
            }
        }
    }
}

/// Liner's looks, our own shapes. Thickness and wing length are fractions of the eye's width.
enum LinerStyle: Int, CaseIterable {
    case natural = 0, winged = 1, bold = 2

    var name: String {
        switch self {
        case .natural: return "Natural"
        case .winged: return "Winged"
        case .bold: return "Bold"
        }
    }

    var thickness: CGFloat {
        switch self {
        case .natural: return 0.05
        case .winged: return 0.085
        case .bold: return 0.125
        }
    }

    var wingLength: CGFloat {
        switch self {
        case .natural: return 0.22
        case .winged: return 0.46
        case .bold: return 0.5
        }
    }

    var wingAngle: CGFloat {
        switch self {
        case .natural: return 14
        case .winged: return 19
        case .bold: return 22
        }
    }

    var lowerLid: Bool { self == .bold }
}
