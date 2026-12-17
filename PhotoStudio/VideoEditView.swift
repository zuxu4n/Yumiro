import SwiftUI
import AVFoundation
import Photos
import CoreTransferable
import UniformTypeIdentifiers

/// A video picked from Photos, copied into the app's temporary folder.
struct PickedMovie: Transferable, Identifiable {
    let url: URL
    var id: URL { url }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("in-\(UUID().uuidString).\(received.file.pathExtension)")
            try FileManager.default.copyItem(at: received.file, to: dest)
            return PickedMovie(url: dest)
        }
    }
}

/// Plays a video with the look drawn on it, with the photo editor's Face and Adjust controls, and saves a new copy (with its sound) to Photos.
struct VideoEditView: View {
    let movie: PickedMovie
    var close: () -> Void
    @State private var looks = VideoLooks()   // every effect starts at none, as on the camera
    @State private var selected = 0           // the person whose sliders show, in the box's roster
    @State private var picked: Int?           // the one the user chose, who gets the sliders back when they return
    @State private var onScreen: [Int] = []   // the people in the picture now, biggest face first
    @State private var selectedGone: Date?    // when the selected person left the picture
    @State private var area: FaceArea = .face              // the Face part shown, and the option picked in each
    @State private var subtabs: [FaceArea: String] = [:]
    @State private var retouch: VideoRetouch = .smooth     // the Retouch slider shown
    @State private var adjust = Adjustments()
    @State private var adjustTool: AdjustTool = .brightness
    @State private var panel: VideoPanel = .face
    @State private var asset: AVURLAsset?
    @State private var player = AVPlayer()
    @State private var duration = 0.0      // seconds
    @State private var scrubTime: Double?  // where the finger is on the frame strip
    @State private var chaser: SeekChaser?
    @State private var strip = StripFrames()
    @State private var stripTask: Task<Void, Never>?
    @State private var composition: AVVideoComposition?
    @State private var compositionTask: Task<Void, Never>?
    @State private var playing = false
    @State private var saving: Double?     // export progress, 0...1
    @State private var message: String?
    @State private var loop: Any?
    @State private var box = LookBox()
    @State private var sliding = false     // a Face slider is being dragged
    @State private var comparing = false
    @State private var canvasZoom = CanvasZoom()
    @State private var touch: VideoTouch?           // what the finger on the video is doing
    @State private var holdTask: Task<Void, Never>?
    @State private var tap: (place: CGPoint, at: Date)?   // a touch that may turn out to be a tap
    @GestureState private var touching = false
    @State private var videoArea = CGSize.zero
    @State private var controlsHeight: CGFloat = 236
    @State private var screenHeight: CGFloat = 800
    private var maxControlsHeight: CGFloat { max(236, screenHeight * 0.45) }

    var body: some View {
        VStack(spacing: 0) {
            topBar.dynamicTypeSize(.large)
            Color(.secondarySystemBackground)
                .overlay {
                    PlayerLayerView(player: player)
                        .scaleEffect(canvasZoom.zoom)
                        .offset(canvasZoom.pan)
                        .allowsHitTesting(false)   // zoomed, it would reach over the bars
                }
                .clipped()
                .contentShape(Rectangle())
                .simultaneousGesture(DragGesture(minimumDistance: 0)
                    .updating($touching) { _, on, _ in on = true }
                    .onChanged { touchMoved($0.translation, from: $0.startLocation) }
                    .onEnded { _ in touchEnded() })
                .gesture(PinchRecognizer { state, centre, scale in twoFingerEvent(0, state, centre, scale) })
                .gesture(TwoFingerPanRecognizer { state, centre, _ in twoFingerEvent(1, state, centre, nil) })
                .onChange(of: touching) { _, on in if !on { touchEnded() } }   // also when iOS cuts the touch short
                .onGeometryChange(for: CGSize.self) { $0.size } action: {
                    videoArea = $0
                    canvasZoom.settle(view: $0, picture: pictureSize)
                    updateGuides()
                }
                .overlay {
                    if panel != .adjust {
                        VideoFaceGuides(player: player, box: box, selected: selected, zoom: canvasZoom.zoom, pan: canvasZoom.pan)
                            .opacity(sliding || comparing ? 0.3 : 1)   // dim, don't hide, while adjusting, as on photos
                            .animation(.easeInOut(duration: sliding ? 0.15 : 0.35), value: sliding || comparing)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .bottomTrailing) { timeLabel.padding(Space.s) }
                .overlay(alignment: .bottomLeading) {
                    Group {
                        if canvasZoom.zoomed {
                            FitZoomButton(zoom: canvasZoom.zoom, picture: "video") {
                                withMovement { canvasZoom.fit() }
                                zoomEnded()
                            }
                        }
                    }
                    .padding(Space.s)
                    .animation(.default, value: canvasZoom.zoomed)
                }
            HStack(spacing: Space.s) {
                playButton
                if duration > 0 {
                    FrameStrip(frames: strip, player: player, duration: duration, scrubTime: scrubTime, scrub: scrub, end: endScrub)
                } else {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(.secondarySystemBackground)).frame(height: 44)
                }
            }
            .padding(.horizontal, Space.l)
            .padding(.top, Space.s)
            // The controls grow with the text size and scroll past about half the screen, so the video stays in view.
            ScrollView(.vertical) { controls }
                .scrollDisabled(controlsHeight <= maxControlsHeight)
                .scrollIndicatorsFlash(onAppear: true)
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(max(controlsHeight, 236), maxControlsHeight))
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { screenHeight = $0 }
        .disabled(saving != nil)
        .overlay {
            if let saving {
                ZStack {
                    Color.black.opacity(0.2).ignoresSafeArea()
                    ProgressView(value: saving) {
                        Text("Saving video")
                    } currentValueLabel: {
                        Text("\(Int(saving * 100))%").monospacedDigit()
                    }
                    .frame(width: 200)
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                .transition(.opacity)
            }
        }
        .overlay(alignment: .top) {
            if let message {
                Toast(text: message, icon: message == "Saved to Photos" ? "done.round" : nil)
                    .padding(.top, 60)
                    .task(id: message) {
                        try? await Task.sleep(for: .seconds(2.5))
                        if self.message == message { withAnimation { self.message = nil } }
                    }
            }
        }
        .animation(.default, value: message)
        .animation(.default, value: saving != nil)
        .sensoryFeedback(.success, trigger: message) { _, new in new == "Saved to Photos" }
        .task { await load() }
        .task {
            while !Task.isCancelled { followFaces(); try? await Task.sleep(for: .milliseconds(100)) }
        }
        .onDisappear {
            compositionTask?.cancel()
            stripTask?.cancel()
            holdTask?.cancel()
            player.pause()
            if let loop { NotificationCenter.default.removeObserver(loop) }
            try? FileManager.default.removeItem(at: movie.url)   // our own temporary copy
        }
        .onReceive(player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main)) { _ in
            // iOS pauses it for a call or behind another app. At its end it stops only to start again.
            if player.rate != 0 || player.currentTime().seconds < duration - 0.1 { playing = player.rate != 0 }
        }
        .onChange(of: looks) { _, new in box.looks = new; refresh() }
        .onChange(of: panel) { sliding = false; updateGuides() }
        .onChange(of: strip.triedOnce) {
            // Auto looks at the whole video, through the strip's frames, before it first plays.
            guard strip.triedOnce, let tone = AutoTone.analyse(strip.images.compactMap { $0 }) else { return }
            box.autoTone = tone
            if adjust.auto > 0.001 { refresh() }
        }
        .onChange(of: adjust) { old, new in
            box.adjust = new
            if old.crop != new.crop || old.cropRect?.size != new.cropRect?.size || old.turns % 2 != new.turns % 2 {
                compositionTask?.cancel()
                compositionTask = Task { await recompose() }   // the newest picture size wins
            } else {
                refresh()
            }
        }
    }

    private var topBar: some View {
        HStack {
            StudioIconButton(icon: "close", label: "Close video") { close() }
                .disabled(saving != nil)
            Spacer()
            Text("Hold to compare · Pinch to zoom").font(.footnote).foregroundStyle(Color.textSecondary)
            Spacer()
            Button("Save") { Task { await save() } }
                .brandButton()
                .disabled(saving != nil || composition == nil)
                .accessibilityHint("Saves a copy to Photos")
        }
        .padding(.leading, Space.s).padding(.trailing, Space.l)
        .frame(height: 52)
    }

    private var playButton: some View {
        StudioIconButton(icon: playing ? "pause" : "play", label: playing ? "Pause" : "Play", onPhoto: true) { togglePlay() }
    }

    /// Where the video is and how long it is, over its corner.
    @ViewBuilder private var timeLabel: some View {
        if duration > 0 {
            TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                Text("\(FrameStrip.clock(scrubTime ?? player.currentTime().seconds)) / \(FrameStrip.clock(duration))")
                    .font(.footnote.monospacedDigit())
                    .padding(.horizontal, Space.s).frame(height: 26)
                    .background(.regularMaterial, in: Capsule())
            }
            .dynamicTypeSize(.large)   // a label over the picture, one size like the bars
            .allowsHitTesting(false)
            .accessibilityHidden(true)   // the frame strip says it
        }
    }

    /// Moves to `time` as a finger drags along the frame strip, paused and with the look drawn on each frame it stops at.
    private func scrub(to time: Double) {
        if playing || player.rate != 0 { player.pause(); playing = false }
        box.scrubbing = true
        scrubTime = time
        let chaser = self.chaser ?? SeekChaser(player)
        self.chaser = chaser
        chaser.seek(to: time)
    }

    /// The finger let go: the video stays there, and its faces are found afresh on that frame.
    private func endScrub() {
        guard box.scrubbing else { return }
        chaser?.finish {
            box.scrubbing = false
            scrubTime = nil
            refresh()
        }
    }

    // MARK: Fingers on the video

    private var pictureSize: CGSize { composition?.renderSize ?? .zero }

    /// One finger: holding still compares, and dragging a zoomed video moves it. It waits a moment before comparing, as
    /// it may be the first finger of a pinch.
    private func touchMoved(_ moved: CGSize, from start: CGPoint) {
        if canvasZoom.pinching { touch = .moving }   // what's left of a pinch only moves the video
        if touch == nil { tap = (start, Date()) }
        if touch == .moving || hypot(moved.width, moved.height) > 10 { tap = nil }
        switch touch {
        case nil:
            touch = .waiting
            holdTask = Task {
                try? await Task.sleep(for: .milliseconds(150))
                if !Task.isCancelled, touch == .waiting { touch = .comparing; compare(true) }
            }
        case .waiting where canvasZoom.zoomed && hypot(moved.width, moved.height) > 8: touch = .moving
        case .moving: canvasZoom.drag(by: moved, view: videoArea, picture: pictureSize)
        default: break
        }
    }

    private func touchEnded() {
        holdTask?.cancel()
        touch = nil
        canvasZoom.endDrag()
        compare(false)
        if let tap, Date().timeIntervalSince(tap.at) < 0.35 { pickFace(at: tap.place) }
        tap = nil
    }

    // MARK: Whose sliders show

    /// A tap on a face gives it the sliders, as on photos.
    private func pickFace(at place: CGPoint) {
        guard panel != .adjust, videoArea.width > 0, let lines = box.lines(at: player.currentTime().seconds),
              let face = lines.face(at: canvasZoom.place(place, view: videoArea, picture: lines.size)) else { return }
        picked = face
        selected = face
        selectedGone = nil
    }

    /// The sliders belong to someone in the picture: the person picked, or else the biggest face. They stay put while
    /// that person is gone for a moment, and while a slider or the video is being touched.
    private func followFaces() {
        guard !sliding, touch == nil, let lines = box.lines(at: player.currentTime().seconds) else { return }
        let people = lines.faces.map(\.id)
        if people != onScreen { onScreen = people }
        if let picked, people.contains(picked) {
            if selected != picked { selected = picked }
            selectedGone = nil
        } else if people.isEmpty || people.contains(selected) {
            selectedGone = nil
        } else if player.rate == 0 || Date().timeIntervalSince(selectedGone ?? .now) > 0.7 {
            selected = people[0]
            selectedGone = nil
        } else if selectedGone == nil {
            selectedGone = .now
        }
    }

    /// Which of several faces the sliders change, in the photo editor's words.
    private var whichFace: String? {
        guard onScreen.count > 1, let i = onScreen.sorted().firstIndex(of: selected) else { return nil }
        return "Face \(i + 1) of \(onScreen.count). Tap another face to switch"
    }

    /// One of the selected person's values. Moving its slider makes them the one picked.
    private func value(_ key: WritableKeyPath<FaceShape, Float>) -> Binding<Float> {
        Binding(get: { looks[selected][keyPath: key] }, set: { looks[selected][keyPath: key] = $0; picked = selected })
    }

    private func twoFingerEvent(_ kind: Int, _ state: UIGestureRecognizer.State, _ centre: CGPoint, _ scale: CGFloat?) {
        if canvasZoom.twoFingers(kind, state, centre, scale, view: videoArea, picture: pictureSize) {
            withAnimation(Motion.movement(.easeOut(duration: 0.2))) { canvasZoom.settle(view: videoArea, picture: pictureSize) }
            zoomEnded()
        } else if canvasZoom.pinching {
            holdTask?.cancel()
            if touch != nil { touch = .moving }
            tap = nil
            compare(false)
        }
    }

    private func compare(_ on: Bool) {
        guard box.comparing != on else { return }
        box.comparing = on
        comparing = on
        refresh()
    }

    /// The lines keep their distance from the face on screen, so a paused frame's are worked out again at the new zoom.
    private func zoomEnded() {
        updateGuides()
        if box.guideView != nil { refresh() }
    }

    private var controls: some View {
        VStack(spacing: panel == .adjust ? Space.m : Space.xs) {   // the rails' buttons have room of their own above
            ModeTabs(items: VideoPanel.allCases, selection: $panel)
            switch panel {
            case .face:
                FacePanel(area: $area, subtabs: $subtabs,
                          value: { value($0.shape) }, edited: { abs(looks[selected][keyPath: $0.shape]) > 0.001 },
                          whichFace: whichFace, canResetAll: !looks[selected].isOff, resetAll: resetFace, editing: { sliding = $0 })
            case .retouch: retouchPanel
            case .adjust: AdjustPanel(adjust: $adjust, tool: $adjustTool, freeCrop: false)
            }
        }
        .padding(.horizontal, Space.l)
        .padding(.top, Space.m)
        .padding(.bottom, Space.s)
        .frame(minHeight: 236, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controlsHeight = $0 }
    }

    /// Smooth and the Retouch effects that hold steady on video: one rail and the Face tool's slider row, like Body.
    private var retouchPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                FaceNavigationRail {
                    HStack(spacing: Space.xs) {
                        ForEach(VideoRetouch.allCases) { r in
                            FaceNavigationButton(title: r.rawValue, icon: r.icon, selected: r == retouch, edited: retouchValue(r).wrappedValue > 0.001, category: true) {
                                retouch = r
                            }
                            .id(r)
                        }
                    }
                }
                .onAppear { proxy.scrollTo(retouch, anchor: .center) }
                .onChange(of: retouch) { _, r in withMovement { proxy.scrollTo(r, anchor: .center) } }
            }
            .sensoryFeedback(.selection, trigger: retouch)
            VStack(alignment: .leading, spacing: Space.xs) {
                FocusedSlider(name: retouch.rawValue, resetLabel: "Reset \(retouch.rawValue)", hint: (whichFace.map { $0 + ". " } ?? "") + "Left: Original. Right: \(retouch.full).",
                              value: retouchValue(retouch),
                              range: 0...1, editing: { sliding = $0 })
                PanelFooter(canResetAll: VideoRetouch.allCases.contains { retouchValue($0).wrappedValue > 0.001 }, resetAll: resetRetouch)
            }
        }
    }

    private func retouchValue(_ r: VideoRetouch) -> Binding<Float> { value(r.value) }

    /// The selected face's Face sliders back to the middle; Smooth and Retouch stay, as in the photo editor.
    private func resetFace() {
        var shape = FaceShape()
        shape.retouch = looks[selected].retouch
        shape.smooth = looks[selected].smooth
        looks[selected] = shape
    }

    private func resetRetouch() {
        for r in VideoRetouch.allCases { retouchValue(r).wrappedValue = 0 }
    }

    private func load() async {
        box.looks = looks
        let asset = AVURLAsset(url: movie.url)
        self.asset = asset
        guard let c = try? await VideoLook.composition(for: asset, box: box) else {
            if !Task.isCancelled { message = "This video can't be opened. Try another video." }
            return
        }
        guard !Task.isCancelled else { return }
        duration = (try? await asset.load(.duration).seconds).flatMap { $0.isFinite ? $0 : nil } ?? 0
        if duration > 0 {
            // The strip's frames come first, as the player can take the video decoder from them; a slow video doesn't wait.
            let count = max(8, Int(videoArea.width / 44))
            stripTask = Task { await strip.load(asset, duration: duration, count: count) }
            let limit = Date().addingTimeInterval(2)
            while !strip.triedOnce, Date() < limit, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
            guard !Task.isCancelled else { return }
        }
        let item = AVPlayerItem(asset: asset)
        item.videoComposition = c
        composition = c
        player.replaceCurrentItem(with: item)
        loop = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { _ in
            guard !box.scrubbing else { return }
            player.seek(to: .zero)
            player.play()
        }
        player.play()
        playing = true
    }

    /// A new composition for a new picture size, swapped into the player where it is.
    private func recompose() async {
        guard let asset, let c = try? await VideoLook.composition(for: asset, box: box) else { return }
        guard !Task.isCancelled else { return }
        composition = c
        canvasZoom.fit()   // the picture has a new shape
        updateGuides()
        player.currentItem?.videoComposition = c
        refresh()
    }

    private func togglePlay() {
        if player.rate == 0 { player.play() } else { player.pause() }   // the player's own state: iOS can pause it too
        playing = player.rate != 0
    }

    /// Draws the paused frame again with the new look (a playing video picks it up on the next frame).
    private func refresh() {
        guard player.rate == 0, let item = player.currentItem else { return }   // the player's own state: iOS can pause it too
        VideoLook.redraw(item)
    }

    /// The lines show with the Face and Retouch controls. Faces are only looked for when they or an effect need them.
    private func updateGuides() {
        let z = canvasZoom.zoom
        let wanted = panel != .adjust && videoArea.width > 0 ? CGSize(width: videoArea.width * z, height: videoArea.height * z) : nil
        guard box.guideView != wanted else { return }
        let first = box.guideView == nil && wanted != nil
        box.guideView = wanted
        if first { refresh() }   // a paused frame needs its faces found
    }

    private func save() async {
        guard saving == nil, composition != nil else { return }
        player.pause(); playing = false
        saving = 0
        UIApplication.shared.isIdleTimerDisabled = true   // a phone that locks itself stops the save
        defer {
            saving = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
        // Export owns a snapshot: comparison gestures and later preview frames must not change the saved movie.
        let exportBox = LookBox(looks: looks, roster: box.roster, adjust: adjust, autoTone: box.autoTone)
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            message = "Yumiro can't add to Photos. You can allow it in Settings › Yumiro."; return
        }
        let asset = AVURLAsset(url: movie.url)
        guard let export = try? await VideoLook.export(asset, box: exportBox) else {
            message = "This video can't be saved. Tap Save to try again."; return
        }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("Yumiro-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: out) }   // Photos moves it on success; failures must release it too
        let progress = Task {
            for await state in export.states(updateInterval: 0.2) {
                if case .exporting(let p) = state {
                    await MainActor.run { if !Task.isCancelled { saving = p.fractionCompleted } }
                }
            }
        }
        do {
            try await export.export(to: out, as: .mov)
        } catch {
            progress.cancel()
            message = "The video couldn't be saved. Tap Save to try again. (\(error.localizedDescription))"
            return
        }
        progress.cancel()
        do {
            let taken = try? await asset.load(.creationDate)?.load(.dateValue)
            try await PHPhotoLibrary.shared().performChanges {
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = true
                let copy = PHAssetCreationRequest.forAsset()
                copy.addResource(with: .video, fileURL: out, options: options)
                copy.creationDate = taken   // beside the original in the library; nil is now
            }
            message = "Saved to Photos"
        } catch {
            message = "The video couldn't be saved. Tap Save to try again. (\(error.localizedDescription))"
        }
    }
}

/// What one finger on the video is doing.
private enum VideoTouch { case waiting, comparing, moving }

/// The video editor's tabs.
private enum VideoPanel: String, CaseIterable {
    case face = "Face", retouch = "Retouch", adjust = "Adjust"
}

/// The sliders on the video editor's Retouch tab.
private enum VideoRetouch: String, CaseIterable, Identifiable {
    case smooth = "Smooth", teeth = "Whiten teeth", eyes = "Brighten eyes", tone = "Even tone"
    var id: String { rawValue }

    /// The value it changes on the selected face.
    var value: WritableKeyPath<FaceShape, Float> {
        switch self {
        case .smooth: return \.smooth
        case .teeth: return \.retouch.teeth
        case .eyes: return \.retouch.eyes
        case .tone: return \.retouch.tone
        }
    }

    /// Its drawn icon, the same one the photo editor uses.
    var icon: String {
        switch self {
        case .smooth: return "smooth"
        case .teeth: return "part.teeth"
        case .eyes: return "part.brighten"
        case .tone: return "part.skin"
        }
    }

    /// What the slider's right end does; its left end is the original.
    var full: String {
        switch self {
        case .smooth: return "Smoother"
        case .teeth: return "Whiter"
        case .eyes: return "Brighter"
        case .tone: return "More even"
        }
    }
}

/// The video as a row of small frames with a marker where it is. Dragging or tapping goes to that moment.
private struct FrameStrip: View {
    let frames: StripFrames
    let player: AVPlayer
    let duration: Double
    let scrubTime: Double?
    var scrub: (Double) -> Void
    var end: () -> Void
    @State private var width: CGFloat = 0
    @GestureState private var dragging = false
    private let height: CGFloat = 44, marker: CGFloat = 4

    private var last: Double { max(0, duration - 0.05) }   // the very end has no frame to show

    var body: some View {
        HStack(spacing: 0) {
            ForEach(frames.images.indices, id: \.self) { i in
                Color(.secondarySystemBackground)
                    .overlay { if let f = frames.image(at: i) { Image(decorative: f, scale: 1).resizable().scaledToFill() } }
                    .clipped()
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            TimelineView(.animation) { _ in
                let now = scrubTime ?? player.currentTime().seconds
                let at = now.isFinite ? min(1, max(0, now / max(last, 0.001))) : 0
                Capsule().fill(Color.accentColor)
                    .overlay(Capsule().stroke(.white, lineWidth: 1.5))
                    .frame(width: marker, height: height + 4)
                    .position(x: marker / 2 + at * max(0, width - marker), y: height / 2)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .updating($dragging) { _, d, _ in d = true }
            .onChanged { scrub(time(at: $0.location.x)) }
            .onEnded { _ in end() })
        .onChange(of: dragging) { _, on in if !on { end() } }   // also when iOS cuts the drag short
        .accessibilityElement()
        .accessibilityLabel("Video position")
        .accessibilityValue("\(Self.clock(scrubTime ?? player.currentTime().seconds)) of \(Self.clock(duration))")
        .accessibilityAdjustableAction { direction in
            let step = max(0.5, duration / 20)
            scrub(min(last, max(0, player.currentTime().seconds + (direction == .increment ? step : -step))))
            end()
        }
    }

    private func time(at x: CGFloat) -> Double {
        last * min(1, max(0, Double((x - marker / 2) / max(1, width - marker))))
    }

    /// 0:04, or 1:02:03 for an hour and more.
    static func clock(_ seconds: Double) -> String {
        let s = seconds.isFinite ? max(0, Int(seconds)) : 0
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// The photo editor's face lines over the video, in step with the frame on screen: the face the sliders change has the
/// selected colour and the others are white.
private struct VideoFaceGuides: View, Animatable {
    let player: AVPlayer
    let box: LookBox
    let selected: Int
    var zoom: CGFloat
    var pan: CGSize

    /// So the lines glide with the video when it's fitted again or springs back.
    var animatableData: AnimatablePair<CGFloat, CGSize.AnimatableData> {
        get { AnimatablePair(zoom, pan.animatableData) }
        set { zoom = newValue.first; pan.animatableData = newValue.second }
    }

    var body: some View {
        TimelineView(.animation) { tick in
            Canvas { ctx, area in
                _ = tick.date   // drawn again on every screen refresh
                guard let lines = box.lines(at: player.currentTime().seconds), lines.size.width > 0 else { return }
                let s = min(area.width / lines.size.width, area.height / lines.size.height)
                let fw = lines.size.width * s, fh = lines.size.height * s
                // Placed where the zoomed video is, rather than scaled with it, so the lines stay sharp and the same width.
                for mine in [false, true] {   // the selected face's on top
                    let curves = lines.faces.filter { ($0.id == selected) == mine }.flatMap(\.curves)
                    ctx.stroke(FaceGuides.path(curves, area.width / 2 - fw * zoom / 2 + pan.width,
                                               area.height / 2 - fh * zoom / 2 + pan.height, fw * zoom, fh * zoom),
                               with: .color(mine ? .faceGuide : .white), style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
                }
            }
        }
    }
}

/// Shows an AVPlayer's video fitted to the screen.
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> LayerView {
        let v = LayerView()
        v.backgroundColor = .secondarySystemBackground
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        return v
    }

    func updateUIView(_ v: LayerView, context: Context) {}
}
