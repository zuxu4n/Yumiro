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
                .overlay(alignment: .bottomLeading) { playButton.padding(Space.m) }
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
        let item = AVPlayerItem(asset: asset)
        item.videoComposition = c
        composition = c
        player.replaceCurrentItem(with: item)
        loop = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { _ in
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
