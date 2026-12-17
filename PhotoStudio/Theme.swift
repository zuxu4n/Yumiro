import SwiftUI
import UIKit

// Plain building blocks on top of the system's own controls, colours and fonts. No look of its own: this is a
// starting point to design from.

extension Color {
    /// The face guides and the Turn oval: cyan, so they read on any skin tone.
    static let faceGuide = Color(red: 0.2, green: 0.85, blue: 0.95)

    /// Secondary text (helpers, unselected labels, captions). In light mode the system's secondary label renders
    /// #8A8A8E, 3.4:1 on white, under the 4.5:1 small text needs, so light mode uses the approved mockups' #696971
    /// (about 4.9:1). Dark mode and Increase Contrast keep the system colour, which passes there.
    static let textSecondary = Color(UIColor { t in
        t.userInterfaceStyle == .dark || t.accessibilityContrast == .high
            ? .secondaryLabel : UIColor(red: 0x69 / 255, green: 0x69 / 255, blue: 0x71 / 255, alpha: 1)
    })

    /// The app icon's periwinkle, #ADBFFC, the same in light and dark: filled buttons, the filled part of a slider and
    /// the tick on a picked swatch. What sits on it is `onBrand`; white would be 1.8:1.
    static let brand = Color(red: 0xAD / 255, green: 0xBF / 255, blue: 0xFC / 255)

    /// The near-black of the icon's Y, about 10:1 on `brand`.
    static let onBrand = Color(red: 0x11 / 255, green: 0x11 / 255, blue: 0x0F / 255)

    /// The soft backing of whatever is picked or edited: the icon's colour let through.
    static let brandSoft = Color(UIColor { t in
        UIColor(red: 0xAD / 255, green: 0xBF / 255, blue: 0xFC / 255, alpha: t.userInterfaceStyle == .dark ? 0.2 : 0.3)
    })

    /// Accent-coloured text (selected labels, edited values), and the AccentColor asset the system's controls use. The
    /// icon's colour is 1.8:1 on white, so light mode has a deeper shade of the same hue, #4F61B3 (5.7:1 on
    /// white, 4.8:1 on `brandSoft`); dark mode has the icon's colour itself.
    static let accentText = Color.accentColor
}

/// Movement (scrolling a rail to its pick, zooming back to fit, panels sliding) is left out when Reduce Motion is on;
/// fades stay, since they don't move anything.
enum Motion {
    static var movement: Animation? { UIAccessibility.isReduceMotionEnabled ? nil : .default }
    static func movement(_ animation: Animation) -> Animation? { UIAccessibility.isReduceMotionEnabled ? nil : animation }
}

/// `withAnimation` for changes that move things, skipped under Reduce Motion.
func withMovement<R>(_ body: () throws -> R) rethrows -> R { try withAnimation(Motion.movement, body) }

enum Space {
    static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16, xl: CGFloat = 24, xxl: CGFloat = 32
}

// MARK: Buttons

/// The system's filled button in the icon's colours.
private struct BrandButton: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .buttonStyle(.borderedProminent)
            .tint(Color.brand)
            .foregroundStyle(isEnabled ? Color.onBrand : Color(.tertiaryLabel))
    }
}

extension View {
    func brandButton() -> some View { modifier(BrandButton()) }
}

/// An icon button with a 44 point target. `onPhoto` puts it on a small round backing so it reads over a picture.
struct StudioIconButton: View {
    let icon: String
    let label: String
    var onPhoto = false
    var action: () -> Void

    var body: some View {
        if onPhoto {
            Button(action: action) {
                StudioIcon(icon, size: 22).foregroundStyle(Color.primary)
                    .frame(width: 44, height: 44)
                    .background(.regularMaterial, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
        } else {
            Button(action: action) { StudioIcon(icon, size: 22).frame(width: 44, height: 44) }
                .accessibilityLabel(label)
        }
    }
}

// MARK: Panel parts

/// A tool's modes (Remove's Spot / People / Brush / Erase and the like), as a segmented control.
struct ModeTabs<Value: Hashable>: View {
    let items: [Value]
    @Binding var selection: Value
    var title: (Value) -> String

    var body: some View {
        Picker("Mode", selection: $selection) {
            ForEach(items, id: \.self) { Text(title($0)).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .sensoryFeedback(.selection, trigger: selection)
    }
}

extension ModeTabs where Value: RawRepresentable, Value.RawValue == String {
    init(items: [Value], selection: Binding<Value>) {
        self.init(items: items, selection: selection, title: { $0.rawValue })
    }
}

/// An icon by what it stands for: Apple's symbol where there is one, else a drawing made to sit beside them
/// (tools/icons/icons.py). The ones the Adjust tool shows are all drawn, most over a soft tint, which is deeper on the one
/// that's picked.
struct StudioIcon: View {
    static let apple: [String: String] = [
        "enhance": "wand.and.rays", "adjust": "slider.horizontal.3", "smooth": "drop", "retouch": "bandage",
        "body": "figure.arms.open", "warp": "hand.draw", "remove": "eraser",
        "background": "person.crop.rectangle",
        "part.eyes": "eye", "part.mouth": "mouth", "part.eyebrows": "eyebrow", "part.brighten": "eye",
        "close": "xmark", "undo": "arrow.uturn.backward", "redo": "arrow.uturn.forward", "save": "square.and.arrow.down",
        "compare": "square.split.2x1", "fit": "arrow.down.right.and.arrow.up.left", "done.small": "checkmark",
        "done.round": "checkmark.circle.fill", "none": "nosign", "info": "info.circle", "lock": "lock", "heart": "heart",
        "photo": "photo", "video": "play.rectangle", "camera": "camera", "switch": "arrow.triangle.2.circlepath",
        "play": "play.fill", "pause": "pause.fill",
    ]

    /// The icons with a tint: ADJUST in icons.py.
    static let tinted: Set = ["crop", "rotate", "auto", "filters", "brightness", "contrast", "saturation", "warmth",
                              "turn.left", "turn.right", "flip.across", "flip.updown", "crop.free"]

    let name: String
    var size: CGFloat
    var selected: Bool

    init(_ name: String, size: CGFloat = 24, selected: Bool = false) {
        self.name = name
        self.size = size
        self.selected = selected
    }

    var body: some View {
        ZStack {
            if let symbol = Self.apple[name] {
                Image(systemName: symbol)
                    .font(.system(size: size * symbolScale, weight: name == "done.small" ? .bold : .regular))
                    .symbolRenderingMode(.monochrome)
                    .accessibilityHidden(true)   // a symbol brings its own words; what's around it says what it does
            } else {
                if Self.tinted.contains(name) { Image(decorative: "icon.\(name).tint").resizable().opacity(selected ? 0.36 : 0.18) }
                Image(decorative: "icon.\(name).line").resizable()
            }
        }
        .frame(width: size, height: size)
        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - size * 0.2 }   // sits beside words as a symbol does
    }

    /// The font size that makes a symbol as big as a drawing. The eye is much wider than the rest.
    private var symbolScale: CGFloat {
        switch name {
        case "done.small": 1
        case "part.eyes", "part.brighten": 0.73
        default: 0.8
        }
    }

    /// Only the line, for a `Label` the system draws itself (the large view of a held button).
    static func line(_ name: String) -> Image {
        if let symbol = apple[name] { Image(systemName: symbol) } else { Image(decorative: "icon.\(name).line") }
    }
}

/// Words with an icon, which grows with the text.
struct StudioLabel: View {
    let title: String
    let icon: String
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 20

    init(_ title: String, icon: String) {
        self.title = title
        self.icon = icon
    }

    var body: some View { Label { Text(title) } icon: { StudioIcon(icon, size: size) } }

    /// The large view of a held button, which the system draws itself.
    static func held(_ title: String, icon: String) -> some View { Label { Text(title) } icon: { StudioIcon.line(icon) } }
}

/// A small choice button (the Face subtabs, the camera's effects). The picked one is filled; `dot` marks a change.
struct Chip: View {
    let title: String
    let on: Bool
    var dot = false
    var action: () -> Void

    var body: some View {
        Group {
            if on {
                Button(action: action) { label }.brandButton()
            } else {
                Button(action: action) { label }.buttonStyle(.bordered)
            }
        }
        .controlSize(.small)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityValue(dot ? "changed" : "")
    }

    private var label: some View {
        Text(dot ? "\(title) •" : title).lineLimit(1).fixedSize()
    }
}

/// A small text button on the panel (Reset face, Clear, Add shadow); the prominent one (Remove) is filled.
struct PanelTextButton: View {
    let title: String
    var icon: String?
    var prominent = false
    var action: () -> Void

    var body: some View {
        Group {
            if prominent {
                Button(action: action) { label }.brandButton()
            } else {
                Button(action: action) { label }.buttonStyle(.bordered)
            }
        }
        .controlSize(.small)
    }

    @ViewBuilder private var label: some View {
        if let icon { StudioLabel(title, icon: icon) } else { Text(title) }
    }
}

/// The reset arrow beside a value.
struct ResetButton: View {
    let label: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            StudioIcon("reset", size: 20).frame(width: 36, height: 32)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
    }
}

/// One line of help under a tool's controls.
struct HintText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Color.textSecondary)
            .fixedSize(horizontal: false, vertical: true)   // wraps as far as it needs; never cut off
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Feedback

/// A short message over the content that fades away (Saved to Photos, hints after an action).
struct Toast: View {
    let text: String
    var icon: String?

    var body: some View {
        Group {
            if let icon { StudioLabel(text, icon: icon) } else { Text(text) }
        }
        .font(.subheadline)
        .lineLimit(2)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 24)
        .transition(.opacity)
    }
}

extension View {
    /// Shows `message` as a toast for a few seconds whenever `id` changes (the same message can show again).
    func toast(_ message: String?, id: Int, icon: @escaping (String) -> String? = { _ in nil }) -> some View {
        modifier(ToastModifier(message: message, id: id, icon: icon))
    }
}

private struct ToastModifier: ViewModifier {
    let message: String?
    let id: Int
    let icon: (String) -> String?
    @State private var shown: String?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let shown {
                    Toast(text: shown, icon: icon(shown)).padding(.top, 12).allowsHitTesting(false)
                }
            }
            .task(id: id) {   // also as the view appears, for a message from opening the photo
                guard let message, !message.isEmpty else { shown = nil; return }
                withAnimation { shown = message }
                try? await Task.sleep(for: .seconds(2.6))
                withAnimation { shown = nil }
            }
    }
}

/// Shows `content` only for work that takes longer than a moment, so quick steps (an undo, a small heal) don't
/// flash a spinner. A change of text while it shows updates it in place.
struct DelayedPresence<Content: View>: View {
    let value: String?
    var delay: Duration = .milliseconds(300)
    @ViewBuilder var content: (String) -> Content
    @State private var shown: String?

    var body: some View {
        ZStack {
            if let shown { content(shown) }
        }
        .animation(.default, value: shown)
        .task(id: value) {
            guard let value else { shown = nil; return }
            if shown != nil { shown = value; return }
            try? await Task.sleep(for: delay)
            if !Task.isCancelled { shown = value }
        }
    }
}

/// Work under way: a spinner and what it's doing.
struct BusyBadge: View {
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(text).font(.subheadline)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .transition(.opacity)
    }
}
