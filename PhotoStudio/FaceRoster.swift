import Accelerate
import CoreGraphics

/// The sliders' values for a video: a shape, Smooth and Retouch values for each person.
struct VideoLooks: Equatable {
    var faces: [Int: FaceShape] = [:]   // by the person's number in the video's FaceRoster; the first one found is 0

    subscript(face: Int) -> FaceShape {
        get { faces[face] ?? FaceShape() }
        set { faces[face] = newValue }
    }
    var isOff: Bool { faces.values.allSatisfy { $0.isOff && $0.retouch.isOff && $0.smooth <= 0.001 } }
}

/// What a face looks like, to know it again: its colours at the mesh's 478 points, evened out for brightness and for
/// light from a side. Points on the far side of a turned head show something else, so they're left out.
struct FaceColours {
    static let count = 478
    var values: [Float]    // every point's red, then its greens, then its blues; 0 where the point is hidden
    var seen: [Float]      // 1 where the point is in view

    /// 0 for the same face, about 0.5 for two different people: one minus how well the colours both faces show agree.
    func distance(to other: FaceColours) -> Float {
        let n = Self.count
        guard values.count == 3 * n, other.values.count == 3 * n else { return 2 }
        let both = vDSP.multiply(seen, other.seen), points = vDSP.sum(both)
        guard points >= 150 else { return 2 }   // seen from opposite sides
        var agree: Float = 0
        for k in 0..<3 {
            let a = vDSP.multiply(values[(k * n)..<((k + 1) * n)], both), b = vDSP.multiply(other.values[(k * n)..<((k + 1) * n)], both)
            let ma = vDSP.sum(a) / points, mb = vDSP.sum(b) / points
            let va = vDSP.sumOfSquares(a) / points - ma * ma, vb = vDSP.sumOfSquares(b) / points - mb * mb
            agree += (vDSP.dot(a, b) / points - ma * mb) / max(1e-4, va * vb).squareRoot()
        }
        return 1 - agree / 3
    }
}

/// Who is who in a video, so each person keeps their own sliders through cuts, jumps and loops, in the player and the
/// saved video alike. It lives only as long as the video is open and is never stored.
struct FaceRoster {
    private struct Person {
        let id: Int
        var looks: [FaceColours]   // from different sides and in different light
        var met: Set<Int> = []     // people who were in the picture at the same time, so are someone else

        func distance(_ c: FaceColours) -> Float { looks.reduce(2) { min($0, $1.distance(to: c)) } }
    }

    /// The person a tracker's face was last taken for. Each tracker keeps its own.
    struct Held {
        var id: Int
        var sure: Bool   // it has looked just like them, so it can show more of what they look like
        var colours: FaceColours   // in the last frame
    }

    private var people: [Person] = []
    private var next = 0

    static let same: Float = 0.1, different: Float = 0.22
    private static let most = 24   // looks kept for each person

    /// The people these faces of one frame are, by number. `held` is what they were in the last frame, by track: a
    /// followed face stays the same person unless it clearly looks like another one.
    mutating func name(_ faces: [(track: Int, colours: FaceColours)], held: inout [Int: Held]) -> [Int] {
        let far = faces.map { f in people.map { $0.distance(f.colours) } }
        // A face found afresh that looks just like one of the last frame's is still them: the picture only flashed or jumped.
        for face in faces where held[face.track] == nil {
            let left = held.filter { h in !faces.contains { $0.track == h.key } }.map { (track: $0.key, far: $0.value.colours.distance(to: face.colours)) }
            if let near = left.min(by: { $0.far < $1.far }), near.far < Self.different { held[face.track] = held.removeValue(forKey: near.track) }
        }
        // While only one person has ever been seen, a face on its own is that person, however different it looks: a
        // video of one person must never lose their sliders.
        let several = people.count > 1 || faces.count > 1
        var pairs: [(cost: Float, face: Int, person: Int)] = []
        for (f, face) in faces.enumerated() {
            for (p, person) in people.enumerated() {
                let mine = held[face.track]?.id == person.id
                if several, !mine, far[f][p] > Self.different { continue }
                pairs.append((far[f][p] - (mine ? Self.same : 0), f, p))
            }
        }
        var who = [Int?](repeating: nil, count: faces.count)   // places in `people`
        for pair in pairs.sorted(by: { $0.cost < $1.cost }) where who[pair.face] == nil && !who.contains(pair.person) {
            who[pair.face] = pair.person
        }

        var now: [Int: Held] = [:]
        for (f, face) in faces.enumerated() {
            if let p = who[f] {
                let d = far[f][p], others = far[f].enumerated().filter { $0.offset != p }.map(\.element).min() ?? 2
                let before = held[face.track]
                let sure = d < Self.same || (before?.id == people[p].id && before?.sure == true)
                if sure, d > 0.04, d < 0.25, others > d + Self.same, people[p].looks.count < Self.most { people[p].looks.append(face.colours) }
                now[face.track] = Held(id: people[p].id, sure: sure, colours: face.colours)
            } else {
                people.append(Person(id: next, looks: [face.colours]))
                now[face.track] = Held(id: next, sure: true, colours: face.colours)
                next += 1
            }
        }
        let here = Set(now.values.map(\.id))
        for p in people.indices where here.contains(people[p].id) { people[p].met.formUnion(here.subtracting([people[p].id])) }
        for (f, face) in faces.enumerated() where rejoin(face.track, far[f], here: here, held: &now) { break }   // `far` is out of step after one
        held = now
        return faces.map { now[$0.track]!.id }
    }

    /// Someone who came back looking too different was taken for a new person. Once the face also looks just like the
    /// other one, and they were never in the picture together, the two become one again, under the older number.
    private mutating func rejoin(_ track: Int, _ far: [Float], here: Set<Int>, held: inout [Int: Held]) -> Bool {
        guard let id = held[track]?.id, let me = people.firstIndex(where: { $0.id == id }),
              let other = far.indices.first(where: { $0 < people.count && $0 != me && far[$0] < Self.same
                  && !here.contains(people[$0].id) && !people[$0].met.contains(id) }) else { return false }
        let keep = min(me, other), drop = max(me, other), gone = people[drop].id
        people[keep].looks = Array((people[keep].looks + people[drop].looks).prefix(Self.most))
        people[keep].met.formUnion(people[drop].met)
        for p in people.indices where people[p].met.remove(gone) != nil { people[p].met.insert(people[keep].id) }
        held[track]?.id = people[keep].id
        people.remove(at: drop)
        return true
    }
}

extension FaceColours {
    /// The colours of a face in a frame. `mirrored` when the picture has been flipped left to right, so a face is
    /// still itself after Flip.
    init(of face: FaceGeometry, in img: RGBAImage, mirrored: Bool = false) {
        let n = Self.count, w = img.width, h = img.height
        values = []; seen = []
        guard face.mesh.count == n, face.meshDepth.count == n, w > 0, h > 0, face.box.width > 0 else { return }
        // The points in space, in face widths, x to the right, y down and z towards the camera.
        let wide = Float(face.box.width) * Float(w)
        var p = face.mesh.indices.map { SIMD3(Float(face.mesh[$0].x) * Float(w), Float(face.mesh[$0].y) * Float(h), Float(face.meshDepth[$0]) * Float(w)) / wide }
        if mirrored { let order = Self.mirror(p); p = order.map { p[$0] } }
        seen = Self.inView(p)
        let points = max(1, vDSP.sum(seen))

        let r = max(1, Int(wide * 0.02)), step = max(1, r / 2)
        var c = [[Float]](repeating: [Float](repeating: 0, count: n), count: 3)
        img.pixels.withUnsafeBufferPointer { px in
            for i in 0..<n where seen[i] > 0 {
                let x = Int(p[i].x * wide), y = Int(p[i].y * wide)
                var sum = SIMD3<Float>(), count: Float = 0
                for dy in stride(from: -r, through: r, by: step) {
                    for dx in stride(from: -r, through: r, by: step) {
                        let at = (min(h - 1, max(0, y + dy)) * w + min(w - 1, max(0, x + dx))) * 4
                        sum += SIMD3(Float(px[at]), Float(px[at + 1]), Float(px[at + 2]))
                        count += 1
                    }
                }
                for k in 0..<3 { c[k][i] = sum[k] / count }
            }
        }
        /// With a mean of 0 and a spread of 1 over the points in view.
        func even(_ v: [Float]) -> [Float] {
            let v = vDSP.multiply(v, seen), mean = vDSP.sum(v) / points
            let spread = max(1e-4, max(0, vDSP.sumOfSquares(v) / points - mean * mean).squareRoot())
            return (0..<n).map { (v[$0] - mean) / spread * seen[$0] }
        }
        // Light from a side shades the face evenly across: take that slope out of each colour.
        let across = even(p.map(\.x)), down = even(p.map(\.y))
        let both = vDSP.dot(across, down) / points, det = max(0.05, 1 - both * both)
        values = c.flatMap { v -> [Float] in
            let v = even(v), vx = vDSP.dot(v, across) / points, vy = vDSP.dot(v, down) / points
            let sx = (vx - both * vy) / det, sy = (vy - both * vx) / det
            return even((0..<n).map { v[$0] - sx * across[$0] - sy * down[$0] })
        }
    }

    /// 1 for each point with nothing of the face in front of it.
    private static func inView(_ p: [SIMD3<Float>]) -> [Float] {
        p.map { a in
            for b in p where b.z > a.z + 0.05 {
                let dx = b.x - a.x, dy = b.y - a.y
                if dx * dx + dy * dy < 0.04 * 0.04 { return 0 }
            }
            return 1
        }
    }

    /// For each mesh point, the one opposite it on the other half of the face.
    private static func mirror(_ p: [SIMD3<Float>]) -> [Int] {
        let pairs = [(234, 454), (33, 263), (61, 291), (127, 356)]   // ears, eyes, mouth, temples
        var normal = SIMD3<Float>(), middle = SIMD3<Float>()
        for (l, r) in pairs { normal += p[r] - p[l]; middle += (p[r] + p[l]) / 2 }
        normal /= max(1e-6, (normal * normal).sum().squareRoot()); middle /= Float(pairs.count)
        return p.map { q in
            let other = q - 2 * ((q - middle) * normal).sum() * normal
            var best = 0, near = Float.infinity
            for (i, o) in p.enumerated() { let d = ((o - other) * (o - other)).sum(); if d < near { near = d; best = i } }
            return best
        }
    }
}
