import CoreGraphics
import Accelerate
import Foundation

/// Retouch › Skin: Blemishes, Wrinkles and Under eyes. Each one is a correction field: how much to change each skin
/// pixel's brightness and colour (YCbCr) so it matches the clean skin around it. The fields are found on a small copy
/// of the photo (the Retouch mask size), once per photo and face, and kept; a slider only scales its field, so dragging
/// is cheap. The Retouch kernel adds the scaled fields at full size, where they leave the skin's fine texture in place.
///
/// - Blemishes: small red spots, with clearer skin on every side of them, are filled with the colour of the clean skin
///   around them. Brown and black ones (freckles, moles) stay.
/// - Wrinkles: thin lines darker than the skin a little way around them are lifted to its level.
/// - Under eyes: the area under each eye is lifted towards the cheeks' brightness and colour, and its creases filled.
enum SkinRepair {
    /// One face's fields over a rectangle of the mask (x, y, w, h in mask pixels): each array is w * h.
    struct Fields {
        var x = 0, y = 0, w = 0, h = 0
        var blemish: [SIMD4<Float>] = []   // dY, dCb, dCr
        var wrinkle: [SIMD4<Float>] = []
        var under: [SIMD4<Float>] = []
    }

    // MARK: Cache (one photo's fields, reused while sliders move)

    private static let lock = NSLock()
    private static var cache: (key: Int, fields: [Int: Fields])?

    /// A cheap fingerprint of the small image (every pixel, so even a tiny Remove counts) and the faces, so a changed
    /// photo or Smooth amount finds new fields.
    static func key(_ img: RGBAImage, faces: [FaceGeometry]) -> Int {
        var h = Hasher()
        h.combine(img.width); h.combine(img.height)
        let sum = img.pixels.withUnsafeBytes { buf -> UInt64 in
            var sum: UInt64 = 0
            for w in buf.bindMemory(to: UInt64.self) { sum = (sum ^ w) &* 0x9E37_79B9_7F4A_7C15; sum ^= sum >> 32 }
            for b in buf.suffix(buf.count % 8) { h.combine(b) }
            return sum
        }
        h.combine(sum)
        for f in faces { h.combine(f.box.minX); h.combine(f.box.minY); h.combine(f.box.width) }
        return h.finalize()
    }

    /// The fields for each face whose Retouch values use them (by face index), found or taken from the cache.
    static func fields(_ small: RGBAImage, faces: [FaceGeometry], retouch: [FaceRetouch]) -> [Int: Fields] {
        let k = key(small, faces: faces)
        lock.lock()
        var have = cache?.key == k ? cache!.fields : [:]
        lock.unlock()
        var added = false
        for (i, f) in faces.enumerated() where i < retouch.count && retouch[i].usesRepair && have[i] == nil {
            have[i] = compute(small, face: f)
            added = true
        }
        if added || cache?.key != k {
            lock.lock()
            cache = (k, have)
            lock.unlock()
        }
        return have
    }

    /// The summed correction for every face at the mask size (w x h, float RGBA: dY, dCb, dCr, 0), each face's
    /// fields scaled by its own sliders. Nil when no face uses them.
    static func corrections(_ small: RGBAImage, faces: [FaceGeometry], retouch: [FaceRetouch]) -> [Float]? {
        guard retouch.contains(where: \.usesRepair) else { return nil }
        let all = fields(small, faces: faces, retouch: retouch)
        let w = small.width
        var out = [Float](repeating: 0, count: w * small.height * 4)
        for (i, fl) in all where i < retouch.count {
            let r = retouch[i]
            let kb = r.blemish, kw = r.wrinkles * 0.9, ku = r.underEyes
            guard kb + kw + ku > 0.001 else { continue }
            out.withUnsafeMutableBufferPointer { o in
                for y in 0..<fl.h {
                    for x in 0..<fl.w {
                        let s = y * fl.w + x
                        let v = fl.blemish[s] * kb + fl.wrinkle[s] * kw + fl.under[s] * ku
                        let d = ((fl.y + y) * w + fl.x + x) * 4
                        o[d] += v.x; o[d + 1] += v.y; o[d + 2] += v.z
                    }
                }
            }
        }
        return out
    }

    // MARK: Finding the fields

    private static func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// One face's fields, from the small image (the Retouch mask size).
    static func compute(_ img: RGBAImage, face f: FaceGeometry) -> Fields {
        let W = img.width, H = img.height
        let fw = Float(f.box.width) * Float(W)
        // The face with its forehead and a margin.
        let x0 = max(0, Int((f.box.minX - f.box.width * 0.15) * CGFloat(W)))
        let x1 = min(W, Int((f.box.maxX + f.box.width * 0.15) * CGFloat(W)) + 1)
        let y0 = max(0, Int((f.box.minY - f.box.height * 0.5) * CGFloat(H)))
        let y1 = min(H, Int((f.box.maxY + f.box.height * 0.1) * CGFloat(H)) + 1)
        var out = Fields()
        guard x1 - x0 > 8, y1 - y0 > 8 else { return out }
        let w = x1 - x0, h = y1 - y0, n = w * h
        out.x = x0; out.y = y0; out.w = w; out.h = h
        out.blemish = [SIMD4<Float>](repeating: .zero, count: n)
        out.wrinkle = out.blemish; out.under = out.blemish

        // Brightness and colour of the crop.
        var Y = [Float](repeating: 0, count: n), Cb = Y, Cr = Y
        for y in 0..<h {
            for x in 0..<w {
                let s = ((y0 + y) * W + x0 + x) * 4, d = y * w + x
                let r = Float(img.pixels[s]) / 255, g = Float(img.pixels[s + 1]) / 255, b = Float(img.pixels[s + 2]) / 255
                Y[d] = 0.299 * r + 0.587 * g + 0.114 * b
                Cb[d] = -0.168736 * r - 0.331264 * g + 0.5 * b
                Cr[d] = 0.5 * r - 0.418688 * g - 0.081312 * b
            }
        }
        // Face skin (eyes, brows and lips left out), and the nostrils, which look like dark spots but aren't.
        let skinFull = FaceAnalyzer.skinMask(faces: [f], width: W, height: H)
        var skin = [Float](repeating: 0, count: n)
        for y in 0..<h { for x in 0..<w { skin[y * w + x] = Float(skinFull[(y0 + y) * W + x0 + x]) / 255 } }
        let nose = polygonMask(f.nose.isEmpty ? [] : [FaceAnalyzer.scaled(f.nose, 1.35)], W, H, x0, y0, w, h, feather: max(1, Int(fw / 40)))

        // What this face's skin looks like: its typical brightness and colour, from the middle of the skin mask.
        // Pixels much darker or of another colour (hair, glasses, lashes, stubble, shadows past the jaw) are left alone.
        var ys: [Float] = [], cbs: [Float] = [], crs: [Float] = []
        for p in 0..<n where skin[p] > 0.95 { ys.append(Y[p]); cbs.append(Cb[p]); crs.append(Cr[p]) }
        guard ys.count > 50 else { return out }
        func median(_ v: [Float]) -> Float { let s = v.sorted(); return s[s.count / 2] }
        let skinY = max(0.05, median(ys)), skinCb = median(cbs), skinCr = median(crs)
        var like = [Float](repeating: 0, count: n), unlike = like, weight = like
        for p in 0..<n {
            let l = smoothstep(0.6, 0.8, Y[p] / skinY) * (1 - smoothstep(0.045, 0.09, hypot(Cb[p] - skinCb, Cr[p] - skinCr)))
            like[p] = l
            unlike[p] = skin[p] * (1 - l)
            weight[p] = skin[p] * l
        }
        // Well inside the skin, away from the mask's soft edge (the hairline and jaw are guesses).
        func inner(_ r: Int) -> [Float] {
            var hard = [Float](repeating: 0, count: n)
            for p in 0..<n { hard[p] = skin[p] > 0.5 ? 1 : 0 }
            return boxBlur(hard, w, h, r).map { smoothstep(0.85, 0.98, $0) }
        }

        // Blemishes: the spots `spots` finds, filled with the clean skin around them. Not on the eyelids or at the corners
        // of the mouth, where folds look like spots.
        let rS = max(2, Int(fw / 24))
        let folds = polygonMask(foldAreas(f), W, H, x0, y0, w, h, feather: max(1, Int(fw / 60)))
        let spotArea = inner(max(2, Int(fw / 60)))
        let nearHair = boxBlur(unlike, w, h, max(1, rS / 2))
        // Shine is left out of the skin around: next to it, ordinary skin looks like a dark, red spot.
        let wide = maskedBlur(Y, weight, w, h, max(2, Int(fw / 10)))
        var allowed = [Float](repeating: 0, count: n), plain = allowed
        for p in 0..<n {
            allowed[p] = spotArea[p] * (1 - nose[p]) * (1 - folds[p]) * (1 - min(1, nearHair[p] * 2.5))
            plain[p] = weight[p] * (1 - smoothstep(1.08, 1.25, Y[p] / max(wide[p], 0.02)))
        }
        var spot = [Float](repeating: 0, count: n)
        for s in spots(Y, Cb, Cr, plain, allowed, w, h, fw) where s.clear > 0 { for p in s.pixels { spot[p] = s.clear * allowed[p] } }
        spot = boxBlur(spot, w, h, max(1, Int(fw / 110)))   // takes in the spot's soft edge
        for p in 0..<n { spot[p] = min(1, spot[p] * 2.5) }
        var clean = [Float](repeating: 0, count: n)
        for p in 0..<n { clean[p] = plain[p] * max(0, 1 - spot[p] * 2) }
        let fY = maskedBlur(Y, clean, w, h, rS), fCb = maskedBlur(Cb, clean, w, h, rS), fCr = maskedBlur(Cr, clean, w, h, rS)
        for p in 0..<n where spot[p] > 0.002 {
            let s = spot[p]
            out.blemish[p] = SIMD4(clamp(fY[p] - Y[p], 0.3) * s, clamp(fCb[p] - Cb[p], 0.1) * s, clamp(fCr[p] - Cr[p], 0.1) * s, 0)
        }

        // Wrinkles: soft lines a little darker than the skin around them, inside the face. Strong lines are left
        // (they're features or edges, not creases), and so is anything near hair, glasses or the face's edge.
        let rW = max(2, Int(fw / 22))
        let wY = maskedBlur(Y, weight, w, h, rW)
        let core = inner(max(2, Int(fw / 16)))
        let nearAny = boxBlur(unlike, w, h, max(1, rW / 3))
        var lift = [Float](repeating: 0, count: n)
        for p in 0..<n {
            let c = wY[p] - Y[p]
            let crease = max(c - 0.006, 0) * (1 - smoothstep(0.05, 0.09, c))
            lift[p] = crease * core[p] * like[p] * (1 - min(1, nearAny[p] * 3)) * (1 - nose[p] * 0.7)
        }
        lift = boxBlur(lift, w, h, 1)
        for p in 0..<n { out.wrinkle[p] = SIMD4(lift[p], 0, 0, 0) }

        // Under eyes: the area below each lower lid, lifted towards the cheeks' level and colour.
        let under = polygonMask(underEyeAreas(f), W, H, x0, y0, w, h, feather: max(1, Int(fw / 28)))
        let opening = polygonMask(eyeOpenings(f), W, H, x0, y0, w, h, feather: max(1, Int(fw / 80)))
        var area = [Float](repeating: 0, count: n)
        let lashes = boxBlur(unlike, w, h, 1)
        for p in 0..<n { area[p] = under[p] * (1 - opening[p]) * like[p] * (1 - min(1, lashes[p] * 2)) }
        let rWide = max(4, Int(fw / 6)), rLocal = max(2, Int(fw / 26))
        let cheekY = maskedBlur(Y, weight, w, h, rWide), cheekCb = maskedBlur(Cb, weight, w, h, rWide), cheekCr = maskedBlur(Cr, weight, w, h, rWide)
        let lY = maskedBlur(Y, area, w, h, rLocal), lCb = maskedBlur(Cb, area, w, h, rLocal), lCr = maskedBlur(Cr, area, w, h, rLocal)
        let cY = maskedBlur(Y, area, w, h, max(2, Int(fw / 34)))
        for p in 0..<n where area[p] > 0.002 {
            let a = area[p]
            let shade = min(max(cheekY[p] - lY[p], 0), 0.2) * 0.85
            let crease = min(max(cY[p] - Y[p], 0), 0.1) * 0.6
            out.under[p] = SIMD4((shade + crease) * a, clamp(cheekCb[p] - lCb[p], 0.06) * 0.6 * a, clamp(cheekCr[p] - lCr[p], 0.06) * 0.6 * a, 0)
        }
        return out
    }

    /// A small patch that's darker or redder than the skin on every side of it.
    struct Spot {
        var pixels: [Int] = []
        var dark: Float = 0     // how much darker than the skin around it at its darkest, as a share of that skin's brightness
        var red: Float = 0      // how much redder (more blood, not just more pigment) for its darkness
        var long: Float = 1     // its length over its width
        var clear: Float = 0    // how much of it Blemishes takes away
    }

    /// Spots in a crop, inside `area`. A spot has lighter (or less red) skin around it in all directions, so folds,
    /// shadow edges, frames and stray hairs, which go on in one direction, aren't taken for spots.
    static func spots(_ Y: [Float], _ Cb: [Float], _ Cr: [Float], _ weight: [Float], _ area: [Float], _ w: Int, _ h: Int, _ fw: Float) -> [Spot] {
        let n = w * h, rS = max(2, Int(fw / 24)), soft = max(1, Int(fw / 240))
        // Brightness and redness with the features and hair filled in with the skin near them. Redness is green missing
        // from red and blue, for the pixel's brightness: blood takes the green out, pigment (a mole, a freckle) mostly
        // the blue.
        let mY = maskedBlur(Y, weight, w, h, rS), mCb = maskedBlur(Cb, weight, w, h, rS), mCr = maskedBlur(Cr, weight, w, h, rS)
        var bright = [Float](repeating: 0, count: n), redness = bright
        for p in 0..<n {
            let k = weight[p], y = max(0.02, Y[p] * k + mY[p] * (1 - k))
            bright[p] = y
            redness[p] = ((Cr[p] + Cb[p]) * k + (mCr[p] + mCb[p]) * (1 - k)) / y
        }
        bright = boxBlur(bright, w, h, soft); redness = boxBlur(redness, w, h, soft)
        var dark = [Float](repeating: 0, count: n), red = dark, depth = dark, blood = dark   // by the least of the directions, and on average
        for R in [max(3, Int(fw / 40)), max(5, Int(fw / 22))] {
            let d = max(2, Int(Float(R) * 0.707 + 0.5))
            let axes = [(R, 0), (0, R), (d, d), (d, -d)]
            for y in 0..<h { for x in 0..<w where area[y * w + x] > 0.02 {
                let p = y * w + x
                var lightest: Float = 9, reddest: Float = -9, light: Float = 0, rosy: Float = 0
                for (dx, dy) in axes {
                    // The two sides' average, so shading across the face cancels out.
                    let a = min(max(y + dy, 0), h - 1) * w + min(max(x + dx, 0), w - 1), b = min(max(y - dy, 0), h - 1) * w + min(max(x - dx, 0), w - 1)
                    let l = (bright[a] + bright[b]) / 2, r = (redness[a] + redness[b]) / 2
                    lightest = min(lightest, l); reddest = max(reddest, r); light += l / 4; rosy += r / 4
                }
                dark[p] = max(dark[p], (lightest - bright[p]) / lightest); red[p] = max(red[p], redness[p] - reddest)
                depth[p] = max(depth[p], (light - bright[p]) / light); blood[p] = max(blood[p], redness[p] - rosy)
            } }
        }
        // Each spot as a whole, so a mole's soft edge isn't taken for a lighter spot.
        var out: [Spot] = [], seen = [Bool](repeating: false, count: n)
        func isSpot(_ p: Int) -> Bool { area[p] > 0.02 && (dark[p] > 0.035 || red[p] > 0.035) }
        for start in 0..<n where !seen[start] && isSpot(start) {
            var s = Spot(), stack = [start]
            seen[start] = true
            while let p = stack.popLast() {
                s.pixels.append(p)
                let x = p % w, y = p / w
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] where x + dx >= 0 && x + dx < w && y + dy >= 0 && y + dy < h {
                    let q = (y + dy) * w + x + dx
                    if !seen[q], isSpot(q) { seen[q] = true; stack.append(q) }
                }
            }
            let c = Float(s.pixels.count)
            guard c >= 3 else { continue }
            var mx: Float = 0, my: Float = 0, sumRed: Float = 0, sumDark: Float = 0
            for p in s.pixels { mx += Float(p % w) / c; my += Float(p / w) / c; s.dark = max(s.dark, dark[p]); sumRed += blood[p]; sumDark += depth[p] }
            var xx: Float = 0.1, yy: Float = 0.1, xy: Float = 0
            for p in s.pixels { let dx = Float(p % w) - mx, dy = Float(p / w) - my; xx += dx * dx / c; yy += dy * dy / c; xy += dx * dy / c }
            let mid = (xx + yy) / 2, off = ((xx - yy) * (xx - yy) / 4 + xy * xy).squareRoot()
            s.long = ((mid + off) / max(mid - off, 0.05)).squareRoot()
            s.red = sumRed / (sumDark + 0.03 * c)
            let size = (c / .pi).squareRoot() / fw
            // A dark spot has to be clearly red (or it's a mole); a faint one only a little.
            let need = 0.095 + 0.075 * smoothstep(0.1, 0.16, s.dark)
            s.clear = smoothstep(need, need + 0.04, s.red) * (1 - smoothstep(2.2, 3.2, s.long)) * (1 - smoothstep(0.025, 0.04, size))
            out.append(s)
        }
        return out
    }

    /// The eyelids up to the brows, the corners of the mouth, and the shadow under the nose.
    private static func foldAreas(_ f: FaceGeometry) -> [[CGPoint]] {
        func mid(_ p: [CGPoint]) -> CGPoint { CGPoint(x: p.map(\.x).reduce(0, +) / CGFloat(p.count), y: p.map(\.y).reduce(0, +) / CGFloat(p.count)) }
        let brows = [f.leftBrow, f.rightBrow].filter { $0.count > 2 }
        var areas = eyeOpenings(f).map { e -> [CGPoint] in
            let c = mid(e)
            let brow = brows.min { hypot(mid($0).x - c.x, mid($0).y - c.y) < hypot(mid($1).x - c.x, mid($1).y - c.y) } ?? []
            return FaceAnalyzer.hull(FaceAnalyzer.scaled(e, 1.7) + brow)
        }
        if f.outerLips.count > 2 {
            areas.append(FaceAnalyzer.scaled(f.outerLips, 1.35))
            if f.nose.count > 2 {
                let lips = mid(f.outerLips), nose = mid(f.nose), dx = (lips.x - nose.x) * 0.3, dy = (lips.y - nose.y) * 0.3
                areas.append(FaceAnalyzer.scaled(f.nose, 1.25).map { CGPoint(x: $0.x + dx, y: $0.y + dy) })
            }
        }
        return areas
    }

    private static func clamp(_ v: Float, _ m: Float) -> Float { min(max(v, -m), m) }

    /// Below each lower lid, about half the eye's width deep in the middle and tapering to its corners.
    static func underEyeAreas(_ f: FaceGeometry) -> [[CGPoint]] {
        var eyes: [(outer: CGPoint, inner: CGPoint, lower: [CGPoint])] = []
        if f.mesh.count == 478 {
            eyes = FaceAnalyzer.meshEyes.map { e in (f.mesh[e.outer], f.mesh[e.inner], e.lower.map { f.mesh[$0] }) }
        } else {
            for e in [f.leftEye, f.rightEye] where e.count > 3 {
                let cy = e.map(\.y).reduce(0, +) / CGFloat(e.count)
                let sorted = e.sorted { $0.x < $1.x }
                eyes.append((sorted.first!, sorted.last!, e.filter { $0.y >= cy }.sorted { $0.x < $1.x }))
            }
        }
        return eyes.map { e in
            let ex = e.inner.x - e.outer.x, ey = e.inner.y - e.outer.y
            let len = max(1e-6, hypot(ex, ey))
            var down = CGPoint(x: -ey / len, y: ex / len)
            if down.y < 0 { down = CGPoint(x: -down.x, y: -down.y) }   // towards the chin
            // The lid from corner to corner, ordered by distance along the eye.
            let lid = ([e.outer] + e.lower + [e.inner]).sorted {
                ($0.x - e.outer.x) * ex + ($0.y - e.outer.y) * ey < ($1.x - e.outer.x) * ex + ($1.y - e.outer.y) * ey
            }
            let depth = len * 0.5
            let low = lid.map { p -> CGPoint in
                let t = ((p.x - e.outer.x) * ex + (p.y - e.outer.y) * ey) / (len * len)
                let k = depth * CGFloat(sin(Double.pi * Double(min(max(t * 0.9 + 0.05, 0), 1))))
                return CGPoint(x: p.x + down.x * k, y: p.y + down.y * k)
            }
            return lid + low.reversed()
        }
    }

    /// The eyes' openings themselves (left out of Under eyes).
    static func eyeOpenings(_ f: FaceGeometry) -> [[CGPoint]] {
        if f.mesh.count == 478 {
            return FaceAnalyzer.meshEyes.map { e in ([e.outer] + e.upper + [e.inner] + e.lower.reversed()).map { f.mesh[$0] } }
        }
        return [f.leftEye, f.rightEye].filter { $0.count > 2 }.map { FaceAnalyzer.hull($0) }
    }

    // MARK: Helpers

    /// Polygons (normalised, top-left origin) drawn on a W x H canvas, cropped to (x0, y0, w, h), as 0...1 floats,
    /// softened by a box blur of radius `feather`.
    static func polygonMask(_ polys: [[CGPoint]], _ W: Int, _ H: Int, _ x0: Int, _ y0: Int, _ w: Int, _ h: Int, feather: Int) -> [Float] {
        var bytes = [UInt8](repeating: 0, count: w * h)
        bytes.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return }
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
            ctx.setFillColor(gray: 1, alpha: 1)
            for poly in polys where poly.count > 2 {
                ctx.beginPath()
                ctx.addLines(between: poly.map { CGPoint(x: $0.x * CGFloat(W) - CGFloat(x0), y: $0.y * CGFloat(H) - CGFloat(y0)) })
                ctx.closePath()
                ctx.fillPath()
            }
        }
        return boxBlur(bytes.map { Float($0) / 255 }, w, h, feather)
    }

    /// The weighted average of `v` (weights `m`) over a box of radius r, applied twice (about a tent).
    /// `axis` 0 or 1 blurs only across or only down.
    static func maskedBlur(_ v: [Float], _ m: [Float], _ w: Int, _ h: Int, _ r: Int, axis: Int? = nil) -> [Float] {
        var vm = [Float](repeating: 0, count: v.count)
        vDSP_vmul(v, 1, m, 1, &vm, 1, vDSP_Length(v.count))
        let num = boxBlur(vm, w, h, r, axis: axis), den = boxBlur(m, w, h, r, axis: axis)
        var out = [Float](repeating: 0, count: v.count)
        for p in 0..<v.count { out[p] = den[p] > 1e-3 ? num[p] / den[p] : v[p] }
        return out
    }

    /// Two box blurs of radius r across and down, clamped at the edges.
    static func boxBlur(_ v: [Float], _ w: Int, _ h: Int, _ r: Int, axis: Int? = nil) -> [Float] {
        guard r > 0, w > 0, h > 0 else { return v }
        var a = v, b = [Float](repeating: 0, count: v.count)
        let norm = 1 / Float(2 * r + 1)
        func pass(_ src: UnsafeBufferPointer<Float>, _ dst: UnsafeMutableBufferPointer<Float>, len: Int, lines: Int, stride: Int, lineStep: Int) {
            for l in 0..<lines {
                let base = l * lineStep
                @inline(__always) func at(_ i: Int) -> Float { src[base + min(max(i, 0), len - 1) * stride] }
                var sum: Float = 0
                for i in -r...r { sum += at(i) }
                for i in 0..<len {
                    dst[base + i * stride] = sum * norm
                    sum += at(i + r + 1) - at(i - r)
                }
            }
        }
        for _ in 0..<2 {
            if axis != 1 {
                a.withUnsafeBufferPointer { s in b.withUnsafeMutableBufferPointer { d in pass(s, d, len: w, lines: h, stride: 1, lineStep: w) } }
                if axis == 0 { swap(&a, &b); continue }
            } else {
                b = a
            }
            b.withUnsafeBufferPointer { s in a.withUnsafeMutableBufferPointer { d in pass(s, d, len: h, lines: w, stride: w, lineStep: 1) } }
        }
        return a
    }
}
