import SwiftUI
import UIKit

/// How far a picture is zoomed in its canvas and where it has been moved to, the same in the photo and video editors:
/// two fingers pinch and move it together, and one finger drags it while it's zoomed. The picture is fitted to the
/// canvas, scaled about the canvas's centre by `zoom`, then moved by `pan`.
struct CanvasZoom {
    static let most: CGFloat = 8

    private(set) var zoom: CGFloat = 1       // 1 = the whole picture fits
    private(set) var pan: CGSize = .zero     // in points
    private var pinchStart: (zoom: CGFloat, pan: CGSize)?
    private var pinchCentre: CGPoint?        // the fingers' middle point when the current two-finger move began
    private var pinchScale: (now: CGFloat, base: CGFloat) = (1, 1)   // the pinch's scale, and its value at that start
    private var underWay: Set<Int> = []      // which of the pinch (0) and the two-finger pan (1) are under way
    private var dragStart: CGSize?           // pan when a one-finger drag began

    var zoomed: Bool { zoom > 1.01 }
    var pinching: Bool { pinchStart != nil }

    /// The whole picture again.
    mutating func fit() { zoom = 1; pan = .zero }

    /// One event of the pinch (`kind` 0, with its scale) or the two-finger pan (1). The point of the picture that was
    /// under the fingers' middle when they came down stays under it, at the pinch's zoom. Either recognizer starting
    /// again (a finger lifted and came back) starts from where the picture is now, so nothing jumps.
    /// True when the last finger has lifted: the picture should then `settle`.
    mutating func twoFingers(_ kind: Int, _ state: UIGestureRecognizer.State, _ centre: CGPoint, _ scale: CGFloat?,
                             view: CGSize, picture: CGSize) -> Bool {
        switch state {
        case .began, .changed:
            underWay.insert(kind)
            if state == .began, scale != nil { pinchScale = (1, 1) }
            if let scale { pinchScale.now = scale }
            if state == .began || pinchCentre == nil || pinchStart == nil {
                pinchStart = (zoom, pan)
                pinchCentre = centre
                pinchScale.base = pinchScale.now
            }
            guard let start = pinchStart, let c0 = pinchCentre else { return false }
            let z = min(Self.most, max(1, start.zoom * pinchScale.now / max(0.01, pinchScale.base)))
            let k = z / start.zoom
            let a = CGPoint(x: c0.x - view.width / 2, y: c0.y - view.height / 2)
            let c = CGPoint(x: centre.x - view.width / 2, y: centre.y - view.height / 2)
            zoom = z
            // Past the picture's edges (always, at the fitted size) it follows the fingers a third as far, then springs
            // back when they lift, so the move is visible but the picture can't be lost off screen.
            let want = CGSize(width: c.x - (a.x - start.pan.width) * k, height: c.y - (a.y - start.pan.height) * k)
            let fit = clamped(want, view: view, picture: picture)
            pan = CGSize(width: fit.width + (want.width - fit.width) / 3, height: fit.height + (want.height - fit.height) / 3)
            return false
        default:
            underWay.remove(kind)
            pinchCentre = nil   // the other one, if still going, starts again from here
            guard underWay.isEmpty else { return false }
            pinchStart = nil
            dragStart = nil
            return true
        }
    }

    /// Back inside the picture's edges, and to the whole picture when it's hardly zoomed.
    mutating func settle(view: CGSize, picture: CGSize) {
        if zoom < 1.05 { fit() } else { pan = clamped(pan, view: view, picture: picture) }
    }

    /// A one-finger drag, `translation` from where it began. Only a zoomed picture moves.
    mutating func drag(by translation: CGSize, view: CGSize, picture: CGSize) {
        guard zoomed, !pinching else { dragStart = nil; return }
        // Starts from where the picture is now, so lifting one finger after a pinch doesn't jump.
        let start = dragStart ?? CGSize(width: pan.width - translation.width, height: pan.height - translation.height)
        dragStart = start
        pan = clamped(CGSize(width: start.width + translation.width, height: start.height + translation.height), view: view, picture: picture)
    }

    mutating func endDrag() { dragStart = nil }

    /// The part of the picture under a point of the canvas, from 0 to 1 across and down it.
    func place(_ p: CGPoint, view: CGSize, picture: CGSize) -> CGPoint {
        let f = Self.fitted(picture, in: view)
        return CGPoint(x: 0.5 + (p.x - view.width / 2 - pan.width) / max(1, f.width * zoom),
                       y: 0.5 + (p.y - view.height / 2 - pan.height) / max(1, f.height * zoom))
    }

    /// The size of `picture` fitted to `view`.
    static func fitted(_ picture: CGSize, in view: CGSize) -> CGSize {
        guard picture.width > 0, picture.height > 0 else { return view }
        let s = min(view.width / picture.width, view.height / picture.height)
        return CGSize(width: picture.width * s, height: picture.height * s)
    }

    /// Stops the zoomed picture being dragged past its edges (a dimension smaller than the canvas stays centred).
    private func clamped(_ p: CGSize, view: CGSize, picture: CGSize) -> CGSize {
        let f = Self.fitted(picture, in: view)
        let mx = max(0, (f.width * zoom - view.width) / 2), my = max(0, (f.height * zoom - view.height) / 2)
        return CGSize(width: min(mx, max(-mx, p.width)), height: min(my, max(-my, p.height)))
    }
}

/// How far the picture is zoomed; a tap shows all of it again. Only there while it's zoomed.
struct FitZoomButton: View {
    let zoom: CGFloat
    let picture: String   // "photo" or "video"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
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
            .background(CanvasControlBackground())
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Zoom \(String(format: "%.1f", zoom)) times. Fit the \(picture)")
        .transition(.opacity)
    }
}

/// A shared material surface for the controls over a picture and the photo editor's Original badge.
struct CanvasControlBackground: View {
    var active = false

    var body: some View {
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
}
