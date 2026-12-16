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

/// Plays a video with the look drawn on it, with the camera's sliders, and saves a new copy (with its sound) to Photos.
struct VideoEditView: View {
    let movie: PickedMovie
    var close: () -> Void
    @State private var look = LiveLook()   // every effect starts at none, as on the camera
    @State private var control = LookControl.all[0]
    @State private var adjust = Adjustments()
    @State private var adjustTool: AdjustTool = .brightness
    @State private var panel = "Face"      // which controls show: Face or Adjust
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
    @State private var videoArea = CGSize.zero
    @State private var controlsHeight: CGFloat = 236
    @State private var screenHeight: CGFloat = 800
    private var maxControlsHeight: CGFloat { max(236, screenHeight * 0.45) }

    var body: some View {
        VStack(spacing: 0) {
            topBar.dynamicTypeSize(.large)
            PlayerLayerView(player: player)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { _ in if !box.comparing { box.comparing = true; comparing = true; refresh() } }
                    .onEnded { _ in box.comparing = false; comparing = false; refresh() })
                .onGeometryChange(for: CGSize.self) { $0.size } action: { videoArea = $0; updateGuides() }
                .overlay {
                    if panel == "Face" {
                        VideoFaceGuides(player: player, box: box)
                            .opacity(sliding || comparing ? 0.3 : 1)   // dim, don't hide, while adjusting, as on photos
                            .animation(.easeInOut(duration: sliding ? 0.15 : 0.35), value: sliding || comparing)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .bottomTrailing) { timeLabel.padding(Space.s) }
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
                Toast(text: message, icon: message == "Saved to Photos" ? "checkmark.circle.fill" : nil)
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
        .onDisappear {
            compositionTask?.cancel()
            stripTask?.cancel()
            player.pause()
            if let loop { NotificationCenter.default.removeObserver(loop) }
            try? FileManager.default.removeItem(at: movie.url)   // our own temporary copy
        }
        .onChange(of: look) { _, new in box.look = new; refresh() }
        .onChange(of: panel) { sliding = false; updateGuides() }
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
            StudioIconButton(icon: "xmark", label: "Close video") { close() }
                .disabled(saving != nil)
            Spacer()
            Text("Hold the video to compare").font(.footnote).foregroundStyle(Color.textSecondary)
            Spacer()
            Button("Save") { Task { await save() } }
                .buttonStyle(.borderedProminent)
                .disabled(saving != nil || composition == nil)
                .accessibilityHint("Saves a copy to Photos")
        }
        .padding(.leading, Space.s).padding(.trailing, Space.l)
        .frame(height: 52)
    }

    private var playButton: some View {
        StudioIconButton(icon: playing ? "pause.fill" : "play.fill", label: playing ? "Pause" : "Play", onPhoto: true) { togglePlay() }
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

    private var controls: some View {
        VStack(spacing: Space.m) {
            ModeTabs(items: ["Face", "Adjust"], selection: $panel, title: { $0 })
                .padding(.horizontal, Space.l)
            if panel == "Adjust" {
                AdjustPanel(adjust: $adjust, tool: $adjustTool, freeCrop: false)
                    .padding(.horizontal, Space.l)
            } else {
                LookControls(look: $look, control: $control) { sliding = $0 }
                Spacer(minLength: 0)
            }
        }
        .padding(.top, Space.m)
        .padding(.bottom, Space.s)
        .frame(minHeight: 236, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controlsHeight = $0 }

    }

    private func load() async {
        box.look = look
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
        player.currentItem?.videoComposition = c
        refresh()
    }

    private func togglePlay() {
        if playing { player.pause() } else { player.play() }
        playing.toggle()
    }

    /// Draws the paused frame again with the new look (a playing video picks it up on the next frame).
    private func refresh() {
        guard player.rate == 0, let item = player.currentItem else { return }   // the player's own state: iOS can pause it too
        VideoLook.redraw(item)
    }

    /// The lines show with the Face controls. Faces are only looked for when they or an effect need them.
    private func updateGuides() {
        let wanted = panel == "Face" && videoArea.width > 0 ? videoArea : nil
        guard box.guideView != wanted else { return }
        let first = box.guideView == nil && wanted != nil
        box.guideView = wanted
        if first { refresh() }   // a paused frame needs its faces found
    }

    private func save() async {
        guard saving == nil, composition != nil else { return }
        player.pause(); playing = false
        saving = 0
        defer { saving = nil }
        // Export owns a snapshot: comparison gestures and later preview frames must not change the saved movie.
        let exportBox = LookBox(look: look, adjust: adjust)
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            message = "Yumiro can't add to Photos. You can allow it in Settings › Yumiro."; return
        }
        let asset = AVURLAsset(url: movie.url)
        guard let composition = try? await VideoLook.composition(for: asset, box: exportBox) else {
            message = "This video can't be saved. Tap Save to try again."; return
        }
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHEVCHighestQuality) else {
            message = "This video can't be saved. Tap Save to try again."; return
        }
        export.videoComposition = composition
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
            try await PHPhotoLibrary.shared().performChanges {
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = true
                PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: out, options: options)
            }
            message = "Saved to Photos"
        } catch {
            message = "The video couldn't be saved. Tap Save to try again. (\(error.localizedDescription))"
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

/// The photo editor's face lines over the video, in step with the frame on screen. The sliders change every face here,
/// so every face has the selected colour.
private struct VideoFaceGuides: View {
    let player: AVPlayer
    let box: LookBox

    var body: some View {
        TimelineView(.animation) { tick in
            Canvas { ctx, area in
                _ = tick.date   // drawn again on every screen refresh
                guard let lines = box.lines(at: player.currentTime().seconds), lines.size.width > 0 else { return }
                let s = min(area.width / lines.size.width, area.height / lines.size.height)
                let fw = lines.size.width * s, fh = lines.size.height * s
                ctx.stroke(FaceGuides.path(lines.curves, (area.width - fw) / 2, (area.height - fh) / 2, fw, fh),
                           with: .color(.faceGuide), style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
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
