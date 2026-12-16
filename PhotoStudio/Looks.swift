import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import simd

/// Adjust › Filters: colour looks of our own, each a handful of numbers (contrast, fade, saturation, warmth and a tint
/// for the shadows and one for the highlights) turned into a 3D colour table at run time. The strength slider fades
/// the table between no change and the full look.
enum Look: String, CaseIterable, Identifiable {
    case soft = "Soft", golden = "Golden", cool = "Cool", film = "Film", vivid = "Vivid", mono = "Mono", rose = "Rose", dusk = "Dusk"
    var id: String { rawValue }

    struct Recipe {
        var contrast: Float = 1     // around middle grey
        var curve: Float = 0        // 0...1 extra S-curve
        var fade: Float = 0         // lifted blacks
        var saturation: Float = 1
        var warmth: Float = 0       // -1...1
        var shadows = SIMD3<Float>(0, 0, 0)     // added to the dark tones
        var highlights = SIMD3<Float>(0, 0, 0)  // added to the light tones
    }

    var recipe: Recipe {
        switch self {
        case .soft: return Recipe(contrast: 0.92, fade: 0.05, saturation: 0.9, warmth: 0.2, highlights: SIMD3(0.015, 0.01, 0))
        case .golden: return Recipe(contrast: 1.05, curve: 0.15, saturation: 1.05, warmth: 0.7, shadows: SIMD3(0.01, 0, -0.02), highlights: SIMD3(0.03, 0.015, -0.02))
        case .cool: return Recipe(contrast: 1.02, saturation: 0.92, warmth: -0.6, shadows: SIMD3(-0.01, 0.005, 0.03))
        case .film: return Recipe(contrast: 1.0, curve: 0.35, fade: 0.04, saturation: 0.9, warmth: 0.1, shadows: SIMD3(-0.015, 0.01, 0.02), highlights: SIMD3(0.02, 0.01, -0.01))
        case .vivid: return Recipe(contrast: 1.08, curve: 0.2, saturation: 1.3)
        case .mono: return Recipe(contrast: 1.1, curve: 0.2, saturation: 0)
        case .rose: return Recipe(contrast: 0.96, fade: 0.03, saturation: 0.95, highlights: SIMD3(0.03, 0.005, 0.015))
        case .dusk: return Recipe(contrast: 1.04, curve: 0.15, saturation: 0.95, shadows: SIMD3(0.01, -0.01, 0.035), highlights: SIMD3(0.035, 0.012, -0.015))
        }
    }

    /// The look on one colour (sRGB 0...1).
    func map(_ c: SIMD3<Float>) -> SIMD3<Float> {
        let r = recipe
        var v = c
        v = SIMD3(repeating: 0.5) + (v - SIMD3(repeating: 0.5)) * r.contrast
        let s = v * v * (SIMD3(repeating: 3) - 2 * v)      // smoothstep per channel: an S-curve
        v = v + (s - v) * r.curve
        let l = (v * SIMD3(0.299, 0.587, 0.114)).sum()
        v = SIMD3(repeating: l) + (v - SIMD3(repeating: l)) * r.saturation
        v.x *= 1 + r.warmth * 0.06
        v.z *= 1 - r.warmth * 0.06
        let l2 = min(max(l, 0), 1)
        v += (r.shadows * ((1 - l2) * (1 - l2)) + r.highlights * (l2 * l2)) * 1.5
        v = SIMD3(repeating: r.fade) + v * (1 - r.fade)
        return simd_clamp(v, SIMD3(repeating: 0), SIMD3(repeating: 1))
    }

    static let cubeSize = 32
    private static let lock = NSLock()
    private static var cubes: [String: Data] = [:]

    /// The colour table for this look at `amount` (0...1), made once per look and hundredth of the slider.
    func cube(_ amount: Float) -> Data {
        let key = "\(rawValue)-\(Int((amount * 100).rounded()))"
        Look.lock.lock()
        if let d = Look.cubes[key] { Look.lock.unlock(); return d }
        Look.lock.unlock()
        let n = Look.cubeSize
        var data = [Float](repeating: 1, count: n * n * n * 4)
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let c = SIMD3(Float(r), Float(g), Float(b)) / Float(n - 1)
                    let o = c + (map(c) - c) * amount
                    let i = ((b * n + g) * n + r) * 4
                    data[i] = o.x; data[i + 1] = o.y; data[i + 2] = o.z
                }
            }
        }
        let d = data.withUnsafeBufferPointer { Data(buffer: $0) }
        Look.lock.lock()
        if Look.cubes.count > 24 { Look.cubes.removeAll() }
        Look.cubes[key] = d
        Look.lock.unlock()
        return d
    }

    /// `img` with the look at `amount`.
    func apply(_ img: CIImage, amount: Float) -> CIImage {
        guard amount > 0.001 else { return img }
        let f = CIFilter.colorCubeWithColorSpace()
        f.inputImage = img
        f.cubeDimension = Float(Look.cubeSize)
        f.cubeData = cube(amount)
        f.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        return (f.outputImage ?? img).cropped(to: img.extent)
    }
}
