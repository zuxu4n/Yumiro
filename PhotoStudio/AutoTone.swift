import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics

/// Adjust › Auto: one look at the photo decides a levels stretch, a white balance, a mid-tone curve, how much to open
/// the shadows and hold back the highlights, and how much local contrast and colour to add. The Auto slider then
/// fades all of it in together. The numbers come from the photo once (on the preview), so the preview and the
/// full-size save get exactly the same change.
struct AutoTone: Equatable {
    var scale = SIMD3<Float>(1, 1, 1)   // levels and white balance, per channel, in linear light: out = in * scale + bias
    var bias = SIMD3<Float>(0, 0, 0)
    var gamma: Float = 1                 // mid-tone curve after the levels (below 1 lifts)
    var shadows: Float = 0               // 0...1 shadow opening
    var highlights: Float = 0            // 0...1 highlight recovery
    var localContrast: Float = 0.35      // unsharp mask over about 1.5% of the long side
    var vibrance: Float = 0.1

    /// sRGB 8-bit to linear light.
    private static let linear: [Float] = (0..<256).map { i in
        let c = Float(i) / 255
        return c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4)
    }

    /// The settings for `img` (the preview photo).
    static func analyse(_ img: RGBAImage) -> AutoTone {
        var t = AutoTone()
        let lin = linear
        let bins = 1024
        var hist = [Int](repeating: 0, count: bins)
        var neutral = SIMD3<Double>(0, 0, 0), neutralCount = 0
        var satSum = 0.0, count = 0
        let n = img.width * img.height
        let step = n > 1_000_000 ? 2 : 1
        var lums = [Float]()
        lums.reserveCapacity(n / step + 1)
        img.pixels.withUnsafeBufferPointer { px in
            var p = 0
            while p < n {
                let r = lin[Int(px[p * 4])], g = lin[Int(px[p * 4 + 1])], b = lin[Int(px[p * 4 + 2])]
                let l = 0.2126 * r + 0.7152 * g + 0.0722 * b
                hist[min(bins - 1, Int(l * Float(bins)))] += 1
                lums.append(l)
                let mx = max(r, g, b), mn = min(r, g, b)
                if mx > 0.01 { satSum += Double((mx - mn) / mx) }
                count += 1
                p += step
            }
        }
        guard count > 0 else { return t }
        func percentile(_ q: Double) -> Float {
            let target = Int(Double(count) * q)
            var acc = 0
            for i in 0..<bins {
                acc += hist[i]
                if acc > target { return (Float(i) + 0.5) / Float(bins) }
            }
            return 1
        }
        let lo = percentile(0.005), hi = percentile(0.995), mid = percentile(0.5)
        let upper = percentile(0.6), top = percentile(0.99)

        // Levels: the darkest and brightest half percent become black and white, within limits so a misty or
        // low-key photo isn't forced into full contrast.
        let black = min(lo * 0.9, 0.02)
        let white = max(hi, 0.6)
        let stretch = min(1.6, 1 / max(0.05, white - black))

        // White balance: the bright, nearly grey pixels should come out grey. Only part of the way, so a sunset
        // keeps its warmth.
        img.pixels.withUnsafeBufferPointer { px in
            var p = 0, i = 0
            while p < n {
                let l = lums[i]
                if l >= upper && l <= top {
                    let r = lin[Int(px[p * 4])], g = lin[Int(px[p * 4 + 1])], b = lin[Int(px[p * 4 + 2])]
                    let mx = max(r, g, b), mn = min(r, g, b)
                    if mx > 0.02 && (mx - mn) < 0.25 * mx {
                        neutral += SIMD3(Double(r), Double(g), Double(b))
                        neutralCount += 1
                    }
                }
                p += step; i += 1
            }
        }
        var gains = SIMD3<Float>(1, 1, 1)
        if neutralCount > count / 200 {
            let avg = neutral / Double(neutralCount)
            let l = 0.2126 * avg.x + 0.7152 * avg.y + 0.0722 * avg.z
            for c in 0..<3 {
                let full = Float(l / max(avg[c], 1e-4))
                gains[c] = 1 + 0.6 * (min(max(full, 0.85), 1.18) - 1)
            }
            let keep = 0.2126 * gains.x + 0.7152 * gains.y + 0.0722 * gains.z   // brightness stays where the levels put it
            gains /= keep
        }
        t.scale = gains * stretch
        t.bias = SIMD3(repeating: -black * stretch)

        // Mid-tones towards middle grey (0.2 in linear light), within limits.
        let m = max(0.005, (mid - black) * stretch)
        t.gamma = min(max(logf(0.2) / logf(m), 0.7), 1.15)   // darkening the mid-tones is held back more than lifting

        // Open deep shadows and hold back near-white highlights in proportion to how much of the photo is there.
        let dark = Float(hist[0..<(bins / 100)].reduce(0, +)) / Float(count)          // below 1% linear
        let bright = Float(hist[(bins * 85 / 100)...].reduce(0, +)) / Float(count)    // above 85% linear
        t.shadows = min(0.6, 0.15 + dark * 3)
        t.highlights = min(0.5, bright * 4)
        t.vibrance = satSum / Double(count) < 0.25 ? 0.2 : 0.1
        return t
    }

    /// One change for a whole video, from frames spread over it. They're weighed together as one picture and the change
    /// is kept, so it's the same on every frame: worked out frame by frame it would flicker. Frames far darker than the
    /// video's typical one (a fade or a black gap) are left out, or they'd make Auto brighten everything else.
    static func analyse(_ frames: [CGImage]) -> AutoTone? {
        guard let w = frames.map(\.width).max(), let h = frames.map(\.height).max() else { return nil }
        let pictures = frames.map { RGBAImage(cgImage: $0, exactWidth: w, exactHeight: h).pixels }
        let greens = pictures.map { p in stride(from: 1, to: p.count, by: 4).reduce(0) { $0 + Int(p[$1]) } }   // how bright each is
        let typical = greens.sorted()[greens.count / 2]
        let kept = zip(pictures, greens).filter { Double($1) >= 0.4 * Double(typical) }.map(\.0)
        var sheet = RGBAImage(width: w, height: h * kept.count)
        sheet.pixels = kept.flatMap { $0 }
        return analyse(sheet)
    }

    /// `img` with this change faded in by `k` (0...1). The radius follows the image's size, so the preview and the
    /// full-size photo look the same.
    func apply(_ img: CIImage, strength k: Float) -> CIImage {
        guard k > 0.001 else { return img }
        let ext = img.extent
        var out = img
        let s = SIMD3<Float>(1, 1, 1) + (scale - SIMD3<Float>(1, 1, 1)) * k, b = bias * k
        let m = CIFilter.colorMatrix()
        m.inputImage = out
        m.rVector = CIVector(x: CGFloat(s.x), y: 0, z: 0, w: 0)
        m.gVector = CIVector(x: 0, y: CGFloat(s.y), z: 0, w: 0)
        m.bVector = CIVector(x: 0, y: 0, z: CGFloat(s.z), w: 0)
        m.biasVector = CIVector(x: CGFloat(b.x), y: CGFloat(b.y), z: CGFloat(b.z), w: 0)
        out = m.outputImage ?? out
        let g = CIFilter.gammaAdjust()
        g.inputImage = out
        g.power = 1 + (gamma - 1) * k
        out = g.outputImage ?? out
        let hs = CIFilter.highlightShadowAdjust()
        hs.inputImage = out
        hs.shadowAmount = shadows * k
        hs.highlightAmount = 1 - highlights * k
        out = hs.outputImage ?? out
        let u = CIFilter.unsharpMask()
        u.inputImage = out.clampedToExtent()
        u.radius = Float(max(ext.width, ext.height)) * 0.015
        u.intensity = localContrast * k
        out = (u.outputImage ?? out).cropped(to: ext)
        let v = CIFilter.vibrance()
        v.inputImage = out
        v.amount = vibrance * k
        out = v.outputImage ?? out
        return out.cropped(to: ext)
    }
}
