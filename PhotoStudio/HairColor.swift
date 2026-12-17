import CoreML
import Metal
import CoreGraphics
import simd
import Vision

/// The hair colours Retouch › Hair offers, with our own target colours (sRGB 0...1).
enum HairShade: String, CaseIterable, Identifiable {
    case black = "Black", brown = "Brown", copper = "Copper", blonde = "Blonde", rose = "Rose", ash = "Ash"
    var id: String { rawValue }

    /// The colour of this hair's shadows, its middle and its shine in an ordinary photo (about 5%, 50% and 95% of real
    /// hair's pixels are darker than these).
    var ramp: [SIMD3<Float>] {
        switch self {
        case .black: return [SIMD3(0.03, 0.02, 0.02), SIMD3(0.10, 0.09, 0.08), SIMD3(0.30, 0.27, 0.26)]
        case .brown: return [SIMD3(0.10, 0.06, 0.04), SIMD3(0.29, 0.19, 0.13), SIMD3(0.58, 0.43, 0.32)]
        case .copper: return [SIMD3(0.17, 0.07, 0.03), SIMD3(0.55, 0.27, 0.13), SIMD3(0.90, 0.60, 0.40)]
        case .blonde: return [SIMD3(0.30, 0.20, 0.11), SIMD3(0.68, 0.52, 0.33), SIMD3(0.96, 0.86, 0.68)]
        case .rose: return [SIMD3(0.28, 0.11, 0.16), SIMD3(0.66, 0.36, 0.44), SIMD3(0.95, 0.70, 0.76)]
        case .ash: return [SIMD3(0.17, 0.17, 0.18), SIMD3(0.47, 0.47, 0.48), SIMD3(0.80, 0.80, 0.81)]
        }
    }
}

/// Retouch › Hair: a new colour on the hair. The hair is found once per photo by MediaPipe's hair segmenter
/// (Apache-2.0, converted by tools/models/hair.py) on the whole photo squashed to 512 x 512, as the model expects.
/// The new colour follows the hair's own light and dark strands: its shadows, middle and shine go to the shade's
/// (HairShade.ramp). On a face it stays off the eyes, bare brows and bare skin (Guards).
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

    /// The photo's hair as `mask` gives it, or an empty array when there's none: the model also takes walls, branches
    /// and cloth for hair.
    static func find(_ img: RGBAImage, faces: [FaceGeometry]) -> [UInt8] {
        guard let mask = try? shared.mask(img), isHair(mask, in: img, faces: faces) else { return [] }
        return mask
    }

    /// Whether `mask` is somebody's hair: enough of it around a face, or, without a face (from behind, say), a patch
    /// the model is mostly sure about that's on a person.
    static func isHair(_ mask: [UInt8], in img: RGBAImage, faces: [FaceGeometry]) -> Bool {
        guard mask.count == side * side else { return false }
        for f in faces {
            let r = f.box.insetBy(dx: -f.box.width * 0.5, dy: -f.box.height * 0.6), s = CGFloat(side)
            var n = 0
            for y in max(0, Int(r.minY * s))..<max(0, min(side, Int(r.maxY * s))) {
                for x in max(0, Int(r.minX * s))..<max(0, min(side, Int(r.maxX * s))) where mask[y * side + x] > 128 { n += 1 }
            }
            if CGFloat(n) > max(40, f.box.width * f.box.height * s * s * 0.15) { return true }
        }
        let likely = mask.filter { $0 > 128 }.count, sure = mask.filter { $0 > 230 }.count
        guard likely > side * side / 400, sure * 10 > likely * 6 else { return false }
        let req = VNGeneratePersonSegmentationRequest()
        req.qualityLevel = .fast
        req.outputPixelFormat = kCVPixelFormatType_OneComponent8
        try? VNImageRequestHandler(cgImage: img.cgImage(), orientation: .up).perform([req])
        guard let person = req.results?.first?.pixelBuffer else { return false }
        CVPixelBufferLockBaseAddress(person, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(person, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(person)?.assumingMemoryBound(to: UInt8.self) else { return false }
        let w = CVPixelBufferGetWidth(person), h = CVPixelBufferGetHeight(person), row = CVPixelBufferGetBytesPerRow(person)
        var on = 0
        for y in 0..<side { for x in 0..<side where mask[y * side + x] > 128 && base[y * h / side * row + x * w / side] > 128 { on += 1 } }
        return on * 2 > likely
    }

    /// `img` with its hair moved `amount` (0...1) of the way to `shade`. `faces` keeps the colour off the eyes, bare
    /// brows and bare skin.
    static func apply(_ img: RGBAImage, mask: [UInt8], shade: HairShade, amount: Float, faces: [FaceGeometry] = []) -> RGBAImage {
        guard amount > 0.001, mask.count == side * side else { return img }
        let s = min(1.0, smallSide / Double(max(img.width, img.height)))
        let small = s == 1 ? img : img.scaled(toWidth: max(1, Int(Double(img.width) * s)), height: max(1, Int(Double(img.height) * s)))
        var h = Hasher()
        h.combine(SkinRepair.key(small, faces: faces))
        mask.withUnsafeBytes { h.combine(bytes: $0) }
        let key = h.finalize()
        keptLock.lock()
        var found = kept?.key == key ? kept : nil
        keptLock.unlock()
        if found == nil {
            let g = guards(small, mask: mask, faces: faces)
            found = (key, g, tones(small, mask: mask, guards: g))
            keptLock.lock()
            kept = found
            keptLock.unlock()
        }
        return shared.run(img, mask: mask, shade: shade, amount: amount, tones: found!.tones, guards: found!.guards)
    }

    /// What was measured on the last photo, so dragging the amount doesn't measure it again.
    private static let keptLock = NSLock()
    private static var kept: (key: Int, guards: Guards, tones: (hair: SIMD3<Float>, light: Float))?

    /// The hair and the faces are measured on a copy at most this size, so the preview and the saved photo agree.
    static let smallSide = 1024.0

    /// How bright the hair in `img` is (0...1): 5%, 50% and 95% of the pixels the mask is sure about are darker. And the
    /// brightest light in the photo, which says how dim the scene is.
    static func tones(_ img: RGBAImage, mask: [UInt8], guards g: Guards) -> (hair: SIMD3<Float>, light: Float) {
        var hair = [Int](repeating: 0, count: 256), all = hair
        for y in stride(from: 0, to: img.height, by: 2) {
            let my = min(side - 1, y * side / img.height) * side
            for x in stride(from: 0, to: img.width, by: 2) {
                let i = (y * img.width + x) * 4
                let v = (299 * Int(img.pixels[i]) + 587 * Int(img.pixels[i + 1]) + 114 * Int(img.pixels[i + 2])) / 1000
                all[v] += 1
                guard mask[my + min(side - 1, x * side / img.width)] > 200 else { continue }
                if g.w > 1 {   // not the skin, eyes or brows
                    let p = i / 4, t = g.test
                    let skin = (Float(img.pixels[i]) * t[i] + Float(img.pixels[i + 1]) * t[i + 1] + Float(img.pixels[i + 2]) * t[i + 2]) / 255 + t[i + 3]
                    if skin > 0.5 || g.cut[p * 2] > 100 { continue }
                }
                hair[v] += 1
            }
        }
        func level(_ h: [Int], _ share: Double) -> Float {
            let want = Double(h.reduce(0, +)) * share
            var sum = 0
            for v in 0..<256 { sum += h[v]; if Double(sum) > want { return Float(v) / 255 } }
            return 0.25
        }
        return (SIMD3(level(hair, 0.05), level(hair, 0.5), level(hair, 0.95)), level(all, 0.98))
    }

    // MARK: Faces

    /// What keeps the colour off the faces, at w x h over the whole photo. `test` is 4 floats a pixel: on a face, the
    /// photo's red, green and blue weighted by the first three, plus the fourth, is about 0 on this person's hair and 1 on
    /// their skin, so strands over the face take the colour and the skin between them doesn't. `cut` is two bytes a pixel:
    /// where no colour goes at all (eyes, brows, nostrils and lips with bare skin around them), and how near the hair a
    /// pixel of the face is, so strands that reach past the mask fade out instead of changing colour at its edge.
    struct Guards {
        var w = 1, h = 1
        var test: [Float] = [0, 0, 0, 0]
        var cut: [UInt8] = [0, 0]
    }

    static func guards(_ img: RGBAImage, mask: [UInt8], faces: [FaceGeometry]) -> Guards {
        guard !faces.isEmpty else { return Guards() }
        let W = img.width, H = img.height
        var out = Guards(w: W, h: H, test: [Float](repeating: 0, count: W * H * 4), cut: [UInt8](repeating: 0, count: W * H * 2))
        var weight = [Float](repeating: 0, count: W * H)
        for f in faces { addGuard(f, img, mask, &out, &weight) }
        return out
    }

    private static func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// How much a pixel counts as hair for a `test` value; the shader does the same.
    private static func hairLike(_ p: Float) -> Float { 1 - smoothstep(0.35, 0.75, p) }

    private static func addGuard(_ f: FaceGeometry, _ img: RGBAImage, _ mask: [UInt8], _ out: inout Guards, _ weight: inout [Float]) {
        let W = img.width, H = img.height, meshed = f.mesh.count == 478
        let fw = Float(f.box.width) * Float(W)
        let brows = meshed ? FaceAnalyzer.meshBrows.map { b in (b.upper + b.lower.reversed()).map { f.mesh[$0] } } : [f.leftBrow, f.rightBrow].filter { $0.count > 2 }
        let eyes = SkinRepair.eyeOpenings(f)
        // The face with its forehead.
        var outline = FaceAnalyzer.faceOval.filter { _ in meshed }.map { f.mesh[$0] }
        if !meshed {
            let lift = f.box.height * 0.25
            outline = FaceAnalyzer.hull(f.contour + (f.leftBrow + f.rightBrow).map { CGPoint(x: $0.x, y: $0.y - lift) })
        }
        guard fw > 12, outline.count > 4, eyes.count == 2 else { return }
        let box = outline.reduce(CGRect(origin: outline[0], size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
        let x0 = max(0, Int((box.minX - box.width * 0.3) * CGFloat(W))), x1 = min(W, Int((box.maxX + box.width * 0.3) * CGFloat(W)) + 1)
        let y0 = max(0, Int((box.minY - box.height * 0.3) * CGFloat(H))), y1 = min(H, Int((box.maxY + box.height * 0.1) * CGFloat(H)) + 1)
        let w = x1 - x0, h = y1 - y0, n = w * h
        guard w > 8, h > 8 else { return }
        func fill(_ polys: [[CGPoint]], _ grow: CGFloat, _ feather: Float) -> [Float] {
            SkinRepair.polygonMask(polys.map { FaceAnalyzer.scaled($0, grow) }, W, H, x0, y0, w, h, feather: max(1, Int(feather)))
        }
        let face = fill([outline], 1.04, fw / 30), lips = fill([f.outerLips], 1.2, fw / 90), nose = fill([f.nose], 1.2, fw / 90)
        let reach = fill([outline], 1.15, fw / 20)   // the hairline, where the mask ends
        let eyeArea = fill(eyes, 1.35, fw / 90), browArea = fill(brows, 1.3, fw / 70)
        var rgb = [SIMD3<Float>](repeating: .zero, count: n), hairy = [Float](repeating: 0, count: n)
        for y in 0..<h {
            let my = min(side - 1, (y0 + y) * side / H) * side
            for x in 0..<w {
                let i = ((y0 + y) * W + x0 + x) * 4
                rgb[y * w + x] = SIMD3(Float(img.pixels[i]), Float(img.pixels[i + 1]), Float(img.pixels[i + 2])) / 255
                hairy[y * w + x] = Float(mask[my + min(side - 1, (x0 + x) * side / W)]) / 255
            }
        }

        // This person's hair (sure of the mask, outside the face) and skin (below the eyes, where a fringe seldom reaches).
        let eyeY = eyes.joined().map(\.y).reduce(0, +) / CGFloat(max(1, eyes.joined().count))
        var hair: [SIMD3<Float>] = [], skin: [SIMD3<Float>] = [], covered: [SIMD3<Float>] = []
        for y in 0..<h {
            let below = CGFloat(y0 + y) / CGFloat(H) > eyeY
            for x in 0..<w {
                let p = y * w + x
                if hairy[p] > 0.9, face[p] < 0.05 { hair.append(rgb[p]) }
                if below, face[p] > 0.95, eyeArea[p] + browArea[p] + lips[p] < 0.01 { if hairy[p] < 0.5 { skin.append(rgb[p]) } else { covered.append(rgb[p]) } }
            }
        }
        if skin.count < covered.count / 4 { skin += covered }   // the mask took in the whole face
        var p = [Float](repeating: 1, count: n)                   // 0 on hair, 1 on skin
        let (t, trust) = separate(hair, skin)
        if trust > 0 {
            for q in 0..<n { p[q] = simd_dot(rgb[q], SIMD3(t.x, t.y, t.z)) + t.w }
            for y in 0..<h { for x in 0..<w {
                let q = y * w + x, d = (y0 + y) * W + x0 + x
                let k = max(face[q], reach[q] * (1 - smoothstep(0.8, 0.98, hairy[q]))) * trust
                if k > max(0.002, weight[d]) { weight[d] = k; for c in 0..<4 { out.test[d * 4 + c] = t[c] * k } }   // the nearest face's
            } }
        }

        // Eyes, brows, nostrils and lips can be as dark as hair: left out where the skin around them is bare. Under a
        // fringe they're part of it.
        var bare = [Float](repeating: 0, count: n), around = bare, sure = bare
        for q in 0..<n {
            bare[q] = 1 - hairLike(p[q])
            around[q] = face[q] * (1 - min(1, eyeArea[q] + browArea[q] + lips[q]))
            sure[q] = smoothstep(0.4, 0.85, hairy[q])
        }
        let open = SkinRepair.maskedBlur(bare, around, w, h, max(2, Int(fw / 16)))
        let near = SkinRepair.boxBlur(sure, w, h, max(1, Int(fw / 14)))
        for y in 0..<h { for x in 0..<w {
            let q = y * w + x, d = ((y0 + y) * W + x0 + x) * 2
            let cut = max(eyeArea[q] * smoothstep(0.15, 0.4, open[q]), max(browArea[q], max(lips[q], nose[q])) * smoothstep(0.45, 0.75, open[q]))
            out.cut[d] = max(out.cut[d], UInt8(min(1, cut) * 255))
            out.cut[d + 1] = max(out.cut[d + 1], UInt8(smoothstep(0.02, 0.5, near[q]) * face[q] * trust * 255))
        } }
    }

    /// The straight scale in red, green and blue that tells `hair` (0) from `skin` (1) best, given how much each varies,
    /// and how far to trust it (0...1): not at all when there's too little of either or they look alike, as blonde hair
    /// and fair skin do.
    private static func separate(_ hair: [SIMD3<Float>], _ skin: [SIMD3<Float>]) -> (test: SIMD4<Float>, trust: Float) {
        guard hair.count > 40, skin.count > 40 else { return (.zero, 0) }
        func spread(_ v: [SIMD3<Float>]) -> (mean: SIMD3<Float>, cov: simd_float3x3) {
            let m = v.reduce(SIMD3<Float>.zero, +) / Float(v.count)
            var c = simd_float3x3()
            for q in v { let d = q - m; c += simd_float3x3(d * d.x, d * d.y, d * d.z) }
            return (m, c * (1 / Float(v.count)))
        }
        let a = spread(hair), b = spread(skin), gap = b.mean - a.mean
        let w = (a.cov + b.cov + simd_float3x3(diagonal: SIMD3(repeating: 2e-4))).inverse * gap
        let d = simd_dot(w, gap)
        guard d > 4 else { return (.zero, 0) }
        // The midway point (0.5) sits where hair and skin are equally far in their own spreads.
        let sa = simd_dot(w, a.cov * w).squareRoot(), sb = simd_dot(w, b.cov * w).squareRoot()
        let mid = min(max(sa / max(sa + sb, 1e-6), 0.3), 0.7)
        let k = 0.5 / (mid * d)
        return (SIMD4(w * k, -simd_dot(w, a.mean) * k), smoothstep(4, 8, d))
    }

    private func run(_ img: RGBAImage, mask: [UInt8], shade: HairShade, amount: Float, tones: (hair: SIMD3<Float>, light: Float), guards g: Guards) -> RGBAImage {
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
        let test = tex(.rgba16Float, g.w, g.h)   // half floats: iOS GPUs can't smooth between 32-bit ones
        g.test.map { Float16($0) }.withUnsafeBytes { test.replace(region: MTLRegionMake2D(0, 0, g.w, g.h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: g.w * 8) }
        let cut = tex(.rg8Unorm, g.w, g.h)
        g.cut.withUnsafeBytes { cut.replace(region: MTLRegionMake2D(0, 0, g.w, g.h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: g.w * 2) }
        let dst = tex(.rgba8Unorm, img.width, img.height, write: true)
        // The hair's own shadows, middle and shine go to the shade's, a little darker in a dim photo. Hair that's already
        // light keeps lighter shadows, and dark hair isn't stretched so far that its noise shows.
        let dim = min(max(tones.light / 0.9, 0.55), 1), from = tones.hair
        let ramp = shade.ramp.map { c in
            SIMD4(0.299 * c.x + 0.587 * c.y + 0.114 * c.z, -0.168736 * c.x - 0.331264 * c.y + 0.5 * c.z, 0.5 * c.x - 0.418688 * c.y - 0.081312 * c.z, 0) * dim
        }
        let shadow = min(max(from.x, ramp[0].x), ramp[0].x * 1.8), shine = ramp[2].x
        let range = max(from.z - from.x, 0.02), steep: Float = 3.2
        let low = max(shadow, shine - range * steep)
        let um = min(max((from.y - from.x) / range, 0.1), 0.9), tm = min(max((ramp[1].x - low) / (shine - low), 0.05), 0.95)
        let bend = min(max((tm - um) / (um * (1 - um)), -0.9), 0.9, max(0, range * steep / (shine - low) - 1))
        var params = [SIMD4<Float>(from.x, range, low, shine), SIMD4<Float>(bend, amount, from.y, min(1, 1.6 * range / max(shine - low, 0.01)))] + ramp
        let cb = queue.makeCommandBuffer()!
        let enc = cb.makeComputeCommandEncoder()!
        enc.setComputePipelineState(pso)
        enc.setTexture(src, index: 0)
        enc.setTexture(m, index: 1)
        enc.setTexture(dst, index: 2)
        enc.setTexture(test, index: 3)
        enc.setTexture(cut, index: 4)
        enc.setBytes(&params, length: 80, index: 0)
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

// params: [0] = the hair's shadows, how far up its shine is, and where both go; [1] = the curve's bend, the amount, the
// hair's middle brightness and how much of the fine detail to stretch;
// [2...4] = the shade's shadows, middle and shine (Y, Cb, Cr).
kernel void hairColor(texture2d<float, access::sample> src [[texture(0)]],
                      texture2d<float, access::sample> mask [[texture(1)]],
                      texture2d<float, access::write> dst [[texture(2)]],
                      texture2d<float, access::sample> test [[texture(3)]],
                      texture2d<float, access::sample> cut [[texture(4)]],
                      constant float4 *params [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]])
{
    uint w = dst.get_width(), h = dst.get_height();
    if (gid.x >= w || gid.y >= h) return;
    constexpr sampler sn(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5) / float2(w, h);
    float4 c = src.read(gid);
    float4 a = params[0], b = params[1];
    float2 f = cut.sample(sn, uv).rg;
    float hair = mask.sample(sn, uv).r;
    float t = max(smoothstep(0.4, 0.85, hair), f.g) * params[1].y;
    if (t < 0.002) { dst.write(float4(c.rgb, 1.0), gid); return; }
    // On a face: not the skin between the strands, the eyes or bare brows (HairColor.Guards).
    // The colour is looked at over about a pixel of the small copy, so noise doesn't speckle the edge.
    float4 k = test.sample(sn, uv);
    float2 s = 0.5 / float2(test.get_width(), test.get_height());
    float3 l = 0.25 * (src.sample(sn, uv - s).rgb + src.sample(sn, uv + s).rgb + src.sample(sn, uv + float2(s.x, -s.y)).rgb + src.sample(sn, uv + float2(-s.x, s.y)).rgb);
    float skin = dot(l, k.rgb) + k.a;
    t *= (1.0 - smoothstep(0.35, 0.75, skin)) * (1.0 - f.r);
    if (t < 0.002) { dst.write(float4(c.rgb, 1.0), gid); return; }
    float y = dot(c.rgb, float3(0.299, 0.587, 0.114));
    float cb = dot(c.rgb, float3(-0.168736, -0.331264, 0.5));
    float cr = dot(c.rgb, float3(0.5, -0.418688, -0.081312));
    // Shadows go to the shade's shadows and shine to its shine along a gentle curve; brighter than that levels off.
    // Much brighter than the hair's shine isn't hair: the edge of the mask over a light wall or the face.
    float smooth = dot(l, float3(0.299, 0.587, 0.114));
    float v = smooth + (y - smooth) * b.w;   // the fine detail is stretched less, or the noise of dark hair shows
    float u = (v - a.x) / a.y, range = a.w - a.z;
    t *= 1.0 - smoothstep(1.25, 2.1, u);
    // Where hair meets skin a pixel is part of each: it takes the hair's middle tone, not a shine it hasn't got. So does
    // the mask's edge over a light wall when the shade is lighter than the hair, or it would be outlined.
    float middle = (b.z - a.x) / a.y;
    float edge = u > middle ? (1.0 - smoothstep(0.85, 0.98, hair)) * smoothstep(0.0, 0.12, params[3].x - b.z) : 0.0;
    u = mix(u, middle, max(smoothstep(0.2, 0.45, skin), edge));
    float ny = u <= 1.0 ? a.z + range * (u + b.x * u * (1.0 - u))
                        : a.w + (1.0 - a.w) * (1.0 - exp(-(u - 1.0) * range * (1.0 - b.x) / (1.0 - a.w)));
    ny = max(ny, 0.0);
    float2 tint = ny < params[2].x ? params[2].yz * ny / params[2].x
                : ny < params[3].x ? mix(params[2].yz, params[3].yz, (ny - params[2].x) / (params[3].x - params[2].x))
                : mix(params[3].yz, params[4].yz, (ny - params[3].x) / (params[4].x - params[3].x));
    if (ny > params[4].x) tint = params[4].yz * (1.0 - ny) / (1.0 - params[4].x);
    y = mix(y, ny, t);
    cb = mix(cb, tint.x, t);
    cr = mix(cr, tint.y, t);
    float3 rgb = float3(y + 1.402 * cr, y - 0.344136 * cb - 0.714136 * cr, y + 1.772 * cb);
    dst.write(float4(clamp(rgb, 0.0, 1.0), 1.0), gid);
}
"""
}
