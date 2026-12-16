import SwiftUI

/// The Face tool's controls, shared by the photo and video editors: a rail of face parts, a rail of the picked part's
/// sliders, then that slider with its value and reset, and the footer.
struct FacePanel<PositionRow: View>: View {
    @Binding var area: FaceArea
    @Binding var subtabs: [FaceArea: String]         // the option picked in each part
    var offers: (FaceFeature) -> Bool = { _ in true }
    let value: (FaceFeature) -> Binding<Float>
    let edited: (FaceFeature) -> Bool
    var busy = false
    var unavailable: (FaceFeature) -> String? = { _ in nil }   // why this slider can't be used now
    var whichFace: String?                           // which of several faces the sliders change
    let canResetAll: Bool
    let resetAll: () -> Void
    let editing: (Bool) -> Void                      // brackets every change
    @ViewBuilder var positionRow: () -> PositionRow  // Position has an oval on the picture instead of a slider

    private func options(_ a: FaceArea) -> [String] { a.subtabs.filter { a.feature($0).map(offers) ?? false } }
    private var subtab: String { subtabs[area] ?? options(area)[0] }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            areaRail
            optionRail
            if let f = area.feature(subtab) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    if f == .position { positionRow() } else { slider(f) }
                    footer(f)
                }
            }
        }
    }

    /// Stacked rails keep selection separate from edits on the selected face.
    private var areaRail: some View {
        ScrollViewReader { proxy in
            FaceNavigationRail {
                HStack(spacing: Space.xs) {
                    ForEach(FaceArea.allCases) { a in
                        FaceNavigationButton(title: a.rawValue, selected: a == area,
                                             edited: options(a).contains { a.feature($0).map(edited) ?? false }, category: true) {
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

    /// Reopening a part reveals its remembered option, including options beyond the visible edge.
    private var optionRail: some View {
        ScrollViewReader { proxy in
            FaceNavigationRail {
                HStack(spacing: Space.xs) {
                    ForEach(options(area), id: \.self) { sub in
                        FaceNavigationButton(title: sub, selected: sub == subtab,
                                             edited: area.feature(sub).map(edited) ?? false, category: false) {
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

    private func slider(_ f: FaceFeature) -> some View {
        let words = f.directions
        let range = f.range.lowerBound == 0
            ? "Left: \(words.negative). Zero is neutral. Right: \(words.positive)."
            : "Negative: \(words.negative). Zero is neutral. Positive: \(words.positive)."
        return FocusedSlider(name: "\(area.rawValue), \(f.title)", resetLabel: "Reset \(area.rawValue) \(f.title)",
                             hint: f.explanation + " " + range, value: value(f), range: f.range,
                             unavailable: busy || unavailable(f) != nil, editing: editing)
    }

    private func footer(_ f: FaceFeature) -> some View {
        PanelFooter(canResetAll: canResetAll && !busy, resetAll: resetAll) {
            if busy {
                HintText("Available when processing finishes")
            } else if let why = unavailable(f) {
                HintText(why)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    if f == .position { HintText(f.hint) } else { EndpointWords(f.directions) }
                    if let whichFace {
                        Text(whichFace)
                            .font(.caption2).foregroundStyle(Color.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

extension FacePanel where PositionRow == EmptyView {
    /// Without Position, for a picture that has no oval to drag.
    init(area: Binding<FaceArea>, subtabs: Binding<[FaceArea: String]>, value: @escaping (FaceFeature) -> Binding<Float>,
         edited: @escaping (FaceFeature) -> Bool, whichFace: String?, canResetAll: Bool, resetAll: @escaping () -> Void, editing: @escaping (Bool) -> Void) {
        self.init(area: area, subtabs: subtabs, offers: { $0 != .position }, value: value, edited: edited, whichFace: whichFace,
                  canResetAll: canResetAll, resetAll: resetAll, editing: editing, positionRow: { EmptyView() })
    }
}

// MARK: Parts, also used by Retouch, Body, Warp and Heal

/// Shared geometry for the approved Face, Warp and Spot controls. Reset targets use the top bar's 44 pt size.
enum FaceControlLayout {
    static let rowHeight: CGFloat = 44
    static let valueWidth: CGFloat = 44
    static let valueHeight: CGFloat = 32
    static let valueRadius: CGFloat = 10
    static let footerHeight: CGFloat = 28
    static let accessoryWidth: CGFloat = valueWidth + rowHeight + 2 * Space.s
}

/// One slider with its value beside it and a reset: the approved Nose layout. The rail above supplies the visible name.
struct FocusedSlider: View {
    let name: String
    let resetLabel: String
    let hint: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    var unavailable = false
    let editing: (Bool) -> Void

    private var oneWay: Bool { range.lowerBound == 0 }

    var body: some View {
        let edited = abs(value) > 0.001
        let label = oneWay ? String(Int((value * 100).rounded())) : ValueSlider.label(value)
        HStack(spacing: Space.s) {
            ValueSlider(value: $value, range: range, reset: 0, editing: editing, showsValue: false)
                .overlay(alignment: oneWay ? .bottomLeading : .bottom) {
                    Capsule().fill(unavailable ? Color(.tertiaryLabel) : Color.secondary)
                        .frame(width: 1.5, height: 9).padding(.bottom, 1)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                .disabled(unavailable)
                .accessibilityLabel(name)
                .accessibilityValue(label + (edited ? "" : ", neutral"))
                .accessibilityHint(hint)
            AdjustmentValueBadge(label: label, edited: edited, unavailable: unavailable)
            AdjustmentResetControl(label: resetLabel, disabled: abs(value) < 0.001 || unavailable) {
                editing(true)
                value = 0
                editing(false)
            }
        }
        .frame(minHeight: FaceControlLayout.rowHeight)
    }
}

/// What each end of a slider does, under its ends.
struct EndpointWords: View {
    let words: (negative: String, positive: String)
    init(_ words: (negative: String, positive: String)) { self.words = words }

    var body: some View {
        HStack(alignment: .top, spacing: Space.xs) {
            Text(words.negative)
            Spacer(minLength: Space.xs)
            Text(words.positive).multilineTextAlignment(.trailing)
        }
        .font(.footnote).foregroundStyle(Color.textSecondary)
        .accessibilityHidden(true)   // the slider's hint says it
    }
}

/// A panel's last row: guidance beside Reset all.
struct PanelFooter<Guidance: View>: View {
    let canResetAll: Bool
    let resetAll: () -> Void
    @ViewBuilder var guidance: () -> Guidance
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        FooterStack {
            Group { guidance() }
                .frame(maxWidth: .infinity, alignment: .leading)
            PanelTextButton(title: "Reset all", action: resetAll)
                .disabled(!canResetAll)
                .frame(width: dynamicTypeSize.isAccessibilitySize ? nil : FaceControlLayout.accessoryWidth, alignment: .trailing)
        }
        .frame(minHeight: FaceControlLayout.footerHeight)
    }
}

/// Footers (guidance beside Reset all) stack at the accessibility text sizes, where they can't share a row.
struct FooterStack<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xs))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 0))
        layout { content() }
    }
}

struct AdjustmentValueBadge: View {
    let label: String
    let edited: Bool
    let unavailable: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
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
}

struct AdjustmentResetControl: View {
    let label: String
    let disabled: Bool
    var hint = "Returns only this adjustment to zero"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.counterclockwise")
        }
        .buttonStyle(PhotoEditorTopBarButtonStyle())
        .disabled(disabled)
        .accessibilityLabel(label)
        .accessibilityHint(hint)
    }
}

/// The editors' icon buttons: 44-point targets with system light and dark colours.
struct PhotoEditorTopBarButtonStyle: ButtonStyle {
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

struct FaceNavigationButton: View {
    let title: String
    let selected: Bool
    let edited: Bool
    let category: Bool
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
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
}

struct FaceNavigationButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
    }
}

/// Edge fades describe actual horizontal overflow without intercepting navigation touches.
struct FaceNavigationRail<Content: View>: View {
    private struct Edges: Equatable {
        var leading = false
        var trailing = false
    }

    @State private var edges = Edges()
    private let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) { content }
            .onScrollGeometryChange(for: Edges.self) { geometry in
                Edges(leading: geometry.visibleRect.minX > 1,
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

// MARK: What the Face tool has

/// The Face tab's main tabs and their subtabs.
enum FaceArea: String, CaseIterable, Identifiable {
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
enum FaceFeature: String, CaseIterable, Identifiable {
    case slim = "Slim", size = "Size", width = "Width", headHeight = "Head height", position = "Position", perspective = "Perspective", eyes = "Eyes", eyeWidth = "Eye width", eyeHeight = "Eye height",
         eyeTilt = "Eye tilt", eyeDistance = "Eye distance", nose = "Nose",
         noseSize = "Nose size", noseWidth = "Nose width", noseLift = "Nose lift", noseTip = "Nose tip", jaw = "Jaw",
         chin = "Chin", jawSize = "Jaw size", define = "Define", jawLength = "Jaw length", lips = "Lips", lipSize = "Lip size",
         lipWidth = "Lip width", browThick = "Brow thick", browLift = "Brow lift", browShape = "Brow shape", browTilt = "Brow tilt",
         browRaise = "Brow raise", smile = "Smile", smirk = "Smirk",
         forehead = "Forehead"
    var id: String { rawValue }

    /// The photo editor's value for the selected face.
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

    /// The same slider's place in a face's settings, which the video editor changes directly.
    var shape: WritableKeyPath<FaceShape, Float> {
        switch self {
        case .slim: return \.slim
        case .size: return \.size
        case .width: return \.width
        case .headHeight: return \.headHeight
        case .perspective: return \.perspective
        case .position: return \.positionX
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
