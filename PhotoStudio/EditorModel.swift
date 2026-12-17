import SwiftUI
import Photos

enum Tool: String, CaseIterable, Identifiable {
    case enhance = "Enhance", smooth = "Smooth", retouch = "Retouch", makeup = "Makeup", blur = "Background", heal = "Remove", face = "Face", body = "Body", reshape = "Warp", adjust = "Adjust"
    var id: String { rawValue }
}

/// Holds the photo and runs every tool on the device. Enhance and Heal change the working image.
/// Smooth and Face shape are live sliders, rendered on a preview and again at full size on Save. Like the Face, Retouch and
/// Makeup sliders, Smooth shows the selected face's own value.
@MainActor
final class EditorModel: ObservableObject {
    @Published var display: UIImage?
    @Published var original: UIImage?
    @Published var busy: String?
    @Published var error: String?
    @Published var tool: Tool = .enhance
    @Published var adjust = Adjustments()   // crop, turn, flip, light and colour; the crop and turn show only in the Adjust tool
    @Published var adjustTool: AdjustTool = .crop   // the tool picked inside Adjust; Crop shows the whole picture with its frame on top
    private var autoTone: AutoTone?   // Adjust › Auto's change for this photo, found from the preview when first needed
    @Published var smooth: Float = 0        // Smooth skin on the selected face; every face has its own
    @Published var slim: Float = 0          // Jaw › Slim; every Face slider shows the selected face's values
    @Published var eyes: Float = 0
    @Published var eyeWidth: Float = 0
    @Published var eyeHeight: Float = 0
    @Published var eyeTilt: Float = 0
    @Published var eyeDistance: Float = 0
    @Published var nose: Float = 0
    @Published var noseSize: Float = 0
    @Published var noseWidth: Float = 0
    @Published var noseLift: Float = 0
    @Published var noseTip: Float = 0
    @Published var size: Float = 0          // size, width, perspective, jaw, chin, lips, smile, smirk and forehead use the MediaPipe face mesh
    @Published var width: Float = 0
    @Published var headHeight: Float = 0
    @Published var perspective: Float = 0
    @Published var positionX: Float = 0     // Face › Turn: the oval's place across and down the face, in half-widths and half-heights
    @Published var positionY: Float = 0
    @Published var jaw: Float = 0
    @Published var chin: Float = 0
    @Published var jawSize: Float = 0
    @Published var define: Float = 0
    @Published var jawLength: Float = 0
    @Published var lips: Float = 0
    @Published var lipSize: Float = 0
    @Published var lipWidth: Float = 0
    @Published var browThick: Float = 0
    @Published var browLift: Float = 0
    @Published var browShape: Float = 0
    @Published var browTilt: Float = 0
    @Published var browRaise: Float = 0
    @Published var smile: Float = 0
    @Published var smirk: Float = 0
    @Published var forehead: Float = 0
    @Published var teeth: Float = 0         // Retouch: whiten teeth, brighten eyes, even skin tone (the selected face's values)
    @Published var brightEyes: Float = 0
    @Published var tone: Float = 0
    @Published var blemish: Float = 0       // Retouch › Skin: Blemishes, Wrinkles and Under eyes (SkinRepair)
    @Published var wrinkles: Float = 0
    @Published var underEyes: Float = 0
    @Published var makeupLips: Float = 0    // Makeup, stored with the face's Retouch values
    @Published var makeupBlush: Float = 0
    @Published var makeupBrows: Float = 0
    @Published var makeupLiner: Float = 0
    @Published var linerStyle: LinerStyle = .winged   // Makeup › Eyeliner's look on the selected face
    @Published var hairShade: HairShade = .brown   // Retouch › Hair: the colour, and how far the hair goes to it
    @Published var hairAmount: Float = 0
    /// The hair on the photo (HairColor.side square, over the whole photo), found the first time Hair is used.
    private(set) var hairMask: [UInt8]? { didSet { hairVersion &+= 1 } }
    private var hairVersion = 0
    private var hairStale = false   // part of the photo was removed or put back, so the hair is looked for again
    @Published private(set) var findingHair = false
    @Published private(set) var hairFound: Bool?   // nil until looked for
    @Published var bodyWaist: Float = 0     // Body: waist and legs -1...1, taller 0...1, on every person found
    @Published var bodyLegs: Float = 0
    @Published var bodyTaller: Float = 0
    var bodyShape: BodyShape { BodyShape(waist: bodyWaist, legs: bodyLegs, taller: bodyTaller) }
    /// The people's joints on the photo, found the first time Body is needed (nil until then).
    @Published private(set) var bodies: [BodyGeometry]?
    @Published var blur: Float = 0          // Blur: background blur strength, 0...1
    @Published private(set) var findingPeople = false
    @Published var brush: Float = 0.025      // heal brush radius as a fraction of the image width
    @Published var faceCount = 0
    var reshaping: Bool { tool == .reshape }  // the Reshape tab: a one-finger drag on a face pushes it
    @Published var reshapeSize: Float = 0.22  // Reshape brush radius as a fraction of the face's width
    @Published var reshapeStrength: Float = 1 // how far the content moves for each point the finger moves
    @Published var timings: [(String, Double)] = []
    /// A short message for the person (shown as a toast); `infoID` changes with each one, so a repeat shows again.
    @Published var info: String = "" { didSet { infoID &+= 1 } }
    @Published private(set) var infoID = 0
    /// Changed since it was opened or last saved, so closing it asks first.
    @Published private(set) var edited = false
    private var details: PhotoDetails?   // when and with what the photo was taken, for the saved copy
    private var edit = 0         // a number for the photo's current state; undo goes back to an earlier one
    private var newestEdit = 0
    private var savedEdit = 0    // the state that was opened or last saved

    private(set) var working: RGBAImage?     // full resolution, after Enhance/Heal
    private(set) var preview: RGBAImage? { didSet { sourceVersion &+= 1 } }   // long side <= previewSide, for live sliders
    @Published private(set) var faces: [FaceGeometry] = [] { didSet { sourceVersion &+= 1 } }
    private(set) var sourceVersion = 0       // changes with the preview photo or the faces, so cached renders aren't reused
    @Published private(set) var selectedFace: Int?   // the face the Face and Reshape tabs edit
    private var shapes: [FaceShape] = []             // Face tab values for each face, same order as `faces`
    private var smoothed: (version: Int, smooth: [Float], retouch: [FaceRetouch], hair: HairKey, image: RGBAImage)?  // the preview after Smooth and Retouch, reused while Blur or Face values move
    private var blurred: (version: Int, smooth: [Float], retouch: [FaceRetouch], hair: HairKey, blur: Float, edits: Int, cut: BackgroundChoice, image: RGBAImage)?  // and after Blur, reused while only Face values move
    private var warped: (version: Int, smooth: [Float], retouch: [FaceRetouch], hair: HairKey, blur: Float, edits: Int, cut: BackgroundChoice, shapes: [FaceShape], body: BodyShape, image: RGBAImage)?  // and after the Face warp, reused while only Adjust moves
    /// The people on the working photo, found when Blur is first needed and again only after Enhance or Heal change it.
    @Published var personMatte: PersonMatte? { didSet { sourceVersion &+= 1 } }
    @Published var blurMode: BlurMode = .view
    @Published var blurBrush: Float = 0.04            // Blur › Brush and Erase radius as a fraction of the image width
    @Published var blurOverlay: UIImage?              // the people as they'll stay sharp, tinted while Brush or Erase is on
    @Published var blurPanel: BlurPanel = .blur
    @Published var background: BackgroundChoice = .off   // Blur › Remove background
    var removeOpened = false
    var blurEdits = MatteEdits.none { didSet { blurEditsVersion &+= 1 } }   // hand-painted fixes, see EditorModel+Blur
    private var blurEditsVersion = 0
    var blurStroke: (start: UndoStep, last: CGPoint?)?   // the Blur brush stroke under way
    var workingVersion = 0      // changes with the working photo, so a cutout found for an older one is dropped
    private var rendering = false       // a preview frame is being drawn
    private var renderAgain = false     // values changed while it was drawn
    private var lastPreviewLog: CFAbsoluteTime = 0
    private var dragFrames = (count: 0, start: CFAbsoluteTime(0))   // frames shown during the current slider drag
    @Published var enhanceOn = false
    private var unenhanced: RGBAImage?  // the photo as it was before Enhance, kept while Enhance is on
    private var enhancedFull: RGBAImage?   // Enhance's own output, kept while Enhance is on, so Strength can blend again
    private var enhanceBase: RGBAImage?    // `unenhanced` at the enhanced size: Strength 0
    @Published var enhanceStrength: Float = 0.7   // how much of Enhance's output is shown over the photo before it
    let enhanceStrengthDefault: Float = 0.7
    private var strengthDrag: (base: RGBAImage, enhanced: RGBAImage, start: Float)?  // preview-size copies while dragging
    var healsSinceEnhance: [HealRecord] = []  // replayed on `unenhanced` when Enhance goes off
    // Remove › People, Brush and Erase: the area picked to remove, on the preview (see EditorModel+Remove.swift).
    @Published var healMode: HealMode = .spot
    @Published var selectionOverlay: UIImage?
    @Published var hasSelection = false
    var selection: [UInt8] = []
    var people: (version: Int, masks: [[UInt8]])?   // the person cutouts, and the `workingVersion` they were found on
    var peopleTask: (version: Int, task: Task<[[UInt8]], Never>)?
    var largeWarmed = false                         // LaMa 1024 loads the first time People, Brush or Erase opens
    var brushStroke: CGPoint?                       // the last point of the brush stroke under way
    var lastOverlay: CFAbsoluteTime = 0
    private var warmedUp = false
    private var history = UndoHistory()
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    private var sliderStart: UndoStep?  // the state when a slider drag began
    private var reshape: (start: UndoStep, face: Int, base: [FacePush], path: [CGPoint], r: CGFloat, strength: CGFloat, added: [FacePush],
                          sliders: [WarpOp], full: Bool)?  // the Reshape drag under way, with the slider warp it's made under

    let maxWorkingSide = 4032
    let previewSide = 1600

    var hasImage: Bool { working != nil }
    var previewSize: CGSize { preview.map { CGSize(width: $0.width, height: $0.height) } ?? .zero }

    /// Outline guides for the Face and Reshape tabs, on every face, each following its own Slim, Jaw and Chin values and pushes.
    /// `selected` marks the face the sliders change. `minGap` is the smallest gap between a face and its guide, in preview pixels.
    func faceGuides(minGap: CGFloat) -> [(curves: [[CGPoint]], selected: Bool)] {
        guard let prev = preview else { return [] }
        return faces.indices.map { i in
            var s = i < shapes.count ? shapes[i] : FaceShape()
            if i == selectedFace { s = sliderShape(keeping: s) }
            return (FaceAnalyzer.guideCurves(for: faces[i], width: prev.width, height: prev.height, shape: s, minGap: minGap), i == selectedFace)
        }
    }

    /// Whether the selected face has the MediaPipe mesh that every Face slider but Slim jawline, Eyes and Nose needs.
    var selectedHasMesh: Bool { selectedFace.map { $0 < faces.count && !faces[$0].mesh.isEmpty } ?? false }

    // MARK: Which face the Face and Reshape tabs edit

    /// Selects the face whose area holds `point` (preview pixels) and shows its own slider values.
    /// Where face areas overlap, the face whose centre is nearest wins. A tap outside every face changes nothing.
    func selectFace(at point: CGPoint) {
        guard let i = faceIndex(at: point), i != selectedFace else { return }
        storeShape()
        selectedFace = i
        showSliders(shapes[i])
        renderPreview()
    }

    /// The face whose area holds `point` (preview pixels), nearest centre first where areas overlap.
    private func faceIndex(at point: CGPoint) -> Int? {
        guard let prev = preview else { return nil }
        let p = CGPoint(x: point.x / CGFloat(prev.width), y: point.y / CGFloat(prev.height))
        let hits = faces.indices.filter { faces[$0].box.insetBy(dx: -faces[$0].box.width * 0.15, dy: -faces[$0].box.height * 0.15).contains(p) }
        return hits.min(by: { centreDistance(faces[$0], p) < centreDistance(faces[$1], p) })
    }

    /// How far a normalised point is from the middle of a face, in widths of the photo.
    private func centreDistance(_ f: FaceGeometry, _ p: CGPoint) -> CGFloat {
        let tall = previewSize.width > 0 ? previewSize.height / previewSize.width : 1
        return hypot(f.box.midX - p.x, (f.box.midY - p.y) * tall)
    }

    /// Keeps the sliders' values as the selected face's own.
    private func storeShape() {
        guard let i = selectedFace, i < shapes.count else { return }
        shapes[i] = sliderShape(keeping: shapes[i])
    }

    /// `base` (for its pushes) with the sliders' current values.
    func sliderShape(keeping base: FaceShape) -> FaceShape {
        var v = base
        v.slim = slim; v.eyes = eyes; v.nose = nose
        v.eyeWidth = eyeWidth; v.eyeHeight = eyeHeight; v.eyeTilt = eyeTilt; v.eyeDistance = eyeDistance
        v.noseSize = noseSize; v.noseWidth = noseWidth; v.noseLift = noseLift; v.noseTip = noseTip
        v.size = size; v.width = width; v.headHeight = headHeight; v.perspective = perspective; v.positionX = positionX; v.positionY = positionY
        v.jaw = jaw; v.chin = chin; v.jawSize = jawSize; v.define = define; v.jawLength = jawLength; v.lips = lips; v.lipSize = lipSize; v.lipWidth = lipWidth;
        v.browThick = browThick; v.browLift = browLift; v.browShape = browShape; v.browTilt = browTilt; v.browRaise = browRaise; v.smile = smile; v.smirk = smirk; v.forehead = forehead
        v.retouch = retouchValues
        v.smooth = smooth
        return v
    }

    /// Shows a face's own values on the sliders.
    private func showSliders(_ v: FaceShape) {
        slim = v.slim; eyes = v.eyes; nose = v.nose
        eyeWidth = v.eyeWidth; eyeHeight = v.eyeHeight; eyeTilt = v.eyeTilt; eyeDistance = v.eyeDistance
        noseSize = v.noseSize; noseWidth = v.noseWidth; noseLift = v.noseLift; noseTip = v.noseTip
        size = v.size; width = v.width; headHeight = v.headHeight; perspective = v.perspective; positionX = v.positionX; positionY = v.positionY
        jaw = v.jaw; chin = v.chin; jawSize = v.jawSize; define = v.define; jawLength = v.jawLength; lips = v.lips; lipSize = v.lipSize; lipWidth = v.lipWidth;
        browThick = v.browThick; browLift = v.browLift; browShape = v.browShape; browTilt = v.browTilt; browRaise = v.browRaise; smile = v.smile; smirk = v.smirk; forehead = v.forehead
        showRetouch(v.retouch)
        smooth = v.smooth
    }

    /// The Retouch and Makeup sliders as the selected face's values.
    private var retouchValues: FaceRetouch {
        FaceRetouch(teeth: teeth, eyes: brightEyes, tone: tone, blemish: blemish, wrinkles: wrinkles, underEyes: underEyes,
                    lips: makeupLips, blush: makeupBlush, brows: makeupBrows, liner: makeupLiner, linerStyle: linerStyle.rawValue)
    }

    private func showRetouch(_ r: FaceRetouch) {
        teeth = r.teeth; brightEyes = r.eyes; tone = r.tone
        blemish = r.blemish; wrinkles = r.wrinkles; underEyes = r.underEyes
        makeupLips = r.lips; makeupBlush = r.blush; makeupBrows = r.brows; makeupLiner = r.liner
        linerStyle = LinerStyle(rawValue: r.linerStyle) ?? .winged
    }

    /// Whether any Retouch slider is moved on the selected face.
    var retouchMoved: Bool { !retouchValues.withoutMakeup.isOff || hairAmount > 0.001 }

    /// Whether any Makeup slider is moved on the selected face.
    var makeupMoved: Bool { retouchValues.usesMakeup }

    /// Picks the selected face's Eyeliner look (one undo step when it has eyeliner; at zero the photo doesn't change).
    func setLinerStyle(_ style: LinerStyle) {
        guard style != linerStyle else { return }
        guard makeupLiner > 0.001 else { linerStyle = style; storeShape(); return }
        sliderEditing(true)
        linerStyle = style
        sliderEditing(false)
        renderPreview()
    }

    /// Picks the hair colour (one undo step when the hair is already coloured).
    func setHairShade(_ shade: HairShade) {
        guard shade != hairShade else { return }
        guard hairAmount > 0.001 else { hairShade = shade; return }
        sliderEditing(true)
        hairShade = shade
        sliderEditing(false)
        renderPreview()
    }

    /// Puts every Retouch slider on the selected face back to zero (one undo step). Its Makeup and Face values stay.
    func resetRetouch() {
        sliderEditing(true)
        showRetouch(retouchValues.onlyMakeup)
        hairAmount = 0
        sliderEditing(false)
        renderPreview()
    }

    /// Takes the selected face's makeup off (one undo step). Its Retouch and Face values stay.
    func resetMakeup() {
        sliderEditing(true)
        showRetouch(retouchValues.withoutMakeup)
        sliderEditing(false)
        renderPreview()
    }

    /// Starts the Face tab on the biggest face, with every face's sliders at zero.
    /// Starts the photo with the faces found in it.
    func showFaces(_ found: [FaceGeometry]) {
        faces = found
        faceCount = found.count
        resetFaces()
    }

    private func resetFaces() {
        shapes = Array(repeating: FaceShape(), count: faces.count)
        selectedFace = faces.indices.max(by: { faces[$0].box.width < faces[$1].box.width })
        showSliders(FaceShape())
    }

    /// After faces are found again (Enhance on or off), gives each new face the values of the old face nearest it,
    /// so settings and the selection stay with the same person.
    private func carryShapes(to found: [FaceGeometry]) {
        storeShape()
        let old = faces, oldShapes = shapes, oldSel = selectedFace
        func nearest(_ f: FaceGeometry) -> Int? {
            let c = CGPoint(x: f.box.midX, y: f.box.midY)
            return old.indices.filter { centreDistance(old[$0], c) < max(old[$0].box.width, f.box.width) * 0.5 }
                .min(by: { centreDistance(old[$0], c) < centreDistance(old[$1], c) })
        }
        let match = found.map(nearest)
        faces = found
        shapes = match.map { $0.map { oldShapes[$0] } ?? FaceShape() }
        selectedFace = match.firstIndex(where: { $0 != nil && $0 == oldSel })
            ?? found.indices.max(by: { found[$0].box.width < found[$1].box.width })
        showSliders(selectedFace.map { shapes[$0] } ?? FaceShape())
    }

    // MARK: Reshape (drag a face to push it)

    /// Starts a Reshape drag at `point` (preview pixels) on the face under it, selecting that face first.
    /// Returns false when the finger isn't on a face, so the drag can pan instead.
    func beginReshape(at point: CGPoint) -> Bool {
        guard busy == nil, reshape == nil, let i = faceIndex(at: point), let prev = preview else { return false }
        if i != selectedFace {
            storeShape()
            selectedFace = i
            showSliders(shapes[i])
        }
        // Size and strength are read once, so moving them mid-drag can't change a push already under way.
        let r = faces[i].box.width * CGFloat(reshapeSize) * CGFloat(prev.width)
        // Pushes go under the sliders, so a slider moved later carries them along. The slider warp is read once here.
        let noPushes = shapes.map { var s = $0; s.pushes = []; return s }
        let sliders = FaceAnalyzer.warpOps(faces: faces, shapes: noPushes, width: prev.width, height: prev.height)
        reshape = (undoStep(.unchanged), i, shapes[i].pushes, [point], r, CGFloat(reshapeStrength), [], sliders, false)
        return true
    }

    /// Follows the finger (preview pixels). The path is cut into short steps, each pushing the content from the previous
    /// step to the next, so a long or curved drag carries the face along without folding. Going back the way it came
    /// takes the last steps out again, so rubbing back and forth doesn't smear.
    func moveReshape(to point: CGPoint) {
        guard var d = reshape, let prev = preview, d.face < shapes.count else { return }
        let W = CGFloat(prev.width), H = CGFloat(prev.height)
        let step = d.r * 0.15
        // Pushes this drag may add: the overall limit less every other push (on all faces, and this face's earlier drags).
        let room = FaceAnalyzer.maxPushes - shapes.reduce(0) { $0 + $1.pushes.count } + (shapes[d.face].pushes.count - d.base.count)
        // The finger moves over the photo as the sliders show it; each push is placed where that content sits
        // before the sliders.
        func push(_ a: CGPoint, _ b: CGPoint) -> FacePush {
            let sa = FaceAnalyzer.sliderSource(SIMD2(Float(a.x), Float(a.y)), d.sliders)
            let sb = FaceAnalyzer.sliderSource(SIMD2(Float(b.x), Float(b.y)), d.sliders)
            return FacePush(x: sa.x / Float(W), y: sa.y / Float(H), r: Float(d.r / W),
                            dx: (sb.x - sa.x) * Float(d.strength / W), dy: (sb.y - sa.y) * Float(d.strength / W))
        }
        while d.path.count > 1 {
            let last = d.path[d.path.count - 1], before = d.path[d.path.count - 2]
            let to = CGVector(dx: point.x - last.x, dy: point.y - last.y), back = CGVector(dx: before.x - last.x, dy: before.y - last.y)
            guard to.dx * back.dx + to.dy * back.dy > 0.5 * hypot(to.dx, to.dy) * hypot(back.dx, back.dy) else { break }   // within 60°
            d.path.removeLast()
            d.added.removeLast()
        }
        var last = d.path[d.path.count - 1]
        while hypot(point.x - last.x, point.y - last.y) > step, d.added.count < room {
            let len = hypot(point.x - last.x, point.y - last.y)
            let next = CGPoint(x: last.x + (point.x - last.x) * step / len, y: last.y + (point.y - last.y) * step / len)
            d.added.append(push(last, next))
            d.path.append(next)
            last = next
        }
        // The rest of the way to the finger, redone on every move until it's a full step.
        let left = hypot(point.x - last.x, point.y - last.y)
        let tail = left > 0.5 && d.added.count < room ? [push(last, point)] : []
        if left > step, !d.full {   // said once a drag
            d.full = true
            info = "Warp limit reached · undo or reset a face to push more"
        }
        reshape = d
        shapes[d.face].pushes = d.base + d.added + tail
        renderPreview()
    }

    /// Ends the drag as one undo step.
    func endReshape() {
        guard let d = reshape else { return }
        reshape = nil
        storeShape()
        if d.start.shapes != shapes || d.start.selectedFace != selectedFace { pushUndo(d.start) }
    }

    /// Drops the drag under way (a second finger turned it into a pinch).
    func cancelReshape() {
        guard let d = reshape else { return }
        reshape = nil
        if d.face < shapes.count { shapes[d.face].pushes = d.base }
        renderPreview()
    }

    /// Removes the selected face's Reshape pushes (one undo step).
    func resetReshape() {
        guard let i = selectedFace, i < shapes.count, !shapes[i].pushes.isEmpty else { return }
        pushUndo(undoStep(.unchanged))
        shapes[i].pushes = []
        renderPreview()
    }

    /// The Reshape brush radius on the selected face, as a fraction of the photo's width (for the size ring).
    var reshapeRadiusFraction: CGFloat { selectedFace.map { faces[$0].box.width * CGFloat(reshapeSize) } ?? 0 }

    var selectedHasPushes: Bool { selectedFace.map { $0 < shapes.count && !shapes[$0].pushes.isEmpty } ?? false }

    // MARK: Face › Turn (drag an oval around the head to turn it)

    private var positionDrag: (face: Int, start: SIMD2<Float>)?   // the face and the oval's place when the drag began

    /// How far out the oval can go, in half-widths and half-heights of the face (1 = on the outline).
    let positionReach: Float = 1.7

    /// The Turn oval on the selected face: its centre in normalised photo coordinates (0...1), its long and short
    /// radii (fractions of the photo's width) and the direction of its short axis (radians, y down). It's drawn like a
    /// disc on the surface of the head facing out from its middle: round in the middle of the face, flatter towards
    /// the outline and beyond, with the short axis pointing at the middle. Nil when the face has no mesh.
    func positionHandle() -> (puck: CGPoint, major: CGFloat, minor: CGFloat, angle: CGFloat)? {
        guard let i = selectedFace, i < faces.count, let prev = preview,
              let o = FaceAnalyzer.positionFrame(for: faces[i], width: prev.width, height: prev.height) else { return nil }
        let W = CGFloat(prev.width), H = CGFloat(prev.height)
        let offset = o.across * o.ra * positionX + o.down * o.rb * positionY
        let puck = o.centre + offset
        let d = hypot(positionX, positionY)
        let major = CGFloat(o.ra) * 0.4 / W
        return (CGPoint(x: CGFloat(puck.x) / W, y: CGFloat(puck.y) / H), major, major * CGFloat(max(0.38, 1 - 0.5 * d * d)),
                CGFloat(atan2(offset.y, offset.x)))
    }

    /// Starts moving the selected face's Turn oval: a drag anywhere moves it (a tap on another face picks that
    /// face). Returns false when there's nothing to move, so the drag can pan instead.
    func beginPosition() -> Bool {
        guard busy == nil, positionDrag == nil, let i = selectedFace, i < faces.count, !faces[i].mesh.isEmpty else { return false }
        sliderEditing(true)
        positionDrag = (i, SIMD2(positionX, positionY))
        return true
    }

    /// Moves the oval by the finger's travel since the drag began (preview pixels). It goes up to `positionReach`
    /// out from the middle of the face, and stays on the photo.
    func movePosition(by t: CGSize) {
        guard let d = positionDrag, let prev = preview, d.face < faces.count,
              let o = FaceAnalyzer.positionFrame(for: faces[d.face], width: prev.width, height: prev.height) else { return }
        let v = SIMD2(Float(t.width), Float(t.height))
        var p = d.start + SIMD2(simd_dot(v, o.across) / o.ra, simd_dot(v, o.down) / o.rb)
        if simd_length(p) > positionReach { p *= positionReach / simd_length(p) }
        // Pull it back along the same line if it would leave the photo.
        let u = o.across * o.ra * p.x + o.down * o.rb * p.y
        var k: Float = 1
        for (c, du, side) in [(o.centre.x, u.x, Float(prev.width)), (o.centre.y, u.y, Float(prev.height))] {
            if c + du > side { k = min(k, (side - c) / du) }
            if c + du < 0 { k = min(k, -c / du) }
        }
        p *= max(0, k)
        positionX = p.x
        positionY = p.y
    }

    /// Ends the drag as one undo step.
    func endPosition() {
        guard positionDrag != nil else { return }
        positionDrag = nil
        sliderEditing(false)
    }

    /// Puts the oval back where the drag began (a second finger turned it into a pinch).
    func cancelPosition() {
        guard let d = positionDrag else { return }
        positionX = d.start.x
        positionY = d.start.y
        positionDrag = nil
        sliderEditing(false)
    }

    /// Puts the selected face's oval back in the middle (one undo step).
    func resetPosition() {
        sliderEditing(true)
        positionX = 0
        positionY = 0
        sliderEditing(false)
    }

    var positionMoved: Bool { hypot(positionX, positionY) > 0.001 }

    /// Moves the selected face's oval one step (a tenth of its reach) without a drag, for VoiceOver and keyboards.
    /// One undo step each.
    func nudgePosition(dx: Float, dy: Float) {
        guard busy == nil, let i = selectedFace, i < faces.count, !faces[i].mesh.isEmpty else { return }
        sliderEditing(true)
        var p = SIMD2(positionX + dx * positionReach / 10, positionY + dy * positionReach / 10)
        if simd_length(p) > positionReach { p *= positionReach / simd_length(p) }
        positionX = p.x
        positionY = p.y
        sliderEditing(false)
        renderPreview()
    }

    // MARK: Warm-up at launch, so the first tap on each tool isn't slow

    /// Compiles the slider GPU code, then loads the Heal and Enhance models in the background, one at a time.
    /// A tap that needs a model while it's still loading waits for that load instead of starting another.
    func warmUp() async {
        guard !warmedUp else { return }
        warmedUp = true
        let (gpuMs, gpuPeak) = await Task.detached(priority: .userInitiated) { () -> (Double, Double) in
            let meter = MemoryMeter()
            let t0 = CFAbsoluteTimeGetCurrent()
            GPU.shared.warmUp()
            Retouch.shared.warmUp()
            return ((CFAbsoluteTimeGetCurrent() - t0) * 1000, meter.stop())
        }.value
        record("Warm-up: slider GPU code", gpuMs, peakMB: gpuPeak)
        await warmModel("Face mesh") { try FaceMeshEngine.shared.warmUp() }  // small, and needed as each photo opens
        let (cutMs, cutPeak) = await Task.detached(priority: .userInitiated) { () -> (Double, Double) in
            let meter = MemoryMeter()
            let t0 = CFAbsoluteTimeGetCurrent()
            BackgroundBlur.shared.warmUp()   // the person cutout's model load is the slow part
            return ((CFAbsoluteTimeGetCurrent() - t0) * 1000, meter.stop())
        }.value
        record("Warm-up: Blur and person cutout", cutMs, peakMB: cutPeak)
        await warmModel("Heal") { try HealEngine.shared.warmUp() }  // biggest first-use cost (about 3.5 s), so first
        await warmModel("Enhance") { try EnhanceEngine.shared.warmUp() }
    }

    private func warmModel(_ name: String, _ body: @escaping @Sendable () throws -> (load: Double, run: Double)?) async {
        let (times, peak, failure) = await Task.detached(priority: .userInitiated) { () -> ((load: Double, run: Double)?, Double, String?) in
            let meter = MemoryMeter()
            do { return (try body(), meter.stop(), nil) } catch { return (nil, meter.stop(), error.localizedDescription) }
        }.value
        if let failure {
            record("Warm-up: \(name) failed (\(failure))", 0, peakMB: peak)
        } else if let times {  // nil when a tap loaded the model first
            record("Warm-up: \(name) model", times.load + times.run, peakMB: peak,
                   extra: ["load_ms": times.load, "first_run_ms": times.run])
        }
    }

    /// Test builds: times the Enhance options on this phone (see EnhanceBench), keeping the screen awake meanwhile.
    func runEnhanceBench() async {
        busy = "Timing Enhance options… keep the app open"
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            busy = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
        let ok = await Task.detached(priority: .userInitiated) { EnhanceBench.runAndSave() }.value
        info = ok ? "Enhance timing done" : "Enhance timing failed"
    }

    func noteMemoryWarning() {
        record("Memory warning", 0)
    }

    // MARK: Loading

    func load(data: Data) async {
        busy = "Opening…"
        defer { busy = nil }
        let meter = MemoryMeter()
        let td = CFAbsoluteTimeGetCurrent()
        guard let ui = UIImage(data: data), let cg = ui.normalizedCGImage(maxSide: maxWorkingSide) else {
            error = "Couldn't read that photo. Try another photo, or open it in Photos first so it downloads."
            return
        }
        let decodeMs = (CFAbsoluteTimeGetCurrent() - td) * 1000
        let (full, prev, found, read, ms) = await Task.detached(priority: .userInitiated) { () -> (RGBAImage, RGBAImage, [FaceGeometry], PhotoDetails, Double) in
            let t0 = CFAbsoluteTimeGetCurrent()
            let full = RGBAImage(cgImage: cg)
            let prev = RGBAImage(cgImage: cg, maxSide: 1600)
            let found = FaceAnalyzer.detect(prev.cgImage())
            return (full, prev, found, PhotoDetails(data), (CFAbsoluteTimeGetCurrent() - t0) * 1000)
        }.value
        working = full
        details = read
        let opened = ui.size.width * ui.scale * ui.size.height * ui.scale, kept = CGFloat(full.width * full.height)
        let mp = { (n: CGFloat) in String(Int(n / 1_000_000)) }
        info = kept > opened * 0.75 ? "" : "This is a \(mp(opened)) MP photo. It's edited and saved at \(mp(kept)) MP."
        workingVersion &+= 1
        personMatte = nil
        blur = 0
        blurEdits = .none
        blurMode = .view
        background = .off
        removeOpened = false
        blurOverlay = nil
        preview = prev
        showFaces(found)
        original = prev.uiImage()
        display = original
        smooth = 0
        adjust = Adjustments()
        autoTone = nil
        bodies = nil
        bodyWaist = 0; bodyLegs = 0; bodyTaller = 0
        hairMask = nil; hairFound = nil; hairAmount = 0; hairShade = .brown
        hairStale = false
        smoothOpened = false
        enhanceOn = false
        enhanceStrength = enhanceStrengthDefault
        unenhanced = nil
        enhancedFull = nil
        enhanceBase = nil
        healsSinceEnhance = []
        people = nil
        clearSelection()
        history.clear()
        canUndo = false
        canRedo = false
        savedEdit = edit
        edited = false
        toolShown(tool)
        record("Open + face landmarks", ms, peakMB: meter.stop(), extra: ["decode_ms": decodeMs])
    }

    /// Closes the photo (back to the home screen) and lets go of its pixels. Opening the next photo sets the rest.
    func close() {
        guard busy == nil else { return }
        workingVersion &+= 1   // cutout and matte-fix tasks for the closed photo must discard their results
        working = nil
        preview = nil
        display = nil
        original = nil
        unenhanced = nil
        enhancedFull = nil
        enhanceBase = nil
        personMatte = nil
        blurOverlay = nil
        smoothed = nil
        blurred = nil
        warped = nil
        people = nil
        faces = []
        shapes = []
        selectedFace = nil
        faceCount = 0
        healsSinceEnhance = []
        sliderStart = nil
        strengthDrag = nil
        reshape = nil
        blurStroke = nil
        blurEdits = .none
        clearSelection()
        history.clear()
        canUndo = false
        canRedo = false
        savedEdit = edit
        edited = false
    }

    // MARK: Where Smooth starts

    /// Every face's Smooth value the first time the Smooth tool is shown on a photo (picked in testing). Photos that
    /// never go into Smooth aren't smoothed.
    let smoothStart: Float = 0.3
    private var smoothOpened = false

    func toolShown(_ t: Tool) {
        if t == .blur { findPeople() }
        if t == .body { findBodies() }
        updateBlurOverlay()
        guard t == .smooth, !smoothOpened, hasImage, faceCount > 0 else { return }   // without a face there's nothing to smooth
        smoothOpened = true
        storeShape()
        if shapes.allSatisfy({ $0.smooth < 0.001 }) {
            pushUndo(undoStep(.unchanged))
            for i in shapes.indices { shapes[i].smooth = smoothStart }
            smooth = smoothStart
            renderPreview()
        }
    }

    // MARK: Enhance (Real-ESRGAN from the photo's own pixels, faces kept as they are; destructive)

    /// Enhance is a switch. The first tap enhances the photo; the next tap puts back the photo as it was before Enhance,
    /// with any spots healed since then healed again on it. So Enhance never runs on its own result.
    func runEnhance() async {
        guard busy == nil else { return }
        if enhanceOn {
            await enhanceOff()
            return
        }
        guard let src = working else { return }
        busy = "Enhancing…"
        defer { busy = nil }
        let before = undoStep(.whole(src))
        let faces = self.faces, strength = enhanceStrength
        do {
            let (out, base, shown, ms, peak) = try await Task.detached(priority: .userInitiated) { () -> (RGBAImage, RGBAImage, RGBAImage, Double, Double) in
                let meter = MemoryMeter()
                let t0 = CFAbsoluteTimeGetCurrent()
                let engine = EnhanceEngine.shared
                let out = try engine.enhance(src, plan: engine.plan(width: src.width, height: src.height), faces: faces)
                let base = src.width == out.width && src.height == out.height ? src : src.scaled(toWidth: out.width, height: out.height)
                let shown = RGBAImage.blend(base, out, strength)
                return (out, base, shown, (CFAbsoluteTimeGetCurrent() - t0) * 1000, meter.stop())
            }.value
            record("Enhance (\(out.width)×\(out.height))", ms, peakMB: peak)
            pushUndo(before)
            unenhanced = src
            enhancedFull = out
            enhanceBase = base
            healsSinceEnhance = []
            enhanceOn = true
            await setWorking(shown)
        } catch {
            self.error = "Couldn't enhance this photo. It hasn't changed, so you can try again. (\(error.localizedDescription))"
        }
    }

    private func enhanceOff() async {
        guard var base = unenhanced else {
            enhanceOn = false
            return
        }
        busy = "Turning Enhance off…"
        defer { busy = nil }
        let before = working.map { undoStep(.whole($0)) }
        let heals = healsSinceEnhance
        do {
            let (out, ms, peak) = try await Task.detached(priority: .userInitiated) { () -> (RGBAImage, Double, Double) in
                let meter = MemoryMeter()
                let t0 = CFAbsoluteTimeGetCurrent()
                for h in heals { try h.redo(on: &base) }
                return (base, (CFAbsoluteTimeGetCurrent() - t0) * 1000, meter.stop())
            }.value
            record("Enhance off (\(heals.count) heal(s) redone)", ms, peakMB: peak)
            if let before { pushUndo(before) }
            unenhanced = nil
            enhancedFull = nil
            enhanceBase = nil
            healsSinceEnhance = []
            enhanceOn = false
            await setWorking(out)
        } catch {
            self.error = "Couldn't turn Enhance off. Try again. (\(error.localizedDescription))"
        }
    }

    // MARK: Enhance strength (a blend of the photo before Enhance and Enhance's output)

    /// The finger went down on the Strength slider: makes preview-size copies of both ends to blend live. Spots healed
    /// since Enhance are copied into both from the current preview, so they stay healed while the slider moves.
    func beginEnhanceStrength() {
        guard enhanceOn, strengthDrag == nil, let full = enhancedFull, let base = enhanceBase, let prev = preview else { return }
        var b = base.scaled(toWidth: prev.width, height: prev.height)
        var e = full.scaled(toWidth: prev.width, height: prev.height)
        for case let .area(mask, mw, mh) in healsSinceEnhance {
            // Removed areas: their pixels as healed now, on both ends.
            let m = mw == prev.width && mh == prev.height ? mask : MaskOps.resize(mask, w: mw, h: mh, to: prev.width, prev.height)
            let grown = MaskOps.dilate(m.map { $0 > 127 ? 255 : 0 }, w: prev.width, h: prev.height, r: 4)
            for i in grown.indices where grown[i] > 0 {
                for c in 0..<4 { b.pixels[i * 4 + c] = prev.pixels[i * 4 + c]; e.pixels[i * 4 + c] = prev.pixels[i * 4 + c] }
            }
        }
        for case let .spot(center, brush) in healsSinceEnhance {
            let h = (center: center, brush: brush)
            let r = Int(h.brush * Double(prev.width) * 1.5) + 2
            let cx = Int(h.center.x * CGFloat(prev.width)), cy = Int(h.center.y * CGFloat(prev.height))
            for y in max(0, cy - r)...min(prev.height - 1, cy + r) {
                for x in max(0, cx - r)...min(prev.width - 1, cx + r) where (x - cx) * (x - cx) + (y - cy) * (y - cy) <= r * r {
                    let o = (y * prev.width + x) * 4
                    for c in 0..<4 { b.pixels[o + c] = prev.pixels[o + c]; e.pixels[o + c] = prev.pixels[o + c] }
                }
            }
        }
        strengthDrag = (b, e, enhanceStrength)
    }

    /// Shows the blend at the slider's value while it moves.
    func dragEnhanceStrength() {
        guard let d = strengthDrag else { return }
        preview = RGBAImage.blend(d.base, d.enhanced, enhanceStrength)
        renderPreview()
    }

    /// The finger lifted: blends the full-size photo at the new strength and heals again the spots healed since
    /// Enhance (one undo step).
    func applyEnhanceStrength() async {
        guard let d = strengthDrag, let full = enhancedFull, let base = enhanceBase, let current = working else { return }
        strengthDrag = nil
        guard abs(enhanceStrength - d.start) > 0.001 else {
            await setWorking(current, redetectFaces: false)
            return
        }
        busy = "Applying strength…"
        defer { busy = nil }
        var before = undoStep(.whole(current))
        before.enhanceStrength = d.start
        let strength = enhanceStrength, heals = healsSinceEnhance
        do {
            let (out, ms) = try await Task.detached(priority: .userInitiated) { () -> (RGBAImage, Double) in
                let t0 = CFAbsoluteTimeGetCurrent()
                var out = RGBAImage.blend(base, full, strength)
                for h in heals { try h.redo(on: &out) }
                return (out, (CFAbsoluteTimeGetCurrent() - t0) * 1000)
            }.value
            record("Enhance strength \(Int(strength * 100))% (\(heals.count) heal(s) redone)", ms)
            pushUndo(before)
            await setWorking(out, redetectFaces: false)
        } catch {
            enhanceStrength = d.start
            await setWorking(current, redetectFaces: false)
            self.error = "Couldn't change Strength. Try again. (\(error.localizedDescription))"
        }
    }

    // MARK: Remove › Spot (LaMa, destructive)

    /// `point` is in preview pixel coordinates.
    func heal(at point: CGPoint) async {
        guard busy == nil, var img = working, let prev = preview else { return }
        busy = "Removing…"
        defer { busy = nil }
        let center = CGPoint(x: point.x / CGFloat(prev.width), y: point.y / CGFloat(prev.height))
        let brushFraction = Double(brush)
        var before = undoStep(.unchanged)
        do {
            let (out, radius, undo, ms, peak) = try await Task.detached(priority: .userInitiated) { () -> (RGBAImage, Int, PixelUndo, Double, Double) in
                let meter = MemoryMeter()
                let t0 = CFAbsoluteTimeGetCurrent()
                let old = img
                let radius = try EditorModel.healSpot(&img, center: center, brush: brushFraction)
                // Keep only the pixels the heal changed, for undo.
                let undo = img.changedRect(from: old).map { PixelUndo.patch(x: Int($0.minX), y: Int($0.minY), old.crop($0)) } ?? .unchanged
                return (img, radius, undo, (CFAbsoluteTimeGetCurrent() - t0) * 1000, meter.stop())
            }.value
            record("Heal spot r=\(radius)px", ms, peakMB: peak)
            before.pixels = undo
            pushUndo(before)
            if enhanceOn { healsSinceEnhance.append(.spot(center: center, brush: brushFraction)) }
            let w = CGFloat(prev.width), h = CGFloat(prev.height), reach = CGFloat(brushFraction) * w
            forgetFaces { hypot(($0.x - center.x) * w, ($0.y - center.y) * h) <= reach }
            await setWorking(out, redetectFaces: false, partChanged: true)
        } catch {
            self.error = "Couldn't remove that. Try again. (\(error.localizedDescription))"
        }
    }

    /// Heals one round spot. `center` is normalised (0...1) and `brush` is the radius as a fraction of the image width,
    /// so the same tap can be redone on another version of the photo. Returns the radius in pixels.
    nonisolated static func healSpot(_ img: inout RGBAImage, center: CGPoint, brush: Double) throws -> Int {
        try HealEngine.healSpot(&img, center: center, brush: brush)
    }

    /// `matte`: the people already found on `img` (Undo and Redo), so the cutout isn't made again. `partChanged`: something
    /// was removed or put back, so the hair and the bodies found before may be wrong. The old hair stays on screen until
    /// the new is found.
    func setWorking(_ img: RGBAImage, redetectFaces: Bool = true, matte: PersonMatte? = nil, partChanged: Bool = false) async {
        let prevSide = previewSide
        let detect = redetectFaces
        let (prev, found) = await Task.detached(priority: .userInitiated) { () -> (RGBAImage, [FaceGeometry]?) in
            let prev = RGBAImage(cgImage: img.cgImage(), maxSide: prevSide)
            return (prev, detect ? FaceAnalyzer.detect(prev.cgImage()) : nil)
        }.value
        working = img
        workingVersion &+= 1
        personMatte = matte   // Enhance and Heal change the pixels; the cutout is made again when Blur needs it
        findPeopleIfNeeded()
        let before = previewSize
        preview = prev
        if partChanged {
            bodies = nil
            hairStale = hairMask != nil
        }
        if hasSelection, before != previewSize {   // Enhance on or off made the photo larger or smaller: the painted area goes with it
            let sel = selection.count == Int(before.width * before.height) ? selection : []
            setSelection(sel.isEmpty ? [] : MaskOps.resize(sel, w: Int(before.width), h: Int(before.height), to: prev.width, prev.height).map { $0 > 127 ? 255 : 0 })
        }
        if let found {
            carryShapes(to: found)
            faceCount = found.count
        }
        renderPreview()
    }

    /// Something was taken out of the photo: forgets the faces it covered, with their edits, so nothing is drawn where
    /// a person used to be. `inside` says whether a normalised point was in the part taken out. The undo step from
    /// before it holds the faces, so Undo brings them back.
    func forgetFaces(_ inside: (CGPoint) -> Bool) {
        storeShape()
        let keep = faces.indices.filter { i in
            let b = faces[i].box
            var hit = 0, all = 0
            for y in 0..<9 {
                for x in 0..<9 {
                    let u = (CGFloat(x) + 0.5) / 4.5 - 1, v = (CGFloat(y) + 0.5) / 4.5 - 1   // points in the oval of the face
                    guard u * u + v * v <= 1 else { continue }
                    all += 1
                    if inside(CGPoint(x: b.midX + u * b.width / 2, y: b.midY + v * b.height / 2)) { hit += 1 }
                }
            }
            return hit * 2 <= all
        }
        guard keep.count < faces.count else { return }
        let selected = selectedFace.flatMap { keep.firstIndex(of: $0) }
        shapes = keep.map { shapes[$0] }
        faces = keep.map { faces[$0] }
        faceCount = faces.count
        selectedFace = selected ?? faces.indices.max(by: { faces[$0].box.width < faces[$1].box.width })
        showSliders(selectedFace.map { shapes[$0] } ?? FaceShape())
    }

    // MARK: Undo

    func undoStep(_ pixels: PixelUndo) -> UndoStep {
        storeShape()
        return UndoStep(pixels: pixels, enhanceOn: enhanceOn, unenhanced: unenhanced, enhancedFull: enhancedFull, enhanceBase: enhanceBase,
                        enhanceStrength: enhanceStrength, healsSinceEnhance: healsSinceEnhance,
                        faces: faces, shapes: shapes, selectedFace: selectedFace, blur: blur, personMatte: personMatte, blurEdits: blurEdits, background: background,
                        adjust: adjust, body: bodyShape, hairShade: hairShade, hairAmount: hairAmount, edit: edit)
    }

    func pushUndo(_ step: UndoStep) {
        history.push(step)
        newestEdit += 1
        showEdit(newestEdit)
        canUndo = history.canUndo
        canRedo = history.canRedo
    }

    private func showEdit(_ e: Int) {
        edit = e
        edited = edit != savedEdit
    }

    /// A slider drag is one undo step: the values from when the finger went down.
    func sliderEditing(_ editing: Bool) {
        if editing {
            sliderStart = undoStep(.unchanged)
            dragFrames = (0, CFAbsoluteTimeGetCurrent())
        } else if let start = sliderStart {
            sliderStart = nil
            let secs = CFAbsoluteTimeGetCurrent() - dragFrames.start
            if secs > 0.3 {
                record("Slider drag: \(dragFrames.count) frames, \(Int(Double(dragFrames.count) / secs)) per second", secs * 1000)
            }
            storeShape()
            if start.blur != blur || start.shapes != shapes || start.adjust != adjust || start.body != bodyShape
                || start.hairShade != hairShade || start.hairAmount != hairAmount { pushUndo(start) }
        }
    }

    /// Puts back the photo, the Enhance switch and the slider values from before the last change.
    func undo() async {
        guard busy == nil, working != nil, let step = history.pop() else { return }
        let back = await restore(step, label: "Undo")
        history.pushRedo(back)
        showEdit(step.edit)
        canUndo = history.canUndo
        canRedo = history.canRedo
    }

    /// Puts back the last change that was undone.
    func redo() async {
        guard busy == nil, working != nil, let step = history.popRedo() else { return }
        let back = await restore(step, label: "Redo")
        history.pushUndo(back)
        showEdit(step.edit)
        canUndo = history.canUndo
        canRedo = history.canRedo
    }

    /// Applies `step` and returns the step that reverses it (the state just before, with the same pixels saved).
    private func restore(_ step: UndoStep, label: String) async -> UndoStep {
        let t0 = CFAbsoluteTimeGetCurrent()
        let current = working!
        let reverse: PixelUndo
        switch step.pixels {
        case .unchanged: reverse = .unchanged
        case .whole: reverse = .whole(current)
        case .patch(let x, let y, let old): reverse = .patch(x: x, y: y, current.crop(CGRect(x: x, y: y, width: old.width, height: old.height)))
        }
        let back = undoStep(reverse)
        enhanceOn = step.enhanceOn
        unenhanced = step.unenhanced
        enhancedFull = step.enhancedFull
        enhanceBase = step.enhanceBase
        enhanceStrength = step.enhanceStrength
        healsSinceEnhance = step.healsSinceEnhance
        faces = step.faces
        faceCount = step.faces.count
        shapes = step.shapes
        selectedFace = step.selectedFace
        showSliders(step.selectedFace.map { shapes[$0] } ?? FaceShape())
        blur = step.blur
        blurEdits = step.blurEdits
        background = step.background
        adjust = step.adjust
        bodyWaist = step.body.waist; bodyLegs = step.body.legs; bodyTaller = step.body.taller
        hairShade = step.hairShade; hairAmount = step.hairAmount
        if case .unchanged = step.pixels, let m = step.personMatte { personMatte = m }
        defer {
            // The people as they were with those fixes, or made again from the cutout if the step didn't hold them.
            if let m = personMatte, m.edits != blurEdits { rebuildEditedMatte() }
            updateBlurOverlay()
        }
        switch step.pixels {
        case .unchanged:
            renderPreview()
        case .whole(let old):
            busy = label == "Undo" ? "Undoing…" : "Redoing…"
            defer { busy = nil }
            await setWorking(old, redetectFaces: false, matte: step.personMatte)
        case .patch(let x, let y, let old):
            busy = label == "Undo" ? "Undoing…" : "Redoing…"
            defer { busy = nil }
            var img = current
            img.paste(old, x: x, y: y)
            await setWorking(img, redetectFaces: false, matte: step.personMatte, partChanged: true)
        }
        record(label, (CFAbsoluteTimeGetCurrent() - t0) * 1000)
        return back
    }

    // MARK: Live sliders (Smooth, Face shape)

    /// Draws the preview with the current values. Frames are drawn one after another: a change made while a frame
    /// is drawn is picked up as soon as it's done, with the values as they are by then. So a dragged slider updates
    /// continuously instead of each new tick throwing away the frame in progress.
    func renderPreview() {
        guard let prev = preview else { return }
        storeShape()
        if rendering {
            renderAgain = true
            return
        }
        rendering = true
        renderAgain = false
        let shapes = self.shapes, faces = self.faces, version = sourceVersion, smooth = shapes.map(\.smooth)
        let body = bodyShape
        if !body.isOff, bodies == nil { findBodies() }
        let bodies = self.bodies ?? []
        let retouch = shapes.map(\.retouch)
        if hairAmount > 0.001, hairMask == nil || hairStale { findHair() }   // drawn with the hair once it's found
        let hair = hairMask.map { HairLook(mask: $0, shade: hairShade, amount: hairAmount) }
        let hairKey = HairKey(shade: hairShade, amount: hair == nil ? 0 : hairAmount, version: hairVersion)
        let adjust = self.adjust, adjustShape = tool == .adjust, adjustCrop = adjustTool != .crop
        let autoTone = adjust.auto > 0.001 ? currentAutoTone() : nil
        if blur > 0.001 || background != .off, personMatte == nil { findPeople() }   // blurs once the people are found
        let matte = personMatte, blur = matte == nil ? 0 : self.blur, edits = blurEdits, editsVersion = blurEditsVersion
        let cut = matte == nil ? nil : background.previewMode, cutKey = matte == nil ? BackgroundChoice.off : background
        let cached = smoothed.flatMap { $0.version == version && $0.smooth == smooth && $0.retouch == retouch && $0.hair == hairKey ? $0.image : nil }
        let cachedBlur = blurred.flatMap { $0.version == version && $0.smooth == smooth && $0.retouch == retouch && $0.hair == hairKey && $0.blur == blur && $0.edits == editsVersion && $0.cut == cutKey ? $0.image : nil }
        let cachedWarp = cachedBlur == nil ? nil : warped.flatMap { $0.version == version && $0.smooth == smooth && $0.retouch == retouch && $0.hair == hairKey && $0.blur == blur && $0.edits == editsVersion && $0.cut == cutKey && $0.shapes == shapes && $0.body == body ? $0.image : nil }
        Task {
            let (base, withBlur, out, img, ms, peak) = await Task.detached(priority: .userInitiated) { () -> (RGBAImage, RGBAImage, RGBAImage, UIImage, Double, Double) in
                let meter = MemoryMeter()
                let t0 = CFAbsoluteTimeGetCurrent()
                let base = cached ?? EditorModel.apply(prev, faces: faces, shapes: shapes, warp: false, hair: hair)
                let withBlur = cachedBlur ?? EditorModel.apply(base, faces: faces, shapes: shapes, smoothing: false, retouch: false,
                                                               blur: blur, matte: matte, edits: edits, cut: cut, warp: false)
                let out = cachedWarp ?? EditorModel.apply(withBlur, faces: faces, shapes: shapes, smoothing: false, retouch: false, bodies: bodies, body: body)
                let ui = adjust.isOff ? out.uiImage() : UIImage(cgImage: adjust.apply(out.cgImage(), shape: adjustShape, crop: adjustCrop, autoTone: autoTone))
                return (base, withBlur, out, ui, (CFAbsoluteTimeGetCurrent() - t0) * 1000, meter.stop())
            }.value
            rendering = false
            if version == sourceVersion {   // a new photo or new faces make this frame stale; the next one replaces it
                smoothed = (version, smooth, retouch, hairKey, base)
                blurred = (version, smooth, retouch, hairKey, blur, editsVersion, cutKey, withBlur)
                warped = (version, smooth, retouch, hairKey, blur, editsVersion, cutKey, shapes, body, out)
                display = img
                dragFrames.count += 1
            }
            // Logged at most twice a second, so dragging doesn't rewrite the log file on every frame.
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastPreviewLog > 0.5 {
                lastPreviewLog = now
                let reused = cachedBlur != nil ? " (Smooth + Blur reused)" : cached != nil ? " (Smooth reused)" : ""
                record("Preview render \(prev.width)×\(prev.height)\(blur > 0.001 ? " blur" : "")\(reused)", ms, peakMB: peak)
            }
            if renderAgain || version != sourceVersion { renderPreview() }
        }
    }

    /// Smooth, then Retouch, then Blur, then warp, each face with its own values from `shapes`. Runs at any resolution because the face geometry and the people's
    /// matte are normalised. The preview does the first three once (`warp: false`) and reuses them while only the
    /// Face values move. Blur comes before the warp, on the photo's own layout where the cutout was made, so the warp
    /// then moves the sharp person and the blurred background together and they can't come apart.
    nonisolated static func apply(_ img: RGBAImage, faces: [FaceGeometry], shapes: [FaceShape], smoothing: Bool = true,
                                  retouch: Bool = true, blur: Float = 0, matte: PersonMatte? = nil, edits: MatteEdits? = nil,
                                  cut: CutMode? = nil, warp: Bool = true, bodies: [BodyGeometry] = [], body: BodyShape = BodyShape(),
                                  hair: HairLook? = nil) -> RGBAImage {
        var out = img
        let smooth = faces.indices.map { $0 < shapes.count ? shapes[$0].smooth : 0 }
        if smoothing, smooth.contains(where: { $0 > 0.001 }) {
            // Each face's strength is the mask's brightness on it, so one pass smooths every face by its own amount.
            let s = min(1.0, 1024.0 / Double(max(img.width, img.height)))
            let mw = max(1, Int(Double(img.width) * s)), mh = max(1, Int(Double(img.height) * s))
            let mask = FaceAnalyzer.skinMask(faces: faces, strengths: smooth, width: mw, height: mh)
            let faceW = Float(faces.indices.filter { smooth[$0] > 0.001 }.map { faces[$0].box.width }.max() ?? 0.2) * Float(img.width)
            out = GPU.shared.smooth(out, mask: mask, maskWidth: mw, maskHeight: mh, strength: 1, radius: max(3, faceW / 40))
        }
        if retouch {
            out = Retouch.apply(out, faces: faces, retouch: shapes.map(\.retouch))
            if let hair { out = HairColor.apply(out, mask: hair.mask, shade: hair.shade, amount: hair.amount, faces: faces) }
        }
        if let cut, let matte {   // Remove background takes the place of Blur
            out = BackgroundBlur.cutOut(out, matte: matte, mode: cut, edits: edits)
        } else if blur > 0.001, let matte {
            out = BackgroundBlur.apply(out, matte: matte, strength: blur, edits: edits)
        }
        if warp, shapes.contains(where: { !$0.isOff }) || !body.isOff {
            out = GPU.shared.warp(out, ops: warpOps(faces: faces, shapes: shapes, bodies: bodies, body: body, width: img.width, height: img.height))
        }
        return out
    }

    /// Body's handles, then Face's (whose Warp pushes must stay last).
    nonisolated static func warpOps(faces: [FaceGeometry], shapes: [FaceShape], bodies: [BodyGeometry], body: BodyShape, width w: Int, height h: Int) -> [WarpOp] {
        BodyAnalyzer.ops(bodies: bodies, shape: body, width: w, height: h) + FaceAnalyzer.warpOps(faces: faces, shapes: shapes, width: w, height: h)
    }

    // MARK: Hair (find the hair once per photo)

    /// Runs the hair segmenter on the preview in the background, once per photo (and again after Remove changes it);
    /// the preview redraws when it's done.
    func findHair() {
        guard hairMask == nil || hairStale, !findingHair, let prev = preview else { return }
        findingHair = true
        let version = workingVersion, faces = self.faces
        Task {
            let (mask, ms) = await Task.detached(priority: .userInitiated) { () -> ([UInt8], Double) in
                let t0 = CFAbsoluteTimeGetCurrent()
                let m = HairColor.find(prev, faces: faces)
                return (m, (CFAbsoluteTimeGetCurrent() - t0) * 1000)
            }.value
            findingHair = false
            guard version == workingVersion else {   // the photo changed meanwhile
                if hairAmount > 0.001 { findHair() }
                return
            }
            hairStale = false
            hairMask = mask
            hairFound = !mask.isEmpty
            record("Hair mask (\(hairFound == true ? "found" : "none"))", ms)
            renderPreview()
        }
    }

    // MARK: Body (find the people's joints once per photo)

    /// Finds every person's joints on the preview, once per photo.
    func findBodies() {
        guard bodies == nil, let prev = preview else { return }
        let cg = prev.cgImage()
        let t0 = CFAbsoluteTimeGetCurrent()
        bodies = BodyAnalyzer.detect(cg, faces: faces.map(\.box))
        let error = BodyAnalyzer.lastError.map { ", Vision error: \($0)" } ?? ""
        record("Body pose (\(bodies?.count ?? 0) found\(error))", (CFAbsoluteTimeGetCurrent() - t0) * 1000)
    }

    // MARK: Blur (find the people once per photo)

    /// Runs the person cutout on the working photo in the background, unless it's done or under way. The preview
    /// redraws with the blur when it's ready.
    func findPeople() {
        guard personMatte == nil, !findingPeople, let img = working else { return }
        findingPeople = true
        let version = workingVersion, edits = blurEdits, heads = faces.map(\.box)
        Task {
            let (matte, failed, ms, peak) = await Task.detached(priority: .userInitiated) { () -> (PersonMatte, Bool, Double, Double) in
                let meter = MemoryMeter()
                let t0 = CFAbsoluteTimeGetCurrent()
                let found = try? BackgroundBlur.personMatte(img, heads: heads)
                // If the cutout fails it starts from nobody, so Brush can still paint who to keep.
                var m = found ?? BackgroundBlur.withEdits(.nobody, .none, image: img)
                if !edits.isEmpty { m = BackgroundBlur.withEdits(m, edits, image: img) }   // fixes stay
                return (m, found == nil, (CFAbsoluteTimeGetCurrent() - t0) * 1000, meter.stop())
            }.value
            findingPeople = false
            guard version == workingVersion else { findPeopleIfNeeded(); return }   // the photo changed meanwhile
            if failed { error = "Couldn't find the people in this photo. Use Brush to paint who to keep." }
            record("Person cutout (\(matte.hasPerson ? "found" : "none"))", ms, peakMB: peak)
            personMatte = matte
            if matte.edits != blurEdits { rebuildEditedMatte() }   // painted while it was found
            updateBlurOverlay()
            renderPreview()
        }
    }

    private func findPeopleIfNeeded() {
        if tool == .blur || blur > 0.001 || background != .off { findPeople() }
    }

    // MARK: Save

    func save() async {
        guard busy == nil, let img = working else { return }
        busy = "Saving…"
        defer { busy = nil }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            error = "Yumiro can't add to Photos yet. Allow it in Settings › Yumiro › Photos, then tap Save again."
            return
        }
        storeShape()
        let shapes = self.shapes, blur = self.blur, background = self.background
        let faces = self.faces, matte = self.personMatte, edits = blurEdits, adjust = self.adjust
        if !bodyShape.isOff { findBodies() }
        let body = bodyShape, bodies = self.bodies ?? []
        if hairAmount > 0.001, hairMask == nil || hairStale, let prev = preview {
            hairMask = HairColor.find(prev, faces: faces)
            hairStale = false
        }
        let hair = hairAmount > 0.001 ? hairMask.map { HairLook(mask: $0, shade: hairShade, amount: hairAmount) } : nil
        let autoTone = adjust.auto > 0.001 ? currentAutoTone() : nil
        let details = self.details
        let (data, ms, peak) = await Task.detached(priority: .userInitiated) { () -> (Data?, Double, Double) in
            let meter = MemoryMeter()
            let t0 = CFAbsoluteTimeGetCurrent()
            var m = blur > 0.001 || background != .off ? (matte ?? (try? BackgroundBlur.personMatte(img, heads: faces.map(\.box)))) : nil
            if let found = m, found.edits != edits { m = BackgroundBlur.withEdits(found, edits, image: img) }
            if m == nil, background != .off { return (nil, 0, meter.stop()) }   // never save the background that was taken away
            let data: Data?
            if background == .clear, let m {
                // See-through: the people's colours, plus their coverage warped the same way as the photo for alpha (PNG).
                var out = EditorModel.apply(img, faces: faces, shapes: shapes, matte: m, cut: .foreground, bodies: bodies, body: body, hair: hair)
                var alpha = BackgroundBlur.cutOut(img, matte: m, mode: .mask)
                if shapes.contains(where: { !$0.isOff }) || !body.isOff {
                    alpha = GPU.shared.warp(alpha, ops: EditorModel.warpOps(faces: faces, shapes: shapes, bodies: bodies, body: body, width: img.width, height: img.height))
                }
                for k in 0..<(out.width * out.height) { out.pixels[k * 4 + 3] = alpha.pixels[k * 4] }
                let ui = out.uiImageWithAlpha()
                data = adjust.isOff ? ui.pngData() : ui.cgImage.map { UIImage(cgImage: adjust.apply($0, autoTone: autoTone)).pngData() } ?? ui.pngData()
            } else {
                let out = EditorModel.apply(img, faces: faces, shapes: shapes, blur: blur, matte: m, cut: background.previewMode, bodies: bodies, body: body, hair: hair)
                data = (adjust.isOff ? out.uiImage() : UIImage(cgImage: adjust.apply(out.cgImage(), autoTone: autoTone))).jpegData(compressionQuality: 0.95)
            }
            return (data.map { details?.added(to: $0) ?? $0 }, (CFAbsoluteTimeGetCurrent() - t0) * 1000, meter.stop())
        }.value
        record("Full-size render + \(background == .clear ? "PNG" : "JPEG") (\(img.width)×\(img.height))", ms, peakMB: peak)
        guard let data else { error = "Couldn't prepare the photo for saving. Tap Save to try again."; return }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let copy = PHAssetCreationRequest.forAsset()
                copy.addResource(with: .photo, data: data, options: nil)
                copy.creationDate = details?.taken   // beside the original in the library; nil is now
            }
            info = "Saved to Photos"
            savedEdit = edit
            edited = false
        } catch {
            self.error = "Couldn't save to Photos. Tap Save to try again. (\(error.localizedDescription))"
        }
    }

    /// Auto's change for this photo, found once from the preview (so preview and Save match).
    private func currentAutoTone() -> AutoTone? {
        if autoTone == nil, let prev = preview { autoTone = AutoTone.analyse(prev) }
        return autoTone
    }

    /// Whether any Face slider (Turn included) is moved on the selected face.
    var faceSlidersMoved: Bool {
        var v = sliderShape(keeping: FaceShape())
        v.retouch = FaceRetouch()
        v.smooth = 0
        return v != FaceShape()
    }

    /// Whether Smooth is on for any face.
    var smoothMoved: Bool { faces.indices.contains { ($0 == selectedFace ? smooth : $0 < shapes.count ? shapes[$0].smooth : 0) > 0.001 } }

    /// Puts every Face slider on the selected face back to the middle (one undo step). Its Reshape pushes,
    /// Retouch values and Smooth stay.
    func resetFaceSliders() {
        sliderEditing(true)
        var v = FaceShape()
        v.retouch = sliderShape(keeping: v).retouch
        v.smooth = smooth
        showSliders(v)
        sliderEditing(false)
    }

    // MARK: Timings (also written to Documents/timings.json for collection over USB)

    private static let logQueue = DispatchQueue(label: "timings-log", qos: .utility)  // one file writer at a time
    /// The log keeps only the newest entries, so it can't grow without end over months of use.
    nonisolated static let maxLogEntries = 5000

    /// Logs a timing with this app's memory: mem_mb now, peak_mb during the tool, avail_mb left before iOS would
    /// close the app, and the working photo's size.
    func record(_ label: String, _ ms: Double, peakMB: Double? = nil, extra: [String: Double] = [:]) {
        timings.removeAll { $0.0 == label }
        timings.insert((label, ms), at: 0)
        if timings.count > 8 { timings.removeLast() }
        func r1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
        var entry: [String: Any] = ["label": label, "ms": r1(ms), "at": ISO8601DateFormatter().string(from: Date()),
                                    "mem_mb": r1(MemoryMeter.footprintMB())]
        if let peakMB { entry["peak_mb"] = r1(peakMB) }
        if let free = MemoryMeter.availableMB() { entry["avail_mb"] = r1(free) }
        if let w = working { entry["photo"] = "\(w.width)x\(w.height)" }
        for (k, v) in extra { entry[k] = r1(v) }
        EditorModel.logQueue.async {
            let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("timings.json")
            var all = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [[String: Any]] ?? []
            all.append(entry)
            if all.count > EditorModel.maxLogEntries { all.removeFirst(all.count - EditorModel.maxLogEntries) }  // the file is rewritten on every entry
            if let d = try? JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted]) { try? d.write(to: url) }
        }
    }
}

extension PersonMatte {
    /// Nobody found, as a start for Brush (256 square over the whole photo).
    static var nobody: PersonMatte {
        let n = 256, none = [UInt8](repeating: 0, count: n * n)
        return PersonMatte(width: n, height: n, base: none, alpha: none, holeWidth: 1, holeHeight: 1, hole: [0], fill: [0, 0, 0, 255],
                           fgWidth: 1, fgHeight: 1, fg: [0, 0, 0, 255], hasPerson: false)
    }
}

/// Retouch › Hair as the renderer needs it.
struct HairLook {
    var mask: [UInt8]
    var shade: HairShade
    var amount: Float
}

/// What the cached preview stages were drawn with for Hair.
struct HairKey: Equatable {
    var shade: HairShade
    var amount: Float
    var version: Int   // of the hair found
}
