import Vision
import CoreGraphics
import CoreVideo

/// Each person in a photo as their own mask, from Apple's on-device person instance cutout (iOS 17). Vision returns
/// at most four people per request, so people it missed can be found again on a crop around a tap (crowds).
enum PersonCutout {
    /// One mask per person found in `img`, at `img`'s size (0...255, soft at the edges), largest first.
    static func people(in img: RGBAImage) -> [[UInt8]] {
        people(in: img.cgImage(), width: img.width, height: img.height)
    }

    /// Everyone in `img` as one mask at its size, however many they are, or nil if the cutout fails.
    static func everyone(in img: RGBAImage) -> [UInt8]? {
        let req = VNGeneratePersonSegmentationRequest()
        req.qualityLevel = .accurate
        req.outputPixelFormat = kCVPixelFormatType_OneComponent8
        guard (try? VNImageRequestHandler(cgImage: img.cgImage(), options: [:]).perform([req])) != nil,
              let pb = req.results?.first?.pixelBuffer else { return nil }
        // It's unsure of people further back (a third of full over a whole face), so they count from there on.
        return bytes(pb, width: img.width, height: img.height).map { UInt8(min(255, max(0, Int($0) - 30) * 255 / 70)) }
    }

    /// The person under `point` (pixels of `img`), without the people they touch. `known` comes from `people(in:)`,
    /// `faces` are normalised boxes, top-left origin. Returns a mask at `img`'s size, or nil if nobody covers the point.
    static func person(at point: CGPoint, in img: RGBAImage, known: [[UInt8]], faces: [CGRect]) -> [UInt8]? {
        let w = img.width, h = img.height
        let p = min(h - 1, max(0, Int(point.y))) * w + min(w - 1, max(0, Int(point.x)))
        let known = known.filter { $0.count == w * h }
        guard var mine = person(at: point, in: img, known: known) ?? leftOver(at: p, in: img, known: known) else { return nil }
        func middle(_ f: CGRect) -> CGPoint { CGPoint(x: f.midX * CGFloat(w), y: f.midY * CGFloat(h)) }
        func far(_ f: CGRect) -> CGFloat { hypot(middle(f).x - point.x, middle(f).y - point.y) / max(1, f.width * CGFloat(w)) }
        guard let own = faces.min(by: { far($0) < far($1) }) else { return mine }
        // Other faces in the cutout: where Vision also finds that person on their own, their part is taken out along
        // their own outline. Anyone it can't tell apart from this person is split off by where their face is.
        var stuck: [CGRect] = []
        for f in faces where f != own && touches(mine, f, width: w, height: h) {
            let c = middle(f)
            guard let other = person(at: c, in: img, known: known), other[p] <= 100 else { stuck.append(f); continue }
            let theirs = split(other, at: c, faces: faces, width: w, height: h)
            for k in mine.indices where theirs[k] > 0 { mine[k] = theirs[k] >= mine[k] ? 0 : min(mine[k], 255 - theirs[k]) }
        }
        return split(mine, at: point, faces: [own] + stuck, width: w, height: h)
    }

    /// Vision gives up on some people in a crowd: the part of everyone's cutout around pixel `p` that none of the people
    /// in `known` cover, without the thin outlines left around them.
    private static func leftOver(at p: Int, in img: RGBAImage, known: [[UInt8]]) -> [UInt8]? {
        let w = img.width, h = img.height
        guard var rest = everyone(in: img), rest[p] > 100 else { return nil }
        for m in known { for k in rest.indices where m[k] > 60 { rest[k] = 0 } }
        guard rest[p] > 100 else { return nil }
        let r = max(1, max(w, h) / 400)
        let firm = MaskOps.dilate(rest.map { $0 > 100 ? 0 : 255 }, w: w, h: h, r: r).map { 255 - $0 }
        let piece = MaskOps.dilate(joined(firm, to: p, width: w, height: h), w: w, h: h, r: r + 1)
        guard piece[p] > 0 else { return nil }
        for k in rest.indices where piece[k] == 0 { rest[k] = 0 }
        return rest
    }

    /// The part of `mask` (> 0) joined to pixel `p`.
    private static func joined(_ mask: [UInt8], to p: Int, width w: Int, height h: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: w * h)
        var stack = [p]
        while let i = stack.popLast() {
            guard mask[i] > 0, out[i] == 0 else { continue }
            out[i] = mask[i]
            let x = i % w, y = i / w
            if x > 0 { stack.append(i - 1) }
            if x < w - 1 { stack.append(i + 1) }
            if y > 0 { stack.append(i - w) }
            if y < h - 1 { stack.append(i + w) }
        }
        return out
    }

    /// The person under `point` (pixels of `img`). Vision sometimes joins people who touch into one cutout, and only
    /// finds four, so it also looks on crops around the point and keeps the smallest cutout that holds the point and
    /// isn't cut off by the crop's edge: one person, not the group they stand in. `known` comes from `people(in:)`.
    /// Returns a mask at `img`'s size, or nil if no person covers the point.
    static func person(at point: CGPoint, in img: RGBAImage, known: [[UInt8]]) -> [UInt8]? {
        let w = img.width, h = img.height
        let px = min(w - 1, max(0, Int(point.x))), py = min(h - 1, max(0, Int(point.y)))
        var best = known.first(where: { $0.count == w * h && $0[py * w + px] > 100 })
        var bestArea = best.map(area) ?? Int.max
        let cg = img.cgImage()
        for frac in [0.55, 0.35] {
            let side = Int(Double(max(w, h)) * frac)
            let cw = min(w, side), ch = min(h, side)
            let x0 = min(max(px - cw / 2, 0), w - cw), y0 = min(max(py - ch / 2, 0), h - ch)
            guard let crop = cg.cropping(to: CGRect(x: x0, y: y0, width: cw, height: ch)) else { continue }
            for m in people(in: crop, width: cw, height: ch) where m[(py - y0) * cw + (px - x0)] > 100 {
                // A person running off a crop edge that isn't the photo's edge is only partly in the crop.
                let cut = (x0 > 0 && (0..<ch).contains { m[$0 * cw] > 127 })
                    || (x0 + cw < w && (0..<ch).contains { m[$0 * cw + cw - 1] > 127 })
                    || (y0 > 0 && (0..<cw).contains { m[$0] > 127 })
                    || (y0 + ch < h && (0..<cw).contains { m[(ch - 1) * cw + $0] > 127 })
                let a = area(m)
                if cut || a >= bestArea { continue }
                var out = [UInt8](repeating: 0, count: w * h)
                for y in 0..<ch {
                    for x in 0..<cw { out[(y0 + y) * w + x0 + x] = m[y * cw + x] }
                }
                best = out
                bestArea = a
            }
        }
        return best
    }

    /// When one cutout holds several faces (people standing close are often joined), the part that belongs to the
    /// person at `point`: each pixel goes to the face it lines up with best (mostly by column, as bodies hang below
    /// faces), and the piece joined to the tap is kept. `faces` are normalised boxes, top-left origin.
    static func split(_ mask: [UInt8], at point: CGPoint, faces: [CGRect], width w: Int, height h: Int) -> [UInt8] {
        guard mask.count == w * h else { return mask }
        let inside = faces.filter { touches(mask, $0, width: w, height: h) }
        guard inside.count > 1 else { return mask }
        let boxes = inside.map { CGRect(x: $0.minX * CGFloat(w), y: $0.minY * CGFloat(h), width: $0.width * CGFloat(w), height: $0.height * CGFloat(h)) }
        // Someone whose face is right below another's stands in front: from the chin down, their body hides the other's.
        let front = boxes.filter { b in boxes.contains { b.midY - $0.midY > b.height * 0.5 && abs(b.midX - $0.midX) < b.width * 1.3 } }
            .sorted { $0.midY > $1.midY }
        func owner(_ x: Int, _ y: Int) -> Int {
            if let b = front.first(where: { CGFloat(y) > $0.maxY && abs(CGFloat(x) - $0.midX) < $0.width * 1.3 }) {
                return boxes.firstIndex(of: b)!
            }
            var best = 0, bestD = CGFloat.infinity
            for (k, b) in boxes.enumerated() {
                let dx = (CGFloat(x) - b.midX) / b.width
                // Above a face's middle only that face's own head counts; below it, distance down matters little.
                let dy = (CGFloat(y) - b.midY) / b.height
                let d = dx * dx + (dy < 0 ? dy * dy * 1.5 : dy * dy * 0.04)
                if d < bestD { bestD = d; best = k }
            }
            return best
        }
        let px = min(w - 1, max(0, Int(point.x))), py = min(h - 1, max(0, Int(point.y)))
        let mine = owner(px, py)
        var keep = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w where mask[y * w + x] > 60 && owner(x, y) == mine { keep[y * w + x] = mask[y * w + x] }
        }
        // Only the piece joined to the tap (an arm of the next person reaching across stays theirs).
        var start = py * w + px
        if keep[start] == 0 { start = min(h - 1, max(0, Int(boxes[mine].midY))) * w + min(w - 1, max(0, Int(boxes[mine].midX))) }
        return joined(keep, to: start, width: w, height: h)
    }

    /// Whether `mask` covers any part of the face (one half behind someone else still counts).
    private static func touches(_ mask: [UInt8], _ f: CGRect, width w: Int, height h: Int) -> Bool {
        for fy in stride(from: 0.2, through: 0.8, by: 0.3) {
            for fx in stride(from: 0.2, through: 0.8, by: 0.3) {
                let x = Int((f.minX + f.width * fx) * CGFloat(w)), y = Int((f.minY + f.height * fy) * CGFloat(h))
                if x >= 0 && y >= 0 && x < w && y < h && mask[y * w + x] > 60 { return true }
            }
        }
        return false
    }

    private static func area(_ m: [UInt8]) -> Int { m.reduce(0) { $0 + ($1 > 127 ? 1 : 0) } }

    private static func people(in cg: CGImage, width w: Int, height h: Int) -> [[UInt8]] {
        let req = VNGeneratePersonInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        guard (try? handler.perform([req])) != nil, let obs = req.results?.first else { return [] }
        var out: [[UInt8]] = []
        for i in obs.allInstances {
            guard let pb = try? obs.generateScaledMaskForImage(forInstances: IndexSet(integer: i), from: handler) else { continue }
            let m = bytes(pb, width: w, height: h)
            if m.contains(where: { $0 > 127 }) { out.append(m) }
        }
        return out.sorted { area($0) > area($1) }
    }

    /// A one-channel mask buffer (8-bit or 32-bit float) as bytes at `w` x `h` (nearest neighbour if its size differs).
    private static func bytes(_ pb: CVPixelBuffer, width w: Int, height h: Int) -> [UInt8] {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let bw = CVPixelBufferGetWidth(pb), bh = CVPixelBufferGetHeight(pb), row = CVPixelBufferGetBytesPerRow(pb)
        let base = CVPixelBufferGetBaseAddress(pb)!
        let isFloat = CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_OneComponent32Float
        var out = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            let sy = min(bh - 1, y * bh / h)
            for x in 0..<w {
                let sx = min(bw - 1, x * bw / w)
                if isFloat {
                    let v = base.load(fromByteOffset: sy * row + sx * 4, as: Float.self)
                    out[y * w + x] = UInt8(max(0, min(1, v)) * 255 + 0.5)
                } else {
                    out[y * w + x] = base.load(fromByteOffset: sy * row + sx, as: UInt8.self)
                }
            }
        }
        return out
    }
}
