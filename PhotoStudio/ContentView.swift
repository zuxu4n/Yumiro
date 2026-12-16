import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// The app's one window: the home screen until a photo or video is open, then its editor. The camera opens over it.
struct ContentView: View {
    @StateObject private var model = EditorModel()
    @AppStorage("welcomeSeen") private var welcomeSeen = false
    @State private var picking = false
    @State private var pickerFilter = PHPickerFilter.images   // what the photo picker shows: photos, or videos
    @State private var pickerItem: PhotosPickerItem?
    @State private var showCamera = false
    @State private var showWelcome = false
    @State private var movie: PickedMovie?
    @State private var comparing = false
    @State private var sliding = false     // a slider is being dragged
    @State private var touching = false    // a finger is on the photo
    @State private var confirmClose = false
    @State private var zoom: CGFloat = 1       // 1 = whole photo fits
    @State private var pan: CGSize = .zero     // offset of the zoomed photo from the centre, in points
    @State private var pinchStart: (zoom: CGFloat, pan: CGSize)?
    @State private var pinchCentre: CGPoint?       // the two fingers' middle point when the current two-finger move began
    @State private var pinchScale: (now: CGFloat, base: CGFloat) = (1, 1)   // the pinch's scale, and its value at that start
    @State private var twoFingers: Set<Int> = []   // which of the pinch (0) and two-finger pan (1) are under way
    @State private var dragStart: CGSize?      // pan when a one-finger drag began
    @State private var brushRing = false       // show the Heal brush size while its slider moves
    @State private var area: FaceArea = .face          // the Face main tab shown
    @State private var subtabs: [FaceArea: String] = [:]  // the subtab picked in each main tab
    @State private var retouchArea: RetouchArea = .skin   // Retouch's category shown, and its picked option in each
    @State private var retouchSubtabs: [RetouchArea: String] = [:]
    @State private var bodyOption: BodyOption = .waist   // the Body slider shown
    @State private var reshapeDrag: Bool?      // Reshape on: nil until the finger moves, then true (pushing a face) or false (panning)
    @State private var positionDrag: Bool?     // Position shown: nil until the finger moves, then true (moving the oval) or false (panning)
    @State private var paintDrag: Bool?        // Heal › Brush or Erase: nil until the finger moves, then true (painting) or false (panning)
    @State private var cropDrag: (frame: CGRect, handle: CropHandle)?   // Adjust › Crop: the frame when a finger took hold of it, and where
    @State private var panelHeight: CGFloat = 184   // the tool panel's own height, measured
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var cropPan = false         // Adjust › Crop: this drag started off the frame, so it pans
    private let maxZoom: CGFloat = 8

    var body: some View {
        ZStack {
            // The video editor is shown in place, not as a full-screen cover: a cover that opens as the photo picker
            // closes is laid out without the screen's safe areas.
            if let movie {
                VideoEditView(movie: movie) { withAnimation { self.movie = nil } }
                    .transition(.opacity)
            } else if model.hasImage {
                editor.transition(.opacity)
            } else {
                HomeView(busy: model.busy,
                         openPhoto: { tool in openPhoto(tool) },
                         openVideo: { pickerFilter = .videos; picking = true },
                         openCamera: { showCamera = true },
                         showWelcome: { showWelcome = true })
                    .transition(.opacity)
            }
        }
        .animation(.default, value: model.hasImage)
        .animation(.default, value: movie?.id)
        // One picker for photos and videos (two pickers on one view mix up their selections).
        .photosPicker(isPresented: $picking, selection: $pickerItem, matching: pickerFilter)
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            pickerItem = nil
            if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                Task {
                    do { movie = try await item.loadTransferable(type: PickedMovie.self) }
                    catch { model.error = "This video can't be opened. Try another video, or open it in Photos first so it downloads. (\(error.localizedDescription))" }
                }
                return
            }
            zoom = 1; pan = .zero
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) { await model.load(data: data) }
                else { model.error = "This photo can't be opened. If it's in iCloud, open it in Photos so it downloads, then try again." }
            }
        }
        .fullScreenCover(isPresented: $showCamera) { CameraView() }
        .sheet(isPresented: $showWelcome) {
            WelcomeView { welcomeSeen = true; showWelcome = false }
                .interactiveDismissDisabled(!welcomeSeen)
        }
        .alert(errorParts.title, isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorParts.next)
        }
        .task {
            if !welcomeSeen { showWelcome = true }
            await model.warmUp()
            if EnhanceBench.requested { await model.runEnhanceBench() }
            if RemoveBench.requested { await model.runRemoveBench() }
        }
        .onChange(of: model.tool) { old, t in
            model.toolShown(t)
            if old == .adjust || t == .adjust {
                // The crop and turn show only in Adjust, so the picture changes shape: start from the whole of it.
                if !model.adjust.shapeOff { zoom = 1; pan = .zero }
                model.renderPreview()
            }
            if t == .heal, model.healMode.selects { model.preparePeople() }
        }
        .onChange(of: model.healMode) { _, m in if m.selects { model.preparePeople() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            model.noteMemoryWarning()
        }
    }

    /// Moves or resizes the crop frame one step without a drag (one undo step), for VoiceOver and keyboards.
    private func stepCrop(_ handle: CropHandle, _ dx: CGFloat, _ dy: CGFloat) {
        let frame = model.adjust.cropFrame(for: shownSize)
        model.sliderEditing(true)
        model.adjust.cropRect = Adjustments.dragged(frame, handle, by: CGVector(dx: dx, dy: dy), keepShape: model.adjust.crop != .free)
        model.sliderEditing(false)
    }

    /// An error's first sentence (what failed) as the alert's title, the rest (what to do) as its message.
    private var errorParts: (title: String, next: String) {
        let e = model.error ?? ""
        guard let r = e.range(of: ". ") else { return (e, "") }
        return (String(e[..<r.lowerBound]), String(e[r.upperBound...]))
    }

    /// Opens the photo picker; a tool picked on the home screen is the one the photo opens in.
    private func openPhoto(_ tool: Tool?) {
        if let tool { model.tool = tool }
        pickerFilter = .images
        picking = true
    }

    // MARK: Editor

    /// Footers (guidance beside Reset all) stack at the accessibility text sizes, where they can't share a row.
    private var footerLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xs))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 0))
    }

    /// The tool panel at its own height, and scrolling once it would take more than `maxHeight` (large text sizes),
    /// so the photo always keeps most of the screen.
    private func toolPanelArea(maxHeight: CGFloat) -> some View {
        let fits = panelHeight <= maxHeight + 0.5
        return ScrollView(.vertical) {
            toolPanel
                .padding(.horizontal, Space.l)
                .padding(.top, [.face, .reshape, .retouch, .body].contains(model.tool) ? Space.s : Space.m)
                .padding(.bottom, Space.m)
                .frame(maxWidth: .infinity, minHeight: 184, alignment: .center)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
        }
        .scrollDisabled(fits)
        .scrollIndicatorsFlash(trigger: fits ? 0 : model.tool.hashValue)   // shows there's more below when it scrolls
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(fits ? .hidden : .visible)
        .frame(height: min(max(panelHeight, 184), maxHeight))
    }

    private var editor: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                // The bars stay one size, like the system's own bars (a long press shows an item large);
                // the tool panel's text follows the reader's text size.
                topBar.dynamicTypeSize(.large)
                canvas
                toolPanelArea(maxHeight: geo.size.height * 0.45)
                Divider()
                toolBar.dynamicTypeSize(.large)
            }
        }
        .disabled(model.busy != nil)
        .allowsHitTesting(model.busy == nil)
        .sensoryFeedback(.success, trigger: model.info) { _, new in new == "Saved to Photos" }
        .confirmationDialog("Close this photo?", isPresented: $confirmClose, titleVisibility: .visible) {
            Button("Discard edits", role: .destructive) { closePhoto() }
            Button("Keep editing", role: .cancel) {}
        } message: {
            Text("Your edits haven't been saved to Photos.")
        }
    }

    /// The Balanced bar keeps history centred and Save as the primary action.
    private var topBar: some View {
        ZStack {
            HStack {
                Button {
                    if model.edited { confirmClose = true } else { closePhoto() }
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(PhotoEditorTopBarButtonStyle(neutral: true))
                .disabled(model.busy != nil)
                .accessibilityLabel("Close photo")
                .accessibilityShowsLargeContentViewer { Label("Close photo", systemImage: "xmark") }
                .accessibilitySortPriority(3)

                Spacer(minLength: 0)

                Button {
                    Task { await model.save() }
                } label: {
                    Text("Save").padding(.horizontal, 17)
                }
                .buttonStyle(PhotoEditorTopBarButtonStyle(primary: true))
                .disabled(model.busy != nil)
                .accessibilityHint("Saves a copy to Photos")
                .accessibilityShowsLargeContentViewer { Label("Save", systemImage: "square.and.arrow.down") }
            }

            HStack(spacing: 4) {
                Button {
                    Task { await model.undo() }
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .buttonStyle(PhotoEditorTopBarButtonStyle())
                .disabled(!model.canUndo || model.busy != nil)
                .accessibilityLabel("Undo")
                .accessibilityShowsLargeContentViewer { Label("Undo", systemImage: "arrow.uturn.backward") }
                .accessibilitySortPriority(2)

                Button {
                    Task { await model.redo() }
                } label: {
                    Image(systemName: "arrow.uturn.forward")
                }
                .buttonStyle(PhotoEditorTopBarButtonStyle())
                .disabled(!model.canRedo || model.busy != nil)
                .accessibilityLabel("Redo")
                .accessibilityShowsLargeContentViewer { Label("Redo", systemImage: "arrow.uturn.forward") }
                .accessibilitySortPriority(1)
            }
        }
        .padding(.horizontal, Space.m)
        .frame(height: 52)
        .accessibilityElement(children: .contain)
    }

    /// Local to the photo editor: 44-point targets with system light and dark colours.
    private struct PhotoEditorTopBarButtonStyle: ButtonStyle {
        @Environment(\.isEnabled) private var isEnabled
        var primary = false
        var neutral = false

        init(primary: Bool = false, neutral: Bool = false) {
            self.primary = primary
            self.neutral = neutral
        }

        private var foreground: Color {
            if !isEnabled { return Color(.tertiaryLabel) }
            if primary { return .white }
            return neutral ? .secondary : .accentColor
        }

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(primary ? .body.weight(.semibold) : .system(size: 20))
                .foregroundStyle(foreground)
                .frame(minWidth: primary ? 76 : 44, minHeight: 44)
                .background {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(primary ? Color.accentColor.opacity(isEnabled ? 1 : 0.35) : Color(.secondarySystemBackground))
                }
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .opacity(configuration.isPressed ? 0.7 : 1)
        }
    }

    private func closePhoto() {
        withAnimation { model.close() }
        zoom = 1; pan = .zero
    }

    // MARK: Canvas with pinch zoom, pan, hold-to-compare and tap-to-heal

    private var canvas: some View {
        GeometryReader { geo in
            ZStack {
                ZStack {
                    Color(.secondarySystemBackground)
                    if let img = comparing ? model.original : model.display {
                        ZStack {
                            Image(uiImage: img).resizable().scaledToFit()
                            if model.selectionTint, !comparing, let sel = model.selectionOverlay {
                                Image(uiImage: sel).resizable().scaledToFit().allowsHitTesting(false)
                            }
                            if model.blurTint, !comparing, let sel = model.blurOverlay {
                                Image(uiImage: sel).resizable().scaledToFit().allowsHitTesting(false)
                            }
                            if model.tool == .face || model.tool == .reshape || (model.tool == .retouch && model.faceCount > 1), model.display != nil {
                                FaceGuides(model: model, zoom: zoom)
                                    .opacity(sliding || touching || comparing || model.busy != nil ? 0.3 : 1)  // dim, don't hide, while adjusting
                                    .animation(.easeInOut(duration: sliding || touching ? 0.15 : 0.35), value: sliding || touching || comparing)
                                    .allowsHitTesting(false)
                                if positionOn, !comparing {
                                    PositionHandle(model: model, zoom: zoom).allowsHitTesting(false)
                                }
                            }
                            if model.tool == .adjust, !comparing, model.display != nil {
                                if cropOn {
                                    CropFrameOverlay(frame: model.adjust.cropFrame(for: shownSize), active: cropDrag != nil, edges: model.adjust.crop == .free)
                                        .aspectRatio(shownSize, contentMode: .fit)
                                        .allowsHitTesting(false)
                                        // The frame is dragged on the photo; VoiceOver and keyboard users move and resize it in steps.
                                        .accessibilityElement()
                                        .accessibilityLabel("Crop frame")
                                        .accessibilityHint("Use the actions to move or resize the crop")
                                        .accessibilityActions {
                                            Button("Move crop left") { stepCrop(.move, -0.05, 0) }
                                            Button("Move crop right") { stepCrop(.move, 0.05, 0) }
                                            Button("Move crop up") { stepCrop(.move, 0, -0.05) }
                                            Button("Move crop down") { stepCrop(.move, 0, 0.05) }
                                            Button("Make crop larger") { stepCrop(.side(1, 1), 0.05, 0.05) }
                                            Button("Make crop smaller") { stepCrop(.side(1, 1), -0.05, -0.05) }
                                        }
                                } else if model.adjustTool == .rotate, sliding {
                                    StraightenGrid().aspectRatio(shownSize, contentMode: .fit).allowsHitTesting(false)
                                }
                            }
                        }
                        .scaleEffect(zoom)
                        .offset(pan)
                    }
                    if brushRing, model.tool == .heal || model.tool == .blur || reshapeOn {
                        // The brush as it will land on the photo at this zoom (Reshape's is sized to the selected face).
                        let r = model.tool == .heal ? CGFloat(model.brush) : model.tool == .blur ? CGFloat(model.blurBrush) : model.reshapeRadiusFraction
                        let d = r * 2 * fittedSize(geo.size).width * zoom
                        Circle().stroke(Color.white, lineWidth: 1.5).frame(width: d, height: d)
                            .shadow(color: .black.opacity(0.6), radius: 1).allowsHitTesting(false)
                    }
                    if comparing {
                        Text("Original")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.primary)
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .frame(minHeight: 28)
                            .background(canvasControlBackground())
                            .frame(maxHeight: .infinity, alignment: .top).padding(.top, 10)
                            .transition(.opacity)
                            .allowsHitTesting(false)
                    }
                }
                .animation(.default, value: comparing)
                .contentShape(Rectangle())
                .onTapGesture { location in
                    guard model.busy == nil, let p = imagePoint(location, in: geo.size) else { return }
                    switch model.tool {
                    case .heal:
                        switch model.healMode {
                        case .spot: Task { await model.heal(at: p) }
                        case .people: Task { await model.peopleTap(at: p) }
                        case .brush, .erase:
                            model.paint(to: p, erase: model.healMode == .erase, finished: true)
                        }
                    case .blur where model.blurMode.paints: model.paintBlur(to: p, finished: true)
                    case .face, .reshape, .retouch: model.selectFace(at: p)
                    default: break
                    }
                }
                .onLongPressGesture(minimumDuration: 0.15, maximumDistance: 30, pressing: { pressing in
                    // While zoomed a one-finger drag pans, so holding the photo doesn't compare (the Compare button still does).
                    // With Reshape on, holding a face is the start of a push, so only the Compare button compares.
                    // With Position shown, holding the photo is the start of moving the oval.
                    if model.tool != .heal, !reshapeOn, !positionOn, !paintOn, !cropOn { comparing = pressing && zoom <= 1.01 && pinchStart == nil }
                }, perform: {})
                .simultaneousGesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if !touching { touching = true }
                        if reshapeOn {
                            if pinchStart != nil {
                                // A second finger came down: this is a pinch, not a push.
                                if reshapeDrag == true { model.cancelReshape() }
                                reshapeDrag = false
                            } else if reshapeDrag == nil {
                                // Wait for a little movement so the first finger of a pinch doesn't push.
                                guard hypot(v.translation.width, v.translation.height) > 6 else { return }
                                reshapeDrag = imagePoint(v.startLocation, in: geo.size).map { model.beginReshape(at: $0) } ?? false
                            }
                            if reshapeDrag == true {
                                model.moveReshape(to: imagePoint(v.location, in: geo.size, clamp: false)!)
                                return
                            }
                        }
                        if paintOn {
                            if pinchStart != nil {
                                // A second finger came down: a pinch, so the stroke so far stays and painting stops.
                                if paintDrag == true { endPaint() }
                                paintDrag = false
                            } else if paintDrag == nil {
                                guard hypot(v.translation.width, v.translation.height) > 6 else { return }
                                paintDrag = true
                                if let a = imagePoint(v.startLocation, in: geo.size, clamp: false) { paint(a) }
                            }
                            if paintDrag == true, let b = imagePoint(v.location, in: geo.size, clamp: false) {
                                paint(b)
                                return
                            }
                        }
                        if cropOn {
                            if pinchStart != nil {
                                if cropDrag != nil { model.sliderEditing(false) }
                                cropDrag = nil
                                cropPan = true
                            } else if !cropPan {
                                let size = shownSize, fit = fittedSize(geo.size)
                                guard size.width > 0, let a = imagePoint(v.startLocation, in: geo.size, clamp: false),
                                      let b = imagePoint(v.location, in: geo.size, clamp: false) else { return }
                                if cropDrag == nil {
                                    guard hypot(v.translation.width, v.translation.height) > 4 else { return }
                                    // A corner or edge within about 30 points resizes; inside the frame moves it; outside pans.
                                    let f = model.adjust.cropFrame(for: size)
                                    let reach = CGSize(width: 30 / (fit.width * zoom), height: 30 / (fit.height * zoom))
                                    if let h = Adjustments.cropHandle(at: CGPoint(x: a.x / size.width, y: a.y / size.height), frame: f,
                                                                      reach: reach, edges: model.adjust.crop == .free) {
                                        cropDrag = (f, h)
                                        model.sliderEditing(true)
                                    } else {
                                        cropPan = true
                                    }
                                }
                                if let drag = cropDrag {
                                    let d = CGVector(dx: (b.x - a.x) / size.width, dy: (b.y - a.y) / size.height)
                                    model.adjust.cropRect = Adjustments.dragged(drag.frame, drag.handle, by: d, keepShape: model.adjust.crop != .free)
                                    return
                                }
                            }
                        }
                        if positionOn {
                            if pinchStart != nil {
                                if positionDrag == true { model.cancelPosition() }
                                positionDrag = false
                            } else if positionDrag == nil {
                                guard hypot(v.translation.width, v.translation.height) > 4 else { return }
                                positionDrag = model.beginPosition()
                            }
                            if positionDrag == true, let a = imagePoint(v.startLocation, in: geo.size, clamp: false),
                               let b = imagePoint(v.location, in: geo.size, clamp: false) {
                                model.movePosition(by: CGSize(width: b.x - a.x, height: b.y - a.y))
                                return
                            }
                        }
                        guard zoom > 1.01, pinchStart == nil else { dragStart = nil; return }
                        // Starts from where the photo is now, so lifting one finger after a pinch doesn't jump.
                        let start = dragStart ?? CGSize(width: pan.width - v.translation.width, height: pan.height - v.translation.height)
                        dragStart = start
                        pan = clampedPan(CGSize(width: start.width + v.translation.width, height: start.height + v.translation.height), zoom: zoom, view: geo.size)
                    }
                    .onEnded { _ in
                        touching = false; dragStart = nil
                        if reshapeDrag == true { model.endReshape() }
                        reshapeDrag = nil
                        if positionDrag == true { model.endPosition() }
                        positionDrag = nil
                        if paintDrag == true { endPaint() }
                        paintDrag = nil
                        if cropDrag != nil { model.sliderEditing(false) }
                        cropDrag = nil
                        cropPan = false
                    })
                .gesture(PinchRecognizer { state, centre, scale in twoFingerEvent(0, state, centre, scale, view: geo.size) })
                .gesture(TwoFingerPanRecognizer { state, centre, _ in twoFingerEvent(1, state, centre, nil, view: geo.size) })
                // On top of the photo's gestures, so a tap on these never lands on the photo.
                canvasControls
                DelayedPresence(value: model.busy) { BusyBadge(text: $0) }
                    .allowsHitTesting(false)
            }
        }
        .clipped()
        .toast(model.info, id: model.infoID) { $0 == "Saved to Photos" ? "checkmark.circle.fill" : nil }
    }

    /// Soft controls stay over the canvas: hold Compare at left, tap the zoom at right to fit.
    private var canvasControls: some View {
        HStack(alignment: .bottom) {
            Image(systemName: "square.split.2x1")
                .font(.system(size: 20))
                .foregroundStyle(comparing ? Color.accentText : Color.primary)
                .frame(width: 44, height: 44)
                .background(canvasControlBackground(active: comparing))
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .onLongPressGesture(minimumDuration: 0, maximumDistance: 60, pressing: { comparing = $0 }, perform: {})
                .accessibilityLabel("Compare with the original")
                .accessibilityValue(comparing ? "Showing the original" : "Showing your edits")
                .accessibilityHint("Hold to see the original. With VoiceOver or a keyboard, activate to switch.")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { comparing.toggle() }   // a hold has no keyboard or VoiceOver equivalent
                .accessibilityShowsLargeContentViewer { Label("Compare", systemImage: "square.split.2x1") }
                .opacity(model.busy == nil && !cropOn ? 1 : 0)   // in Crop the frame's corner is there
                .allowsHitTesting(!cropOn)
                .accessibilityHidden(model.busy != nil || cropOn)   // hidden on screen, so hidden from VoiceOver too
            Spacer()
            if zoom > 1.01 {
                Button {
                    withMovement { zoom = 1; pan = .zero }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 20))
                        Text(String(format: "%.1f×", zoom))
                            .font(.footnote.weight(.medium))
                            .monospacedDigit()
                    }
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, 12)
                    .frame(minWidth: 44, minHeight: 44)
                    .background(canvasControlBackground())
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Zoom \(String(format: "%.1f", zoom)) times. Fit the photo")
                .transition(.opacity)
            }
        }
        .padding(Space.m)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .animation(.default, value: zoom > 1.01)
    }

    /// A shared material surface for the canvas controls and the non-interactive Original badge.
    private func canvasControlBackground(active: Bool = false) -> some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(.regularMaterial)
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.accentColor.opacity(active ? 0.12 : 0))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(active ? Color.accentColor.opacity(0.28) : Color.primary.opacity(0.08), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.08), radius: 2, x: 0, y: 1)
    }

    /// Two fingers pinch and move the photo together: the photo point that was under the fingers' middle when they
    /// came down stays under it, at the pinch's zoom. Either recognizer starting again (a finger lifted and came back)
    /// starts from where the photo is now, so nothing jumps.
    private func twoFingerEvent(_ kind: Int, _ state: UIGestureRecognizer.State, _ centre: CGPoint, _ scale: CGFloat?, view: CGSize) {
        guard model.hasImage else { return }
        switch state {
        case .began, .changed:
            twoFingers.insert(kind)
            if state == .began, scale != nil { pinchScale = (1, 1) }
            if let scale { pinchScale.now = scale }
            if state == .began || pinchCentre == nil || pinchStart == nil {
                pinchStart = (zoom, pan)
                pinchCentre = centre
                pinchScale.base = pinchScale.now
            }
            guard let start = pinchStart, let c0 = pinchCentre else { return }
            comparing = false
            let z = min(maxZoom, max(1, start.zoom * pinchScale.now / max(0.01, pinchScale.base)))
            let k = z / start.zoom
            let a = CGPoint(x: c0.x - view.width / 2, y: c0.y - view.height / 2)
            let c = CGPoint(x: centre.x - view.width / 2, y: centre.y - view.height / 2)
            zoom = z
            // Past the photo's edges (always, at the fitted size) it follows the fingers a third as far, then springs
            // back when they lift, so the move is visible but the photo can't be lost off screen.
            let want = CGSize(width: c.x - (a.x - start.pan.width) * k, height: c.y - (a.y - start.pan.height) * k)
            let fit = clampedPan(want, zoom: z, view: view)
            pan = CGSize(width: fit.width + (want.width - fit.width) / 3, height: fit.height + (want.height - fit.height) / 3)
        default:
            twoFingers.remove(kind)
            pinchCentre = nil   // the other one, if still going, starts again from here
            guard twoFingers.isEmpty else { return }
            pinchStart = nil
            dragStart = nil
            withAnimation(Motion.movement(.easeOut(duration: 0.2))) {
                if zoom < 1.05 { zoom = 1; pan = .zero } else { pan = clampedPan(pan, zoom: zoom, view: view) }
            }
        }
    }

    /// The photo's aspect-fit size in the canvas at zoom 1.
    private func fittedSize(_ view: CGSize) -> CGSize {
        let img = shownSize
        guard img.width > 0, img.height > 0 else { return view }
        let s = min(view.width / img.width, view.height / img.height)
        return CGSize(width: img.width * s, height: img.height * s)
    }

    /// Stops the zoomed photo being dragged past its edges (a dimension smaller than the canvas stays centred).
    private func clampedPan(_ p: CGSize, zoom z: CGFloat, view: CGSize) -> CGSize {
        let f = fittedSize(view)
        let mx = max(0, (f.width * z - view.width) / 2), my = max(0, (f.height * z - view.height) / 2)
        return CGSize(width: min(mx, max(-mx, p.width)), height: min(my, max(-my, p.height)))
    }

    /// The size of the picture on screen: in Adjust it's turned (and cropped, outside Crop), elsewhere it's the preview.
    private var shownSize: CGSize {
        guard model.tool == .adjust, let d = model.display else { return model.previewSize }
        return CGSize(width: d.size.width * d.scale, height: d.size.height * d.scale)
    }

    private var reshapeOn: Bool { model.tool == .reshape }
    /// Adjust › Crop with a shape picked: a one-finger drag moves the frame (two fingers pinch and move around).
    private var cropOn: Bool { model.tool == .adjust && model.adjustTool == .crop && model.adjust.crop != .original }
    /// Heal › Brush or Erase: a one-finger drag paints the selection (two fingers pinch and move around).
    /// Blur › Brush or Erase works the same way on the people kept sharp.
    private var paintOn: Bool { (model.tool == .heal && (model.healMode == .brush || model.healMode == .erase)) || model.blurTint }

    private func paint(_ p: CGPoint) {
        if model.tool == .blur { model.paintBlur(to: p) } else { model.paint(to: p, erase: model.healMode == .erase) }
    }

    private func endPaint() {
        if model.tool == .blur { model.endBlurStroke() } else { model.endStroke() }
    }
    /// The Face › Position oval is on the photo: a one-finger drag anywhere on the canvas moves it (instead of panning).
    private var positionOn: Bool { model.tool == .face && feature == .position && model.selectedHasMesh }

    /// Maps a tap in the view to preview pixel coordinates, undoing the zoom and pan first (the image is aspect-fit).
    /// Points off the photo are nil unless `clamp` is false (a drag that runs past the edge).
    private func imagePoint(_ tap: CGPoint, in view: CGSize, clamp: Bool = true) -> CGPoint? {
        let img = shownSize
        guard img.width > 0, img.height > 0 else { return nil }
        // The photo layer is scaled about the canvas centre, then moved by `pan`.
        let p = CGPoint(x: view.width / 2 + (tap.x - view.width / 2 - pan.width) / zoom,
                        y: view.height / 2 + (tap.y - view.height / 2 - pan.height) / zoom)
        let s = min(view.width / img.width, view.height / img.height)
        let ox = (view.width - img.width * s) / 2, oy = (view.height - img.height * s) / 2
        let x = (p.x - ox) / s, y = (p.y - oy) / s
        guard !clamp || (x >= 0 && y >= 0 && x < img.width && y < img.height) else { return nil }
        return CGPoint(x: x, y: y)
    }

    // MARK: Tools

    /// The Focus rail: a continuous strip, grouped into fix and frame, beauty, then remove and replace.
    private var toolBar: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(Array(Tool.groups.enumerated()), id: \.offset) { i, group in
                        if i > 0 {
                            Divider().frame(height: 24).padding(.horizontal, 5)
                        }
                        ForEach(group) { t in toolButton(t).id(t) }
                    }
                }
                .padding(.horizontal, Space.s)
            }
            .onChange(of: model.tool) { _, t in withMovement { proxy.scrollTo(t, anchor: .center) } }
            .onAppear { proxy.scrollTo(model.tool, anchor: .center) }
        }
        .frame(height: 66)
        .sensoryFeedback(.selection, trigger: model.tool)
    }

    /// The selected tool has a soft accent backing and underline; a dot marks other tools with edits.
    private func toolButton(_ t: Tool) -> some View {
        let on = t == model.tool
        let changed = toolChanged(t)
        return Button {
            model.tool = t
        } label: {
            VStack(spacing: 4) {
                Image(systemName: t.icon)
                    .font(.title3)
                    .frame(height: 24)
                    .overlay(alignment: .topTrailing) {
                        if changed && !on {
                            Circle().fill(.secondary).frame(width: 6, height: 6).offset(x: 6, y: -2)
                        }
                    }
                Text(t.rawValue)
                    .font(.caption2.weight(on ? .semibold : .regular))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(on ? Color.accentText : Color.textSecondary)
            .padding(.horizontal, 6)
            .frame(minWidth: 66)
            .frame(height: 58)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.accentColor.opacity(on ? 0.12 : 0))
            }
            .overlay(alignment: .bottom) {
                if on {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: 14, height: 2)
                        .padding(.bottom, 3)
                }
            }
            .frame(height: 66)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(t.rawValue + (changed ? ", changed" : ""))
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityShowsLargeContentViewer { Label(t.rawValue, systemImage: t.icon) }   // the editor caps text size
    }

    /// Whether a tool has changed the photo (for the dot in the tool bar). Face and Warp count the selected face.
    private func toolChanged(_ t: Tool) -> Bool {
        switch t {
        case .enhance: return model.enhanceOn
        case .smooth: return model.smooth > 0.001
        case .retouch: return model.retouchMoved
        case .blur: return model.blur > 0.001 || model.background != .off
        case .heal: return false
        case .face: return model.faceSlidersMoved
        case .body: return !model.bodyShape.isOff
        case .reshape: return model.selectedHasPushes
        case .adjust: return !model.adjust.isOff
        }
    }

    @ViewBuilder private var toolPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch model.tool {
            case .enhance:
                if model.enhanceOn {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                        Text("Enhanced").font(.headline)
                        Spacer()
                        PanelTextButton(title: "Turn off") { Task { await model.runEnhance() } }
                            .disabled(model.busy != nil)
                    }
                    .frame(minHeight: 36)
                    sliderRow("Strength", value: $model.enhanceStrength, reset: model.enhanceStrengthDefault, undoable: false) { editing in
                        if editing { model.beginEnhanceStrength() } else { Task { await model.applyEnhanceStrength() } }
                    } onReset: {
                        model.beginEnhanceStrength()
                        model.enhanceStrength = model.enhanceStrengthDefault
                        Task { await model.applyEnhanceStrength() }
                    }
                    HintText("Fades between your photo and the enhanced one. Faces stay as they are.")
                } else {
                    HintText("Sharpens detail and cleans up noise from the photo's own pixels, up to 4× for small photos. Faces stay as they are.")
                        .padding(.top, 2)
                    Button { Task { await model.runEnhance() } } label: {
                        Label("Enhance photo", systemImage: "sparkles").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(model.busy != nil)
                }
            case .smooth:
                smoothPanel
            case .retouch:
                retouchPanel
            case .body:
                bodyPanel
            case .blur:
                ModeTabs(items: BlurPanel.allCases, selection: Binding(get: { model.blurPanel }, set: { model.showBlurPanel($0) }),
                         title: { $0 == .remove ? "Remove" : $0.rawValue })
                if model.blurPanel == .blur {
                    sliderRow("Strength", value: $model.blur)
                        .disabled(model.background != .off)
                } else {
                    removeBackgroundChoices
                }
                HStack(spacing: Space.s) {
                    Text("Refine").font(.subheadline).foregroundStyle(Color.textSecondary)
                    ModeTabs(items: BlurMode.allCases, selection: $model.blurMode, title: { $0 == .view ? "Auto" : $0.rawValue })
                }
                .disabled(model.personMatte == nil)
                if model.blurMode.paints {
                    HStack(spacing: Space.s) {
                        sliderRow("Brush size", value: $model.blurBrush, range: 0.005...0.15, reset: 0.04, undoable: false)
                        PanelTextButton(title: "Reset") { model.resetBlurEdits() }
                            .disabled(model.blurEdits.isEmpty || model.busy != nil)
                    }
                }
                if model.blurPanel == .remove {
                    removeBackgroundGuidance
                } else {
                    HintText(blurCaption)
                }
            case .heal:
                if model.healMode == .spot {
                    healSpotPanel
                } else {
                    ModeTabs(items: HealMode.allCases, selection: $model.healMode)
                    if model.healMode != .people {
                        sliderRow("Brush size", value: $model.brush, range: 0.004...0.08, reset: 0.025, undoable: false)
                    }
                    if model.healMode.selects {
                        HStack(spacing: Space.s) {
                            PanelTextButton(title: "Add shadow") { Task { await model.addShadow() } }
                            PanelTextButton(title: "Clear") { model.clearSelection() }
                            Spacer()
                            PanelTextButton(title: "Remove", icon: "wand.and.stars", prominent: true) { Task { await model.removeSelection() } }
                        }
                        .disabled(!model.hasSelection || model.busy != nil)
                    }
                    HintText(healCaption)
                }
            case .face:
                VStack(alignment: .leading, spacing: 0) {
                    areaTabs
                    subtabChips
                    if feature == .position {
                        positionFaceControls
                    } else if let f = feature {
                        focusedFaceControls(f, category: area)
                    } else {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Color.clear.frame(minHeight: FaceControlLayout.rowHeight)
                            faceControlFooter(unavailable: true)
                        }
                    }
                }
            case .adjust:
                AdjustPanel(adjust: $model.adjust, tool: $model.adjustTool, editing: { e in
                    sliding = e
                    model.sliderEditing(e)
                }, photoCropStyle: true, photoRotateStyle: true, photoColorStyle: true)
                .disabled(model.busy != nil)
                .onChange(of: model.adjust) { old, new in
                    // Moving the crop frame in Crop changes only the frame on top; the picture under it stays.
                    var o = old; o.cropRect = new.cropRect
                    if !(o == new && model.adjustTool == .crop) { model.renderPreview() }
                }
                .onChange(of: model.adjustTool) { _, _ in model.renderPreview() }
            case .reshape:
                warpPanel
            }
        }
        .animation(Motion.movement, value: model.tool)
        .onChange(of: model.smooth) { _, _ in model.renderPreview() }
        .onChange(of: model.enhanceStrength) { _, _ in model.dragEnhanceStrength() }
        .onChange(of: model.slim) { _, _ in model.renderPreview() }
        .onChange(of: model.eyes) { _, _ in model.renderPreview() }
        .onChange(of: model.eyeWidth) { _, _ in model.renderPreview() }
        .onChange(of: model.eyeHeight) { _, _ in model.renderPreview() }
        .onChange(of: model.eyeTilt) { _, _ in model.renderPreview() }
        .onChange(of: model.eyeDistance) { _, _ in model.renderPreview() }
        .onChange(of: model.nose) { _, _ in model.renderPreview() }
        .onChange(of: model.noseSize) { _, _ in model.renderPreview() }
        .onChange(of: model.noseWidth) { _, _ in model.renderPreview() }
        .onChange(of: model.noseLift) { _, _ in model.renderPreview() }
        .onChange(of: model.noseTip) { _, _ in model.renderPreview() }
        .onChange(of: model.size) { _, _ in model.renderPreview() }
        .onChange(of: model.width) { _, _ in model.renderPreview() }
        .onChange(of: model.perspective) { _, _ in model.renderPreview() }
        .onChange(of: model.positionX) { _, _ in model.renderPreview() }
        .onChange(of: model.positionY) { _, _ in model.renderPreview() }
        .onChange(of: model.smirk) { _, _ in model.renderPreview() }
        .onChange(of: model.jaw) { _, _ in model.renderPreview() }
        .onChange(of: model.chin) { _, _ in model.renderPreview() }
        .onChange(of: model.jawSize) { _, _ in model.renderPreview() }
        .onChange(of: model.define) { _, _ in model.renderPreview() }
        .onChange(of: model.jawLength) { _, _ in model.renderPreview() }
        .onChange(of: model.lips) { _, _ in model.renderPreview() }
        .onChange(of: model.lipSize) { _, _ in model.renderPreview() }
        .onChange(of: model.lipWidth) { _, _ in model.renderPreview() }
        .onChange(of: model.browThick) { _, _ in model.renderPreview() }
        .onChange(of: model.browLift) { _, _ in model.renderPreview() }
        .onChange(of: model.browShape) { _, _ in model.renderPreview() }
        .onChange(of: model.browTilt) { _, _ in model.renderPreview() }
        .onChange(of: model.browRaise) { _, _ in model.renderPreview() }
        .onChange(of: model.smile) { _, _ in model.renderPreview() }
        .onChange(of: model.forehead) { _, _ in model.renderPreview() }
        .onChange(of: model.headHeight) { _, _ in model.renderPreview() }
        .onChange(of: model.teeth) { _, _ in model.renderPreview() }
        .onChange(of: model.brightEyes) { _, _ in model.renderPreview() }
        .onChange(of: model.tone) { _, _ in model.renderPreview() }
        .onChange(of: model.blemish) { _, _ in model.renderPreview() }
        .onChange(of: model.makeupLips) { _, _ in model.renderPreview() }
        .onChange(of: model.hairAmount) { _, _ in model.renderPreview() }
        .onChange(of: model.makeupBlush) { _, _ in model.renderPreview() }
        .onChange(of: model.makeupBrows) { _, _ in model.renderPreview() }
        .onChange(of: model.makeupLiner) { _, _ in model.renderPreview() }
        .onChange(of: model.bodyWaist) { _, _ in model.renderPreview() }
        .onChange(of: model.bodyLegs) { _, _ in model.renderPreview() }
        .onChange(of: model.bodyTaller) { _, _ in model.renderPreview() }
        .onChange(of: model.wrinkles) { _, _ in model.renderPreview() }
        .onChange(of: model.underEyes) { _, _ in model.renderPreview() }
        .onChange(of: model.blur) { _, _ in model.renderPreview() }
        .onChange(of: model.blurMode) { _, _ in model.updateBlurOverlay() }
    }

    private var subtab: String { subtabs[area] ?? area.subtabs[0] }
    /// The working slider behind the picked subtab, if one is built yet.
    private var feature: FaceFeature? { area.feature(subtab) }

    /// Whether any slider in this main tab (or behind this subtab) is moved on the selected face.
    private func changed(_ a: FaceArea, _ sub: String? = nil) -> Bool {
        (sub.map { [a.feature($0)] } ?? a.subtabs.map(a.feature)).contains { f in
            guard let f else { return false }
            return f == .position ? model.positionMoved : abs(model[keyPath: f.value]) > 0.001
        }
    }

    /// Stacked rails keep selection separate from edits on the selected face.
    private var areaTabs: some View {
        ScrollViewReader { proxy in
            FaceNavigationRail {
                HStack(spacing: Space.xs) {
                    ForEach(FaceArea.allCases) { a in
                        faceNavigationButton(a.rawValue, selected: a == area, edited: changed(a), category: true) {
                            withMovement { area = a }
                        }
                        .id(a)
                    }
                }
            }
            .onAppear { proxy.scrollTo(area, anchor: .center) }
            .onChange(of: area) { _, a in withMovement { proxy.scrollTo(a, anchor: .center) } }
        }
        .sensoryFeedback(.selection, trigger: area)
    }

    /// Reopening a category reveals its remembered option, including options beyond the visible edge.
    private var subtabChips: some View {
        ScrollViewReader { proxy in
            FaceNavigationRail {
                HStack(spacing: Space.xs) {
                    ForEach(area.subtabs, id: \.self) { sub in
                        faceNavigationButton(sub, selected: sub == subtab, edited: changed(area, sub), category: false) {
                            subtabs[area] = sub
                        }
                        .id(sub)
                    }
                }
            }
            .onAppear { proxy.scrollTo(subtab, anchor: .center) }
            .onChange(of: subtab) { _, sub in withMovement { proxy.scrollTo(sub, anchor: .center) } }
            .id(area)
        }
        .sensoryFeedback(.selection, trigger: subtab)
    }

    private func faceNavigationButton(_ title: String, selected: Bool, edited: Bool, category: Bool,
                                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font((category ? Font.subheadline : Font.footnote).weight(selected ? .semibold : .regular))
                    .lineLimit(1).fixedSize()
                if edited {
                    Circle().fill(Color.secondary).frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(selected ? Color.accentText : Color.textSecondary)
            .padding(.horizontal, Space.m)
            .frame(minWidth: category ? 54 : 58)
            .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 6 : 0)
            .frame(minHeight: 32)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.accentColor.opacity(selected ? 0.12 : 0))
            }
            .overlay(alignment: .bottom) {
                if selected {
                    Capsule().fill(Color.accentColor).frame(width: 14, height: 2)
                        .padding(.bottom, 3)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(FaceNavigationButtonStyle())
        .accessibilityLabel(title)
        .accessibilityValue(edited ? "Edits applied" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private struct FaceNavigationButtonStyle: ButtonStyle {
        @Environment(\.isEnabled) private var isEnabled

        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
        }
    }

    private struct FaceRailEdges: Equatable {
        var leading = false
        var trailing = false
    }

    /// Edge fades describe actual horizontal overflow without intercepting navigation touches.
    private struct FaceNavigationRail<Content: View>: View {
        @State private var edges = FaceRailEdges()
        private let content: Content

        init(@ViewBuilder content: () -> Content) { self.content = content() }

        var body: some View {
            ScrollView(.horizontal, showsIndicators: false) { content }
                .onScrollGeometryChange(for: FaceRailEdges.self) { geometry in
                    FaceRailEdges(leading: geometry.visibleRect.minX > 1,
                                  trailing: geometry.visibleRect.maxX < geometry.contentSize.width - 1)
                } action: { _, new in edges = new }
                .overlay(alignment: .leading) {
                    if edges.leading { fade(from: .leading, to: .trailing) }
                }
                .overlay(alignment: .trailing) {
                    if edges.trailing { fade(from: .trailing, to: .leading) }
                }
                .fixedSize(horizontal: false, vertical: true)   // as tall as its buttons, which grow with the text
        }

        private func fade(from start: UnitPoint, to end: UnitPoint) -> some View {
            LinearGradient(colors: [Color(.systemBackground), .clear], startPoint: start, endPoint: end)
                .frame(width: Space.l)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// Every Face slider uses the approved Nose layout; the selected rail option supplies the visible label.
    private func focusedFaceControls(_ f: FaceFeature, category: FaceArea) -> some View {
        let value = model[keyPath: f.value]
        let edited = abs(value) > 0.001
        let unavailable = model.busy != nil || (f.needsMesh && !model.selectedHasMesh)
        let directions = f.directions
        let oneWay = f.range.lowerBound == 0
        let valueLabel = oneWay ? String(Int((value * 100).rounded())) : ValueSlider.label(value)
        let directionHint = oneWay
            ? "Left: \(directions.negative). Zero is neutral. Right: \(directions.positive)."
            : "Negative: \(directions.negative). Zero is neutral. Positive: \(directions.positive)."
        let hint = f.explanation + " " + directionHint
        let binding = Binding(get: { model[keyPath: f.value] }, set: { model[keyPath: f.value] = $0 })

        return VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.s) {
                ValueSlider(value: binding, range: f.range, reset: 0, editing: { editing in
                    sliding = editing
                    model.sliderEditing(editing)
                }, showsValue: false)
                .overlay(alignment: oneWay ? .bottomLeading : .bottom) {
                    Capsule().fill(unavailable ? Color(.tertiaryLabel) : Color.secondary)
                        .frame(width: 1.5, height: 9).padding(.bottom, 1)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                .disabled(unavailable)
                .accessibilityLabel("\(category.rawValue), \(f.title)")
                .accessibilityValue(valueLabel + (edited ? "" : ", neutral"))
                .accessibilityHint(hint)

                adjustmentValueBadge(valueLabel, edited: edited, unavailable: unavailable)

                adjustmentResetControl(label: "Reset \(category.rawValue) \(f.title)",
                                       disabled: abs(value) < 0.001 || unavailable) {
                    model.sliderEditing(true)
                    model[keyPath: f.value] = 0
                    model.sliderEditing(false)
                }
            }
            .frame(minHeight: FaceControlLayout.rowHeight)

            faceControlFooter(directions: directions, unavailable: unavailable)
        }
    }

    /// Position keeps its canvas oval and existing two-axis reset, with the same row/footer geometry as sliders.
    private var positionFaceControls: some View {
        let unavailable = model.busy != nil || !model.selectedHasMesh

        return VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.s) {
                Text("Drag the oval around the head")
                    .font(.subheadline)
                    .foregroundStyle(unavailable ? Color(.tertiaryLabel) : Color.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                adjustmentResetControl(label: "Reset Position", disabled: !model.positionMoved || unavailable,
                                       hint: "Returns the oval to the center") {
                    model.resetPosition()
                }
            }
            .frame(minHeight: FaceControlLayout.rowHeight)
            // The oval is dragged on the photo; VoiceOver and keyboard users move it in steps instead.
            .accessibilityElement(children: .contain)
            .accessibilityAction(named: "Move oval left") { model.nudgePosition(dx: -1, dy: 0) }
            .accessibilityAction(named: "Move oval right") { model.nudgePosition(dx: 1, dy: 0) }
            .accessibilityAction(named: "Move oval up") { model.nudgePosition(dx: 0, dy: -1) }
            .accessibilityAction(named: "Move oval down") { model.nudgePosition(dx: 0, dy: 1) }

            faceControlFooter(unavailable: unavailable)
        }
    }

    /// Face, Warp and Spot share value and reset styling so their control states stay consistent.
    private func adjustmentValueBadge(_ label: String, edited: Bool, unavailable: Bool) -> some View {
        Text(label)
            .font(.subheadline.weight(.medium).monospacedDigit())
            .foregroundStyle(unavailable ? Color(.tertiaryLabel) : edited ? Color.accentText : Color.textSecondary)
            .padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? 6 : 0)
            .frame(minWidth: FaceControlLayout.valueWidth, minHeight: FaceControlLayout.valueHeight)
            .fixedSize()
            .background {
                RoundedRectangle(cornerRadius: FaceControlLayout.valueRadius, style: .continuous)
                    .fill(edited && !unavailable ? Color.accentColor.opacity(0.12) : Color(.secondarySystemBackground))
            }
            .accessibilityHidden(true)
    }

    private func adjustmentResetControl(label: String, disabled: Bool,
                                        hint: String = "Returns only this adjustment to zero",
                                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "arrow.counterclockwise")
        }
        .buttonStyle(PhotoEditorTopBarButtonStyle())
        .disabled(disabled)
        .accessibilityLabel(label)
        .accessibilityHint(hint)
    }

    private func faceControlFooter(directions: (negative: String, positive: String)? = nil,
                                   unavailable: Bool) -> some View {
        footerLayout {
            Group {
                if model.busy != nil {
                    HintText("Available when processing finishes")
                } else if unavailable || model.faceCount == 0 {
                    HintText(faceCaption)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        if let directions {
                            HStack(alignment: .top, spacing: Space.xs) {
                                Text(directions.negative)
                                Spacer(minLength: Space.xs)
                                Text(directions.positive).multilineTextAlignment(.trailing)
                            }
                            .font(.footnote).foregroundStyle(Color.textSecondary)
                            .accessibilityHidden(true)
                        } else {
                            HintText(feature?.hint ?? faceCaption)
                        }
                        if model.faceCount > 1 {
                            Text("Face \((model.selectedFace ?? 0) + 1) of \(model.faceCount) · tap another face to switch")
                                .font(.caption2).foregroundStyle(Color.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            PanelTextButton(title: "Reset all") { model.resetFaceSliders() }
                .disabled(!model.faceSlidersMoved || model.busy != nil)
                .frame(width: dynamicTypeSize.isAccessibilitySize ? nil : FaceControlLayout.accessoryWidth, alignment: .trailing)
        }
        .frame(minHeight: FaceControlLayout.footerHeight)
    }

    private var faceCaption: String {
        if model.faceCount == 0 { return "No face found in this photo" }
        if !model.reshaping, feature == nil { return "\(area.rawValue) \(subtab) is coming soon" }
        if !model.reshaping, let f = feature, f.needsMesh, !model.selectedHasMesh { return "Couldn't map this face closely enough for \(subtab). Try a sharper photo with the face towards the camera" }
        let hint = model.reshaping ? "" : feature?.hint ?? ""
        if model.faceCount == 1 { return hint }
        let which = "Face \((model.selectedFace ?? 0) + 1) of \(model.faceCount) · tap another face to switch"
        return hint.isEmpty ? which : "\(hint) · \(which)"
    }

    /// Stacked brush settings reuse Face's controls without adding image undo steps.
    private var warpPanel: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            warpParameter("Brush size", value: $model.reshapeSize, range: 0.08...0.5, reset: 0.22,
                          hint: "Changes the area pushed by each drag. Smaller affects less of the face; larger affects more.")
            warpParameter("Strength", value: $model.reshapeStrength, range: 0.1...1, reset: 1,
                          hint: "Changes how far the face moves with your drag. Lower is gentler; higher is stronger.")

            footerLayout {
                VStack(alignment: .leading, spacing: 0) {
                    if model.busy != nil {
                        HintText("Available after processing.\nYour settings are kept.")
                    } else {
                        HintText(model.faceCount == 0
                                 ? "No face found in this photo.\nPan off-face · Pinch zoom."
                                 : "Drag a face to push.\nPan off-face · Pinch zoom.")
                        if model.faceCount > 1 {
                            Text("Face \((model.selectedFace ?? 0) + 1) of \(model.faceCount) · tap another face to switch")
                                .font(.caption2).foregroundStyle(Color.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                PanelTextButton(title: "Reset face") { model.resetReshape() }
                    .disabled(!model.selectedHasPushes || model.busy != nil)
                    .fixedSize()
                    .accessibilityHint("Removes only this face's Warp pushes. Keeps Face adjustments and brush settings.")
            }
            .frame(minHeight: FaceControlLayout.footerHeight)
        }
    }

    private func warpParameter(_ title: String, value: Binding<Float>, range: ClosedRange<Float>,
                               reset: Float, hint: String) -> some View {
        let edited = abs(value.wrappedValue - reset) > 0.001
        let unavailable = model.busy != nil
        let span = max(0.0001, range.upperBound - range.lowerBound)
        let valueLabel = String(Int(((value.wrappedValue - range.lowerBound) / span * 100).rounded()))
        let resetLabel = String(Int(((reset - range.lowerBound) / span * 100).rounded()))

        return VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(unavailable ? Color(.tertiaryLabel) : Color.primary)
                .frame(minHeight: 20, alignment: .leading)
                .accessibilityHidden(true)

            HStack(spacing: Space.s) {
                ValueSlider(value: value, range: range, reset: reset, editing: { editing in
                    sliding = editing
                    brushRing = editing
                }, showsValue: false)
                .disabled(unavailable)
                .accessibilityLabel(title)
                .accessibilityValue(valueLabel + (edited ? "" : ", default"))
                .accessibilityHint(hint + " Default is \(resetLabel).")

                adjustmentValueBadge(valueLabel, edited: edited, unavailable: unavailable)

                adjustmentResetControl(label: "Reset \(title)",
                                       disabled: abs(value.wrappedValue - reset) < 0.001 || unavailable,
                                       hint: "Returns only \(title) to its default, \(resetLabel).") {
                    value.wrappedValue = reset
                }
            }
            .frame(minHeight: FaceControlLayout.rowHeight)
        }
    }

    /// Spot uses Face's controls, with brush Reset directly below its value and no image undo step.
    private var healSpotPanel: some View {
        let range: ClosedRange<Float> = 0.004...0.08
        let reset: Float = 0.025
        let unavailable = model.busy != nil
        let edited = abs(model.brush - reset) >= 0.001
        let valueLabel = String(Int(((model.brush - range.lowerBound) / (range.upperBound - range.lowerBound) * 100).rounded()))

        return VStack(alignment: .leading, spacing: 0) {
            ModeTabs(items: HealMode.allCases, selection: $model.healMode)
                .frame(minHeight: FaceControlLayout.rowHeight)

            VStack(alignment: .leading, spacing: 0) {
                Text("Brush size")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(unavailable ? Color(.tertiaryLabel) : Color.primary)
                    .frame(minHeight: 20, alignment: .leading)
                    .accessibilityHidden(true)

                HStack(spacing: Space.s) {
                    ValueSlider(value: $model.brush, range: range, reset: reset, editing: { editing in
                        sliding = editing
                        brushRing = editing
                    }, showsValue: false)
                    .disabled(unavailable)
                    .accessibilityLabel("Brush size")
                    .accessibilityValue(valueLabel + (edited ? "" : ", default"))
                    .accessibilityHint("Left: smaller. Right: larger. Default is 28. Tap a spot to heal. Pinch to zoom.")

                    adjustmentValueBadge(valueLabel, edited: edited, unavailable: unavailable)
                }
                .frame(minHeight: FaceControlLayout.rowHeight)

                HStack(alignment: .top, spacing: Space.s) {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        HStack(spacing: Space.xs) {
                            Text("Smaller")
                            Spacer(minLength: Space.xs)
                            Text("Larger")
                        }
                        .font(.footnote)
                        .foregroundStyle(Color.textSecondary)
                        .frame(minHeight: 18)
                        .opacity(unavailable ? 0 : 1)
                        .accessibilityHidden(true)

                        HintText(unavailable ? "Available when processing finishes." : "Tap a spot to heal. Pinch to zoom.")
                            .frame(minHeight: 18, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    adjustmentResetControl(label: "Reset brush size",
                                           disabled: abs(model.brush - reset) < 0.001 || unavailable,
                                           hint: "Returns brush size to 28. Keeps healed spots.") {
                        model.brush = reset
                    }
                    .frame(minWidth: FaceControlLayout.valueWidth)
                }
                .frame(minHeight: FaceControlLayout.rowHeight, alignment: .top)
                .padding(.top, Space.xs)
            }
            .padding(.top, Space.xs)
        }
    }

    private var healCaption: String {
        switch model.healMode {
        case .spot: return "Tap a spot to remove it. Pinch to zoom in on small spots."
        case .people: return model.hasSelection ? "Tap another person to add them, or tap the outline to remove" : "Tap a person to outline them; tap again to remove"
        case .brush: return "Paint over anything to remove. Two fingers move and zoom."
        case .erase: return "Paint to take parts out of the selection"
        }
    }

    // MARK: Body

    /// One rail of options and Face's focused slider row. The sliders change every person found.
    private var bodyPanel: some View {
        let f = bodyOption
        let value = model[keyPath: f.value]
        let edited = abs(value) > 0.001
        let bodies = model.bodies ?? []
        let noBody = model.bodies?.isEmpty == true
        // Each slider needs its own part of a person: a waist in the photo, a thigh, or hips with legs below.
        let missingPart: String? = noBody || model.bodies == nil ? nil : f.missing(in: bodies)
        let unavailable = model.busy != nil || noBody || missingPart != nil
        let oneWay = f.range.lowerBound == 0
        let valueLabel = oneWay ? String(Int((value * 100).rounded())) : ValueSlider.label(value)
        let binding = Binding(get: { model[keyPath: f.value] }, set: { model[keyPath: f.value] = $0 })
        let room = f == .taller ? BodyAnalyzer.tallerRoom(bodies: model.bodies ?? [], height: Int(model.previewSize.height)) : 1

        return VStack(alignment: .leading, spacing: 0) {
            FaceNavigationRail {
                HStack(spacing: Space.xs) {
                    ForEach(BodyOption.allCases) { o in
                        faceNavigationButton(o.rawValue, selected: o == bodyOption, edited: abs(model[keyPath: o.value]) > 0.001, category: true) {
                            bodyOption = o
                        }
                    }
                }
            }
            .sensoryFeedback(.selection, trigger: bodyOption)

            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(spacing: Space.s) {
                    ValueSlider(value: binding, range: f.range, reset: 0, editing: { editing in
                        sliding = editing
                        model.sliderEditing(editing)
                    }, showsValue: false)
                    .overlay(alignment: oneWay ? .bottomLeading : .bottom) {
                        Capsule().fill(unavailable ? Color(.tertiaryLabel) : Color.secondary)
                            .frame(width: 1.5, height: 9).padding(.bottom, 1)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                    .disabled(unavailable)
                    .accessibilityLabel("Body, \(f.rawValue)")
                    .accessibilityValue(valueLabel + (edited ? "" : ", neutral"))
                    .accessibilityHint(f.explanation)

                    adjustmentValueBadge(valueLabel, edited: edited, unavailable: unavailable)

                    adjustmentResetControl(label: "Reset Body \(f.rawValue)", disabled: !edited || unavailable) {
                        model.sliderEditing(true)
                        model[keyPath: f.value] = 0
                        model.sliderEditing(false)
                    }
                }
                .frame(minHeight: FaceControlLayout.rowHeight)

                footerLayout {
                    Group {
                        if model.busy != nil {
                            HintText("Available when processing finishes")
                        } else if noBody {
                            HintText("No person found in this photo")
                        } else if let missingPart {
                            HintText(missingPart)
                        } else if f == .taller && room < 0.3 {
                            HintText("Needs some floor below the feet to stretch into")
                        } else {
                            HStack(alignment: .top, spacing: Space.xs) {
                                Text(f.directions.negative)
                                Spacer(minLength: Space.xs)
                                Text(f.directions.positive).multilineTextAlignment(.trailing)
                            }
                            .font(.footnote).foregroundStyle(Color.textSecondary)
                            .accessibilityHidden(true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    PanelTextButton(title: "Reset all") {
                        model.sliderEditing(true)
                        model.bodyWaist = 0; model.bodyLegs = 0; model.bodyTaller = 0
                        model.sliderEditing(false)
                    }
                    .disabled(model.bodyShape.isOff || model.busy != nil)
                    .frame(width: dynamicTypeSize.isAccessibilitySize ? nil : FaceControlLayout.accessoryWidth, alignment: .trailing)
                    .accessibilityHint("Returns waist, legs and height to the original")
                }
                .frame(minHeight: FaceControlLayout.footerHeight)
            }
        }
    }

    // MARK: Retouch

    /// Retouch reuses Face's stacked rails and focused slider: a category, its options, one slider.
    private var retouchPanel: some View {
        let sub = retouchArea == .hair ? model.hairShade.rawValue
            : retouchArea == .liner ? model.linerStyle.name : retouchSubtabs[retouchArea] ?? retouchArea.subtabs[0]
        return VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                FaceNavigationRail {
                    HStack(spacing: Space.xs) {
                        ForEach(RetouchArea.allCases) { a in
                            faceNavigationButton(a.rawValue, selected: a == retouchArea, edited: retouchChanged(a), category: true) {
                                withMovement { retouchArea = a }
                            }
                            .id(a)
                        }
                    }
                }
                .onAppear { proxy.scrollTo(retouchArea, anchor: .center) }
                .onChange(of: retouchArea) { _, a in withMovement { proxy.scrollTo(a, anchor: .center) } }
            }
            .sensoryFeedback(.selection, trigger: retouchArea)
            ScrollViewReader { proxy in
                FaceNavigationRail {
                    HStack(spacing: Space.xs) {
                        ForEach(retouchArea.subtabs, id: \.self) { option in
                            faceNavigationButton(option, selected: option == sub, edited: retouchChanged(retouchArea, option), category: false) {
                                retouchSubtabs[retouchArea] = option
                                if retouchArea == .hair, let shade = HairShade(rawValue: option) { model.setHairShade(shade) }
                                if retouchArea == .liner, let style = LinerStyle.allCases.first(where: { $0.name == option }) { model.setLinerStyle(style) }
                            }
                            .id(option)
                        }
                    }
                }
                .onAppear { proxy.scrollTo(sub, anchor: .center) }
                .onChange(of: sub) { _, o in withMovement { proxy.scrollTo(o, anchor: .center) } }
                .id(retouchArea)
            }
            .sensoryFeedback(.selection, trigger: sub)
            if let f = retouchArea.feature(sub) {
                focusedRetouchControls(f, category: retouchArea)
            }
        }
        .onChange(of: retouchArea) { _, a in if a == .hair { model.findHair() } }
    }

    private func retouchChanged(_ a: RetouchArea, _ sub: String? = nil) -> Bool {
        if a == .hair { return model.hairAmount > 0.001 && (sub == nil || sub == model.hairShade.rawValue) }
        if a == .liner { return model.makeupLiner > 0.001 && (sub == nil || sub == model.linerStyle.name) }
        return (sub.map { [$0] } ?? a.subtabs).contains { o in a.feature(o).map { abs(model[keyPath: $0.value]) > 0.001 } ?? false }
    }

    /// The same row as Face's one-way sliders (Smile, Define): slider, value badge and reset, then the footer.
    private func focusedRetouchControls(_ f: RetouchFeature, category: RetouchArea) -> some View {
        let value = model[keyPath: f.value]
        let edited = abs(value) > 0.001
        let unavailable = model.busy != nil || (f == .hair ? model.hairFound == false : model.faceCount == 0)
        let valueLabel = String(Int((value * 100).rounded()))
        let binding = Binding(get: { model[keyPath: f.value] }, set: { model[keyPath: f.value] = $0 })

        return VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.s) {
                ValueSlider(value: binding, range: 0...1, reset: 0, editing: { editing in
                    sliding = editing
                    model.sliderEditing(editing)
                }, showsValue: false)
                .overlay(alignment: .bottomLeading) {
                    Capsule().fill(unavailable ? Color(.tertiaryLabel) : Color.secondary)
                        .frame(width: 1.5, height: 9).padding(.bottom, 1)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                .disabled(unavailable)
                .accessibilityLabel("\(category.rawValue), \(f.title)")
                .accessibilityValue(valueLabel + (edited ? "" : ", neutral"))
                .accessibilityHint(f.explanation + " Left: \(f.directions.negative). Right: \(f.directions.positive).")

                adjustmentValueBadge(valueLabel, edited: edited, unavailable: unavailable)

                adjustmentResetControl(label: "Reset \(category.rawValue) \(f.title)",
                                       disabled: abs(value) < 0.001 || unavailable) {
                    model.sliderEditing(true)
                    model[keyPath: f.value] = 0
                    model.sliderEditing(false)
                }
            }
            .frame(minHeight: FaceControlLayout.rowHeight)

            footerLayout {
                Group {
                    if model.busy != nil {
                        HintText("Available when processing finishes")
                    } else if f == .hair && model.findingHair {
                        HintText("Finding the hair…")
                    } else if f == .hair && model.hairFound == false {
                        HintText("No hair found in this photo")
                    } else if f != .hair && model.faceCount == 0 {
                        HintText("No face found in this photo")
                    } else {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(alignment: .top, spacing: Space.xs) {
                                Text(f.directions.negative)
                                Spacer(minLength: Space.xs)
                                Text(f.directions.positive).multilineTextAlignment(.trailing)
                            }
                            .font(.footnote).foregroundStyle(Color.textSecondary)
                            .accessibilityHidden(true)
                            if model.faceCount > 1 && f != .hair {
                                Text("Face \((model.selectedFace ?? 0) + 1) of \(model.faceCount) · tap another face to switch")
                                    .font(.caption2).foregroundStyle(Color.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                PanelTextButton(title: "Reset all") { model.resetRetouch() }
                    .disabled(!model.retouchMoved || model.busy != nil)
                    .frame(width: dynamicTypeSize.isAccessibilitySize ? nil : FaceControlLayout.accessoryWidth, alignment: .trailing)
                    .accessibilityHint("Returns every Retouch adjustment on this face, and the hair colour, to zero")
            }
            .frame(minHeight: FaceControlLayout.footerHeight)
        }
    }

    /// Labeled swatches change only Remove's presentation; the model keeps its existing undo boundary.
    private var removeBackgroundChoices: some View {
        HStack(spacing: Space.s) {
            ForEach(BackgroundChoice.allCases) { choice in
                removeBackgroundChoice(choice)
            }
        }
        .disabled(model.busy != nil)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Background options")
    }

    private func removeBackgroundChoice(_ choice: BackgroundChoice) -> some View {
        let selected = model.background == choice

        return Button { model.setBackground(choice) } label: {
            VStack(spacing: Space.xs) {
                ZStack {
                    backgroundSwatch(choice)
                        .frame(width: 36, height: 36)
                        .clipShape(Circle())
                        .overlay {
                            Circle().stroke(Color(.separator), lineWidth: 1)
                        }
                        .overlay {
                            if selected {
                                Circle().stroke(Color.accentColor, lineWidth: 2)
                                    .padding(-3)
                            }
                        }
                }
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)

                Text(choice.rawValue)
                    .font(.footnote.weight(selected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .foregroundStyle(selected ? Color.accentText : Color.textSecondary)
            .frame(maxWidth: .infinity, minHeight: 68)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.accentColor.opacity(selected ? 0.12 : 0))
            }
            .overlay(alignment: .topTrailing) {
                if selected {
                    Circle().fill(Color.accentColor)
                        .overlay {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                        }
                        .overlay { Circle().stroke(Color(.systemBackground), lineWidth: 2) }
                        .frame(width: 16, height: 16)
                        .padding(.trailing, Space.s)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(FaceNavigationButtonStyle())
        .accessibilityLabel(choice.rawValue)
        .accessibilityHint(backgroundChoiceHint(choice))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private func backgroundSwatch(_ choice: BackgroundChoice) -> some View {
        switch choice {
        case .off:
            Color(.secondarySystemBackground)
                .overlay {
                    Image(systemName: "nosign")
                        .font(.system(size: 18))
                        .foregroundStyle(Color.textSecondary)
                }
        case .clear:
            // The canvas uses these same neutral squares in both appearances; they are not saved into the PNG.
            Canvas { context, size in
                let square: CGFloat = 6
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.94)))
                for row in 0..<Int(ceil(size.height / square)) {
                    for column in 0..<Int(ceil(size.width / square)) where (row + column).isMultiple(of: 2) {
                        let rect = CGRect(x: CGFloat(column) * square, y: CGFloat(row) * square,
                                          width: square, height: square)
                        context.fill(Path(rect), with: .color(Color(white: 0.78)))
                    }
                }
            }
        case .white:
            Color.white
        case .black:
            Color.black
        }
    }

    private func backgroundChoiceHint(_ choice: BackgroundChoice) -> String {
        switch choice {
        case .off: return "Turns off background removal and keeps your Blur setting."
        case .clear: return "Checkerboard squares preview transparency. Saves a transparent PNG."
        case .white: return "Saves with a white background."
        case .black: return "Saves with a black background."
        }
    }

    /// Keep detection feedback separate from the export note so Clear never hides the current state.
    private var removeBackgroundGuidance: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top, spacing: Space.xs) {
                if model.findingPeople {
                    ProgressView().controlSize(.mini)
                        .accessibilityHidden(true)
                }
                Text(removeBackgroundCaption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(model.background == .clear ? "Clear saves a transparent PNG." :
                 model.background == .off ? "Your Blur setting is kept." :
                 "Saves with a \(model.background.rawValue.lowercased()) background.")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote)
        .foregroundStyle(Color.textSecondary)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
    }

    private var removeBackgroundCaption: String {
        guard let matte = model.personMatte else {
            return model.findingPeople ? "Detecting people…" : "People haven't been detected yet."
        }
        // Keep the existing Brush/Erase guidance while correcting the mask.
        if model.blurMode.paints { return blurCaption }
        if !matte.hasPerson { return "No person found. Use Brush to paint what to keep." }
        if model.background == .off { return "Background removal is off." }
        return "Ready. Everyone found is kept."
    }

    private var blurCaption: String {
        switch model.blurMode {
        case .brush: return "Paint parts that should stay sharp"
        case .erase: return "Paint parts that should be blurred"
        case .view: break
        }
        if model.blurPanel == .blur, model.background != .off { return "Remove background is on; set it to Off to blur instead" }
        if model.blurPanel == .remove, model.personMatte?.hasPerson == false { return "No person found. Use Brush to paint what to keep" }
        if model.blurPanel == .remove, model.background == .clear { return "Saves as a see-through PNG" }
        guard let m = model.personMatte else { return model.findingPeople ? "Finding people…" : "Blurs what's behind the people" }
        return m.hasPerson ? "Everyone found stays sharp" : "No person found, so the whole photo is blurred"
    }

    /// Smooth's Quiet row: a fixed value badge and reset above a full-width system slider.
    private var smoothPanel: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                Text("Smooth skin")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(model.busy == nil ? Color.primary : Color.textSecondary)
                Spacer(minLength: Space.s)
                Text("\(Int((model.smooth * 100).rounded()))")
                    .font(.subheadline.monospacedDigit().weight(.medium))
                    .foregroundStyle(model.busy == nil && model.smooth >= 0.001 ? Color.accentText : Color.textSecondary)
                    .padding(.horizontal, Space.s)
                    .frame(minWidth: 44, minHeight: 32)
                    .background {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.accentColor.opacity(model.busy == nil && model.smooth >= 0.001 ? 0.12 : 0))
                    }
                    .accessibilityHidden(true)   // the slider announces its value
                Button {
                    model.sliderEditing(true)
                    model.smooth = 0
                    model.sliderEditing(false)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .buttonStyle(PhotoEditorTopBarButtonStyle())
                .disabled(abs(model.smooth) < 0.001 || model.busy != nil)
                .accessibilityLabel("Reset Smooth skin")
            }
            .frame(minHeight: 44)

            Slider(value: $model.smooth, in: 0...1, onEditingChanged: { editing in
                sliding = editing
                model.sliderEditing(editing)
            })
            .frame(height: 44)
            .disabled(model.busy != nil)
            .accessibilityLabel("Smooth skin")

            HintText(model.busy != nil ? "Available when processing finishes" :
                     model.faceCount == 0 ? "No face found in this photo" : "Edges, eyes and lips stay sharp")
        }
    }

    /// A labelled slider with a reset button that puts it back to `reset` (greyed out while it's already there).
    /// For undoable sliders a drag or a reset is one undo step; the others show the brush size on the photo while
    /// they move. `onEditing` and `onReset` replace that for sliders with their own steps (Enhance's Strength).
    private func sliderRow(_ title: String, value: Binding<Float>, range: ClosedRange<Float> = 0...1, reset: Float = 0, undoable: Bool = true,
                           onEditing: ((Bool) -> Void)? = nil, onReset: (() -> Void)? = nil) -> some View {
        // At the accessibility text sizes the title goes above the slider, so neither is cut short.
        let stacked = dynamicTypeSize.isAccessibilitySize
        return (stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xs)) : AnyLayout(HStackLayout(spacing: Space.s))) {
            Text(title)
                .font(.subheadline)
                .lineLimit(stacked ? nil : 1).minimumScaleFactor(stacked ? 1 : 0.8)
                .frame(width: stacked ? nil : 92, alignment: .leading)
            ValueSlider(value: value, range: range, reset: reset, editing: { editing in
                sliding = editing
                if let onEditing { onEditing(editing) } else if undoable { model.sliderEditing(editing) } else { brushRing = editing }
            })
            .accessibilityLabel(title)
            ResetButton(label: "Reset \(title)") {
                if let onReset { onReset(); return }
                if undoable { model.sliderEditing(true) }
                value.wrappedValue = reset
                if undoable { model.sliderEditing(false) }
            }
            .disabled(abs(value.wrappedValue - reset) < 0.001 || model.busy != nil)
        }
        .frame(minHeight: 42)
    }
}

extension Tool {
    /// The tool bar's groups: fix and frame the photo, beauty, then remove and replace.
    static let groups: [[Tool]] = [[.enhance, .adjust], [.smooth, .retouch, .face, .body, .reshape], [.heal, .blur]]

    var icon: String {
        switch self {
        case .enhance: return "sparkles"
        case .smooth: return "drop"
        case .retouch: return "wand.and.stars"
        case .blur: return "person.and.background.dotted"
        case .heal: return "bandage"
        case .face: return "face.smiling"
        case .body: return "figure.stand"
        case .reshape: return "hand.draw"
        case .adjust: return "slider.horizontal.3"
        }
    }

    /// One line about the tool, for the home screen.
    var blurb: String {
        switch self {
        case .enhance: return "Sharper detail"
        case .smooth: return "Soft, even skin"
        case .retouch: return "Skin, teeth, eyes"
        case .blur: return "Blur or remove"
        case .heal: return "Spots and people"
        case .face: return "Reshape features"
        case .body: return "Waist, legs, height"
        case .reshape: return "Push by hand"
        case .adjust: return "Crop and light"
        }
    }
}

/// Shared geometry for the approved Face, Warp and Spot controls. Reset targets use the top bar's 44 pt size.
private enum FaceControlLayout {
    static let rowHeight: CGFloat = 44
    static let valueWidth: CGFloat = 44
    static let valueHeight: CGFloat = 32
    static let valueRadius: CGFloat = 10
    static let footerHeight: CGFloat = 28
    static let accessoryWidth: CGFloat = valueWidth + rowHeight + 2 * Space.s
}

/// The Body tool's sliders.
private enum BodyOption: String, CaseIterable, Identifiable {
    case waist = "Waist", legs = "Legs", taller = "Taller"
    var id: String { rawValue }

    var value: ReferenceWritableKeyPath<EditorModel, Float> {
        switch self {
        case .waist: return \.bodyWaist
        case .legs: return \.bodyLegs
        case .taller: return \.bodyTaller
        }
    }

    var range: ClosedRange<Float> { self == .taller ? 0...1 : -1...1 }

    /// Why this slider can't act on anyone in `bodies`, or nil when it can.
    func missing(in bodies: [BodyGeometry]) -> String? {
        switch self {
        case .waist: return bodies.contains(where: \.hasWaist) ? nil : "The waist isn't in this photo"
        case .legs: return bodies.contains(where: \.hasThigh) ? nil : "Legs aren't in this photo"
        case .taller: return bodies.contains(where: \.hasLegs) ? nil : "Needs the hips and legs in the photo"
        }
    }

    var directions: (negative: String, positive: String) {
        switch self {
        case .waist: return ("Wider", "Slimmer")
        case .legs: return ("Fuller", "Slimmer")
        case .taller: return ("Original", "Taller")
        }
    }

    var explanation: String {
        switch self {
        case .waist: return "Narrows or widens the waist of everyone found. Right is slimmer."
        case .legs: return "Narrows or widens the thighs and calves. Right is slimmer."
        case .taller: return "Lengthens the legs from the hips to the feet, using the floor below the feet."
        }
    }
}

/// Retouch's categories and their options. Each option is one of the selected face's colour changes.
private enum RetouchArea: String, CaseIterable, Identifiable {
    case skin = "Skin", teeth = "Teeth", eyes = "Eyes", makeup = "Makeup", liner = "Liner", hair = "Hair"
    var id: String { rawValue }

    var subtabs: [String] {
        switch self {
        case .skin: return ["Blemishes", "Wrinkles", "Under eyes", "Tone"]
        case .teeth: return ["Whiten"]
        case .eyes: return ["Brighten"]
        case .makeup: return ["Lips", "Blush", "Brows"]
        case .liner: return LinerStyle.allCases.map(\.name)
        case .hair: return HairShade.allCases.map(\.rawValue)
        }
    }

    func feature(_ sub: String) -> RetouchFeature? {
        switch (self, sub) {
        case (.skin, "Blemishes"): return .blemish
        case (.skin, "Wrinkles"): return .wrinkles
        case (.skin, "Under eyes"): return .underEyes
        case (.skin, "Tone"): return .tone
        case (.teeth, "Whiten"): return .teeth
        case (.eyes, "Brighten"): return .brightEyes
        case (.makeup, "Lips"): return .lips
        case (.makeup, "Blush"): return .blush
        case (.makeup, "Brows"): return .brows
        case (.liner, _): return .liner
        case (.hair, _): return .hair
        default: return nil
        }
    }
}

/// Retouch's sliders, 0...1 each, on the selected face.
private enum RetouchFeature {
    case blemish, wrinkles, underEyes, tone, teeth, brightEyes, lips, blush, brows, liner, hair

    var value: ReferenceWritableKeyPath<EditorModel, Float> {
        switch self {
        case .blemish: return \.blemish
        case .wrinkles: return \.wrinkles
        case .underEyes: return \.underEyes
        case .tone: return \.tone
        case .teeth: return \.teeth
        case .brightEyes: return \.brightEyes
        case .lips: return \.makeupLips
        case .blush: return \.makeupBlush
        case .brows: return \.makeupBrows
        case .liner: return \.makeupLiner
        case .hair: return \.hairAmount
        }
    }

    var title: String {
        switch self {
        case .blemish: return "Blemishes"
        case .wrinkles: return "Wrinkles"
        case .underEyes: return "Under eyes"
        case .tone: return "Tone"
        case .teeth: return "Whiten"
        case .brightEyes: return "Brighten"
        case .lips: return "Lips"
        case .blush: return "Blush"
        case .brows: return "Brows"
        case .liner: return "Liner"
        case .hair: return "Colour"
        }
    }

    var directions: (negative: String, positive: String) {
        switch self {
        case .blemish: return ("Original", "Clearer")
        case .wrinkles: return ("Original", "Smoother")
        case .underEyes: return ("Original", "Brighter")
        case .tone: return ("Original", "More even")
        case .teeth: return ("Original", "Whiter")
        case .brightEyes: return ("Original", "Brighter")
        case .lips: return ("None", "Rose")
        case .blush: return ("None", "Rosy")
        case .brows: return ("Original", "Fuller")
        case .liner: return ("None", "Full")
        case .hair: return ("Original", "Full colour")
        }
    }

    var explanation: String {
        switch self {
        case .blemish: return "Finds small spots and redness on the skin and fills them with the skin around them. Moles and freckles stay."
        case .wrinkles: return "Softens fine lines, such as forehead lines and crow's feet, while keeping the skin's texture."
        case .underEyes: return "Lightens dark circles and lines under the eyes towards the colour of the cheeks."
        case .tone: return "Evens out blotches and redness. Shading and texture stay."
        case .teeth: return "Takes the yellow out of teeth and brightens them. Lips and gums stay."
        case .brightEyes: return "Brightens the whites and irises and takes out redness."
        case .lips: return "Adds a rose tint to the lips. Their shading and texture show through; teeth stay."
        case .blush: return "Adds a soft pink to the apples of the cheeks."
        case .brows: return "Deepens and fills in the eyebrows."
        case .liner: return "Draws a crisp black line along each upper lash line with a wing: Natural is fine with a short flick, Winged a classic cat eye, Bold thick with a soft line under the outer lower lid. The slider fades it. Not drawn on closed eyes or over glasses."
        case .hair: return "Colours the hair with the picked shade, keeping its own highlights and strands. Works best on one person."
        }
    }
}

/// The Face tab's main tabs and their subtabs. Subtabs without a FaceFeature are buttons only for now.
private enum FaceArea: String, CaseIterable, Identifiable {
    case face = "Face", head = "Head", jaw = "Jaw", nose = "Nose", eyes = "Eyes", lips = "Lips", eyebrows = "Eyebrows", forehead = "Forehead"
    var id: String { rawValue }

    var subtabs: [String] {
        switch self {
        case .face: return ["Size", "Width", "Smile", "Position", "Perspective", "Smirk"]
        case .head: return ["Size", "Width", "Height"]
        case .jaw: return ["Jaw", "Jawline", "Chin", "Size", "Define", "Length"]
        case .nose: return ["Size", "Width", "Narrow", "Lift", "Tip"]
        case .eyes: return ["Size", "Width", "Height", "Tilt", "Distance"]
        case .lips: return ["Size", "Height", "Width"]
        case .eyebrows: return ["Thick", "Lift", "Shape", "Tilt", "Raise"]
        case .forehead: return ["Height"]
        }
    }

    /// The slider each subtab drives.
    func feature(_ sub: String) -> FaceFeature? {
        switch (self, sub) {
        case (.face, "Size"): return .size
        case (.face, "Width"): return .width
        case (.face, "Smile"): return .smile
        case (.face, "Position"): return .position
        case (.face, "Perspective"): return .perspective
        case (.face, "Smirk"): return .smirk
        case (.head, "Size"): return .size
        case (.head, "Width"): return .width
        case (.head, "Height"): return .headHeight
        case (.jaw, "Jaw"): return .jaw
        case (.jaw, "Jawline"): return .slim
        case (.jaw, "Chin"): return .chin
        case (.jaw, "Size"): return .jawSize
        case (.jaw, "Define"): return .define
        case (.jaw, "Length"): return .jawLength
        case (.nose, "Size"): return .noseSize
        case (.nose, "Width"): return .noseWidth
        case (.nose, "Narrow"): return .nose
        case (.nose, "Lift"): return .noseLift
        case (.nose, "Tip"): return .noseTip
        case (.eyes, "Size"): return .eyes
        case (.eyes, "Width"): return .eyeWidth
        case (.eyes, "Height"): return .eyeHeight
        case (.eyes, "Tilt"): return .eyeTilt
        case (.eyes, "Distance"): return .eyeDistance
        case (.lips, "Size"): return .lipSize
        case (.lips, "Height"): return .lips
        case (.lips, "Width"): return .lipWidth
        case (.eyebrows, "Thick"): return .browThick
        case (.eyebrows, "Lift"): return .browLift
        case (.eyebrows, "Shape"): return .browShape
        case (.eyebrows, "Tilt"): return .browTilt
        case (.eyebrows, "Raise"): return .browRaise
        case (.forehead, "Height"): return .forehead
        default: return nil
        }
    }
}

/// The Face tab's sliders. Jawline and Eyes use Apple Vision's landmarks; the rest use MediaPipe's face mesh.
private enum FaceFeature: String, CaseIterable, Identifiable {
    case slim = "Slim", size = "Size", width = "Width", headHeight = "Head height", position = "Position", perspective = "Perspective", eyes = "Eyes", eyeWidth = "Eye width", eyeHeight = "Eye height",
         eyeTilt = "Eye tilt", eyeDistance = "Eye distance", nose = "Nose",
         noseSize = "Nose size", noseWidth = "Nose width", noseLift = "Nose lift", noseTip = "Nose tip", jaw = "Jaw",
         chin = "Chin", jawSize = "Jaw size", define = "Define", jawLength = "Jaw length", lips = "Lips", lipSize = "Lip size",
         lipWidth = "Lip width", browThick = "Brow thick", browLift = "Brow lift", browShape = "Brow shape", browTilt = "Brow tilt",
         browRaise = "Brow raise", smile = "Smile", smirk = "Smirk",
         forehead = "Forehead"
    var id: String { rawValue }

    var value: ReferenceWritableKeyPath<EditorModel, Float> {
        switch self {
        case .slim: return \.slim
        case .size: return \.size
        case .width: return \.width
        case .headHeight: return \.headHeight
        case .perspective: return \.perspective
        case .position: return \.positionX   // Position has an oval on the photo instead of a slider
        case .eyes: return \.eyes
        case .eyeWidth: return \.eyeWidth
        case .eyeHeight: return \.eyeHeight
        case .eyeTilt: return \.eyeTilt
        case .eyeDistance: return \.eyeDistance
        case .nose: return \.nose
        case .noseSize: return \.noseSize
        case .noseWidth: return \.noseWidth
        case .noseLift: return \.noseLift
        case .noseTip: return \.noseTip
        case .jaw: return \.jaw
        case .chin: return \.chin
        case .jawSize: return \.jawSize
        case .define: return \.define
        case .jawLength: return \.jawLength
        case .lips: return \.lips
        case .lipSize: return \.lipSize
        case .lipWidth: return \.lipWidth
        case .browThick: return \.browThick
        case .browLift: return \.browLift
        case .browShape: return \.browShape
        case .browTilt: return \.browTilt
        case .browRaise: return \.browRaise
        case .smile: return \.smile
        case .smirk: return \.smirk
        case .forehead: return \.forehead
        }
    }

    var title: String {
        switch self {
        case .slim: return "Jawline"
        case .jawSize: return "Size"
        case .jawLength: return "Length"
        case .lips: return "Height"
        case .lipSize: return "Size"
        case .lipWidth: return "Width"
        case .browThick: return "Thick"
        case .browLift: return "Lift"
        case .browShape: return "Shape"
        case .browTilt: return "Tilt"
        case .browRaise: return "Raise"
        case .forehead: return "Height"
        case .headHeight: return "Height"
        case .eyes: return "Size"
        case .eyeWidth: return "Width"
        case .eyeHeight: return "Height"
        case .eyeTilt: return "Tilt"
        case .eyeDistance: return "Distance"
        case .nose: return "Narrow"
        case .noseSize: return "Size"
        case .noseWidth: return "Width"
        case .noseLift: return "Lift"
        case .noseTip: return "Tip"
        case .jaw: return "Jaw"
        default: return rawValue
        }
    }

    /// Two-way sliders start in the middle: left makes it smaller, right bigger.
    var range: ClosedRange<Float> {
        [.slim, .size, .width, .headHeight, .perspective, .eyes, .eyeWidth, .eyeHeight, .eyeTilt, .eyeDistance, .noseSize, .noseWidth, .noseLift, .noseTip, .jaw, .chin, .jawSize, .jawLength, .lips, .lipSize, .lipWidth, .browThick, .browLift, .browShape, .browTilt, .browRaise, .smirk,
         .forehead].contains(self) ? -1...1 : 0...1
    }

    var hint: String {
        switch self {
        case .size: return "Left smaller, right bigger"
        case .width: return "Left narrower, right wider"
        case .headHeight: return "Left shorter, right taller"
        case .perspective: return "Left as if further away, right closer"
        case .position: return "The head turns towards the oval"
        case .smirk: return "Left lifts the left corner, right the right one"
        case .slim: return "Left slimmer, right fuller"
        case .eyes: return "Left smaller, right bigger"
        case .eyeWidth: return "Left shorter, right longer, corner to corner"
        case .eyeHeight: return "Left less open, right more open"
        case .eyeTilt: return "Left outer corners down, right up"
        case .eyeDistance: return "Left closer together, right further apart"
        case .nose: return "Slims the bridge of the nose"
        case .noseSize: return "Left smaller, right bigger"
        case .noseWidth: return "Left narrower, right wider"
        case .noseLift: return "Left tip down, right tip up"
        case .noseTip: return "Left smaller tip, right bigger"
        case .jaw: return "Left narrower, right wider"
        case .chin: return "Left shorter, right longer"
        case .jawSize: return "Left smaller, right bigger"
        case .define: return "Tightens under the jaw and sharpens its corners"
        case .jawLength: return "Left shorter, right longer"
        case .lips: return "Left thinner, right fuller"
        case .lipSize: return "Left smaller, right bigger"
        case .lipWidth: return "Left narrower, right wider"
        case .browThick: return "Left thinner, right thicker"
        case .browLift: return "Left outer ends down, right up; inner ends stay"
        case .browShape: return "Left flatter, right more arched"
        case .browTilt: return "Left outer ends down, right up, turning about the middle"
        case .browRaise: return "Left lower, right higher"
        case .forehead: return "Left lower hairline, right higher"
        default: return ""
        }
    }

    var needsMesh: Bool { ![.slim, .eyes].contains(self) }   // these two fall back to Apple Vision's landmarks

    /// Short endpoint words. One-way adjustments describe the original photo at their leading edge.
    var directions: (negative: String, positive: String) {
        switch self {
        case .size, .eyes, .noseSize, .noseTip, .jawSize, .lipSize: return ("Smaller", "Larger")
        case .width, .noseWidth, .jaw, .lipWidth: return ("Narrower", "Wider")
        case .headHeight: return ("Shorter", "Taller")
        case .perspective: return ("Farther", "Closer")
        case .slim: return ("Slimmer", "Fuller")
        case .eyeWidth, .chin, .jawLength: return ("Shorter", "Longer")
        case .eyeHeight: return ("Less open", "More open")
        case .eyeTilt, .noseLift, .browLift, .browTilt: return ("Down", "Up")
        case .eyeDistance: return ("Closer", "Farther")
        case .nose: return ("Original", "Slimmer")
        case .define: return ("Original", "Defined")
        case .lips: return ("Thinner", "Fuller")
        case .browThick: return ("Thinner", "Thicker")
        case .browShape: return ("Flatter", "Arched")
        case .browRaise, .forehead: return ("Lower", "Higher")
        case .smile: return ("Original", "More smile")
        case .smirk: return ("Left corner", "Right corner")
        case .position: return ("", "")   // Position keeps its canvas control, not a slider.
        }
    }

    /// Anatomical guidance is announced with the slider; the normal visible footer stays as compact endpoint words.
    var explanation: String {
        switch self {
        case .size: return "Scales the whole head, including hair."
        case .width: return "Changes head width, including temples and hair."
        case .headHeight: return "Changes head height from chin to hair."
        case .position: return "The head turns towards the oval."
        case .perspective: return "Changes the apparent camera distance to the face."
        case .slim: return "Changes the fullness of the jawline."
        case .eyes: return "Changes overall eye size."
        case .eyeWidth: return "Changes eye length, corner to corner."
        case .eyeHeight: return "Changes the eye opening."
        case .eyeTilt: return "Tilts the outer eye corners."
        case .eyeDistance: return "Changes the spacing between the eyes."
        case .nose: return "Slims the nose bridge."
        case .noseSize: return "Scales the whole nose."
        case .noseWidth: return "Adjusts nostrils and wings."
        case .noseLift: return "Moves the tip down or up."
        case .noseTip: return "Changes the nose tip size."
        case .jaw: return "Changes the width of the jaw corners."
        case .chin: return "Changes chin length."
        case .jawSize: return "Changes overall jaw size."
        case .define: return "Tightens beneath the jaw and sharpens its corners."
        case .jawLength: return "Changes the length of the lower face."
        case .lips: return "Changes lip fullness."
        case .lipSize: return "Changes overall mouth size."
        case .lipWidth: return "Changes mouth width."
        case .browThick: return "Changes eyebrow thickness."
        case .browLift: return "Moves the outer brow ends; the inner ends stay."
        case .browShape: return "Changes the eyebrow arch."
        case .browTilt: return "Turns each brow about its middle."
        case .browRaise: return "Moves the whole eyebrows lower or higher."
        case .smile: return "Raises both mouth corners."
        case .smirk: return "Raises the corner on the photo's left or right."
        case .forehead: return "Moves the hairline to change forehead height."
        }
    }
}

/// Face › Position: the oval to drag, on the selected face, drawn over the aspect-fit photo. Its long radius is at least
/// 18 points on screen, so it stays easy to see and grab on small faces.
private struct PositionHandle: View {
    @ObservedObject var model: EditorModel
    var zoom: CGFloat = 1

    var body: some View {
        let imageSize = model.previewSize
        GeometryReader { geo in
            if let h = model.positionHandle() {
                let s = min(geo.size.width / max(imageSize.width, 1), geo.size.height / max(imageSize.height, 1))
                let fw = imageSize.width * s, fh = imageSize.height * s
                let ox = (geo.size.width - fw) / 2, oy = (geo.size.height - fh) / 2
                let major = max(h.major * fw, 18 / zoom), minor = major * h.minor / h.major
                // The frame's height is the short axis; turned so it points along `angle`, at the middle of the face.
                Ellipse().fill(Color.white.opacity(0.3))
                    .overlay(Ellipse().stroke(Color.faceGuide, lineWidth: 2.5 / zoom))
                    .frame(width: 2 * major, height: 2 * minor)
                    .rotationEffect(.radians(h.angle - .pi / 2))
                    .position(x: ox + h.puck.x * fw, y: oy + h.puck.y * fh)
            }
        }
    }
}

/// Two thin curves bracketing each face, drawn over the aspect-fit photo: cyan on the selected face, white on the others.
/// The video editor draws the same curves (VideoFaceGuides).
struct FaceGuides: View {
    // Observed directly (not passed in as a closure) so the guides redraw whenever the picked face or a slider changes.
    @ObservedObject var model: EditorModel
    var zoom: CGFloat = 1   // the canvas zoom, so lines stay the same width on screen

    var body: some View {
        let imageSize = model.previewSize
        GeometryReader { geo in
            let s = min(geo.size.width / max(imageSize.width, 1), geo.size.height / max(imageSize.height, 1))
            let fw = imageSize.width * s, fh = imageSize.height * s
            let ox = (geo.size.width - fw) / 2, oy = (geo.size.height - fh) / 2
            let faces = model.faceGuides(minGap: 14 / max(s * zoom, 0.001))   // never closer than 14 points on screen
            let style = StrokeStyle(lineWidth: 1.75 / zoom, lineCap: .round, lineJoin: .round)
            ZStack {
                Self.path(faces.filter { !$0.selected }.flatMap(\.curves), ox, oy, fw, fh).stroke(Color.white, style: style)
                Self.path(faces.filter(\.selected).flatMap(\.curves), ox, oy, fw, fh).stroke(Color.faceGuide, style: style)
            }
        }
    }

    /// Smooth curves through the landmarks (quadratic segments between midpoints), placed on the fitted photo.
    static func path(_ curves: [[CGPoint]], _ ox: CGFloat, _ oy: CGFloat, _ fw: CGFloat, _ fh: CGFloat) -> Path {
        Path { p in
            for c in curves where c.count > 1 {
                let v = c.map { CGPoint(x: ox + $0.x * fw, y: oy + $0.y * fh) }
                p.move(to: v[0])
                for i in 1..<v.count - 1 {
                    let mid = CGPoint(x: (v[i].x + v[i + 1].x) / 2, y: (v[i].y + v[i + 1].y) / 2)
                    p.addQuadCurve(to: mid, control: v[i])
                }
                p.addLine(to: v[v.count - 1])
            }
        }
    }
}
