import CoreML
import Metal
import CoreGraphics

/// The hair colours Retouch › Hair offers, with our own target colours (sRGB 0...1).
enum HairShade: String, CaseIterable, Identifiable {
    case black = "Black", brown = "Brown", copper = "Copper", blonde = "Blonde", rose = "Rose", ash = "Ash"
    var id: String { rawValue }

    var rgb: SIMD3<Float> {
        switch self {
        case .black: return SIMD3(0.07, 0.06, 0.06)
        case .brown: return SIMD3(0.33, 0.21, 0.14)
        case .copper: return SIMD3(0.62, 0.30, 0.15)
        case .blonde: return SIMD3(0.80, 0.66, 0.45)
        case .rose: return SIMD3(0.72, 0.38, 0.48)
        case .ash: return SIMD3(0.55, 0.55, 0.56)
        }
    }
}

/// Retouch › Hair: a new colour on the hair. The hair is found once per photo by MediaPipe's hair segmenter
/// (Apache-2.0, converted by tools/models/hair.py) on the whole photo squashed to 512 x 512, as the model expects.
/// The new colour keeps the hair's own light and dark strands: brightness is scaled towards the colour's (so
/// highlights stay highlights) and the colour itself replaces the hair's.
final class HairColor {
    static let shared = HairColor()
    static let side = 512

    private var model: MLModel?
    private let lock = NSLock()
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pso: MTLComputePipelineState

    private init() {
        device = GPU.shared.device
        queue = device.makeCommandQueue()!
        let lib = try! device.makeLibrary(source: HairColor.shader, options: nil)
        pso = try! device.makeComputePipelineState(function: lib.makeFunction(name: "hairColor")!)
    }

    private func load() throws -> MLModel {
        if let model { return model }
        guard let url = Bundle.main.url(forResource: "HairSegmenter", withExtension: "mlmodelc") else {
            throw EngineError.missingModel("HairSegmenter")
        }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuAndGPU  // a Neural Engine compile can hang (see EnhanceEngine)
        let m = try MLModel(contentsOf: url, configuration: cfg)
        model = m
        return m
    }

    /// The hair in `img` as a 512 x 512 mask (0...255) over the whole photo; nil if the model is missing.
    func mask(_ img: RGBAImage) throws -> [UInt8] {
        lock.lock()
        defer { lock.unlock() }
        let m = try load()
        let small = img.scaled(toWidth: HairColor.side, height: HairColor.side)
        let input = try MLTensors.rgbTensor(from: small, x0: 0, y0: 0, size: HairColor.side)
        let out = try m.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": input]))
        guard let arr = out.featureValue(for: "hair")?.multiArrayValue else { throw EngineError.missingModel("HairSegmenter output") }
        let n = HairColor.side * HairColor.side
        var mask = [UInt8](repeating: 0, count: n)
        if arr.dataType == .float16 {
            let p = arr.dataPointer.bindMemory(to: Float16.self, capacity: n)
            for i in 0..<n { mask[i] = UInt8(max(0, min(255, Float(p[i]) * 255 + 0.5))) }
        } else {
            for i in 0..<n { mask[i] = UInt8(max(0, min(255, arr[i].floatValue * 255 + 0.5))) }
        }
        return mask
    }

    /// The hair's average brightness (0...1) in `img`, over pixels the mask is sure about.
    static func hairBrightness(_ img: RGBAImage, mask: [UInt8]) -> Float {
        var sum: Float = 0, n: Float = 0
        let s = side
        for y in stride(from: 0, to: img.height, by: 4) {
            let my = min(s - 1, y * s / img.height)
            for x in stride(from: 0, to: img.width, by: 4) where mask[my * s + min(s - 1, x * s / img.width)] > 200 {
                let i = (y * img.width + x) * 4
                sum += (0.299 * Float(img.pixels[i]) + 0.587 * Float(img.pixels[i + 1]) + 0.114 * Float(img.pixels[i + 2])) / 255
                n += 1
            }
        }
        return n > 0 ? sum / n : 0.25
    }

    /// `img` with its hair moved `amount` (0...1) of the way to `shade`.
    static func apply(_ img: RGBAImage, mask: [UInt8], shade: HairShade, amount: Float) -> RGBAImage {
        guard amount > 0.001, mask.count == side * side else { return img }
        return shared.run(img, mask: mask, shade: shade, amount: amount, hairY: hairBrightness(img, mask: mask))
    }

    private func run(_ img: RGBAImage, mask: [UInt8], shade: HairShade, amount: Float, hairY: Float) -> RGBAImage {
        func tex(_ fmt: MTLPixelFormat, _ w: Int, _ h: Int, write: Bool = false) -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fmt, width: w, height: h, mipmapped: false)
            d.usage = write ? [.shaderRead, .shaderWrite] : [.shaderRead]
            d.storageMode = .shared
            return device.makeTexture(descriptor: d)!
        }
        let src = tex(.rgba8Unorm, img.width, img.height)
        img.pixels.withUnsafeBytes { src.replace(region: MTLRegionMake2D(0, 0, img.width, img.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: img.width * 4) }
        let m = tex(.r8Unorm, HairColor.side, HairColor.side)
        mask.withUnsafeBytes { m.replace(region: MTLRegionMake2D(0, 0, HairColor.side, HairColor.side), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: HairColor.side) }
        let dst = tex(.rgba8Unorm, img.width, img.height, write: true)
        // Target colour in YCbCr; brightness is scaled by the target's over the hair's own, within limits.
        let c = shade.rgb
        let ty = 0.299 * c.x + 0.587 * c.y + 0.114 * c.z
        var params = SIMD4<Float>(min(max(ty / max(hairY, 0.03), 0.45), 3.2),
                                  -0.168736 * c.x - 0.331264 * c.y + 0.5 * c.z,
                                  0.5 * c.x - 0.418688 * c.y - 0.081312 * c.z, amount)
        let cb = queue.makeCommandBuffer()!
        let enc = cb.makeComputeCommandEncoder()!
        enc.setComputePipelineState(pso)
        enc.setTexture(src, index: 0)
        enc.setTexture(m, index: 1)
        enc.setTexture(dst, index: 2)
        enc.setBytes(&params, length: 16, index: 0)
        let tw = pso.threadExecutionWidth, th = max(1, pso.maxTotalThreadsPerThreadgroup / tw)
        enc.dispatchThreads(MTLSize(width: img.width, height: img.height, depth: 1), threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        var out = RGBAImage(width: img.width, height: img.height)
        out.pixels.withUnsafeMutableBytes { dst.getBytes($0.baseAddress!, bytesPerRow: img.width * 4, from: MTLRegionMake2D(0, 0, img.width, img.height), mipmapLevel: 0) }
        return out
    }

    static let shader = """
#include <metal_stdlib>
using namespace metal;

// params: x = brightness scale, y, z = the target's Cb and Cr, w = amount.
kernel void hairColor(texture2d<float, access::sample> src [[texture(0)]],
                      texture2d<float, access::sample> mask [[texture(1)]],
                      texture2d<float, access::write> dst [[texture(2)]],
                      constant float4 &params [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]])
{
    uint w = dst.get_width(), h = dst.get_height();
    if (gid.x >= w || gid.y >= h) return;
    constexpr sampler sn(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5) / float2(w, h);
    float4 c = src.read(gid);
    float t = smoothstep(0.4, 0.85, mask.sample(sn, uv).r) * params.w;
    if (t < 0.002) { dst.write(float4(c.rgb, 1.0), gid); return; }
    float y = dot(c.rgb, float3(0.299, 0.587, 0.114));
    float cb = dot(c.rgb, float3(-0.168736, -0.331264, 0.5));
    float cr = dot(c.rgb, float3(0.5, -0.418688, -0.081312));
    // Lighter colours lift along a curve, so the brightest strands don't burn out; darker ones scale down.
    float k = params.x;
    float ny = k >= 1.0 ? 1.0 - pow(1.0 - y, k) : y * k;
    // The colour follows the new brightness: deep in the shadows, full in the mid-tones, paler in highlights.
    float sat = smoothstep(0.0, 0.25, ny) * (1.0 - 0.5 * smoothstep(0.7, 1.0, ny));
    float ncb = params.y * sat * 0.95, ncr = params.z * sat * 0.95;
    y = mix(y, ny, t);
    cb = mix(cb, ncb, t);
    cr = mix(cr, ncr, t);
    float3 rgb = float3(y + 1.402 * cr, y - 0.344136 * cb - 0.714136 * cr, y + 1.772 * cb);
    dst.write(float4(clamp(rgb, 0.0, 1.0), 1.0), gid);
}
"""
}
