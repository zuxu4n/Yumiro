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
    var noFace = false                               // every slider greyed, with no note under it (the user, 2026-12-17)
    var unavailable: (FaceFeature) -> String? = { _ in nil }   // why this slider can't be used now
    var whichFace: String?                           // which of several faces the sliders change, for VoiceOver; the lines on the picture show it
    let editing: (Bool) -> Void                      // brackets every change
    @ViewBuilder var positionRow: () -> PositionRow  // Face › Turn has an oval on the picture instead of a slider

    private func options(_ a: FaceArea) -> [String] { a.subtabs.filter { a.feature($0).map(offers) ?? false } }
    private var subtab: String { subtabs[area] ?? options(area)[0] }

    var body: some View {
        FolderPanel {
            areaRail
        } options: {
            optionRail
        } controls: {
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
                HStack(spacing: FolderLayout.itemGap) {
                    ForEach(FaceArea.allCases) { a in
                        FaceNavigationButton(title: a.rawValue, icon: a.icon, selected: a == area,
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
                HStack(spacing: FolderLayout.itemGap) {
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
                             hint: [noFace ? "No face found in this photo." : whichFace, f.explanation, range].compactMap { $0 }.joined(separator: " "),
                             value: value(f), range: f.range,
                             unavailable: busy || noFace || unavailable(f) != nil, editing: editing)
    }

    private func footer(_ f: FaceFeature) -> some View {
        PanelFooter(note: busy || noFace ? nil : unavailable(f))
    }
}

extension FacePanel where PositionRow == EmptyView {
    /// Without Turn, for a picture that has no oval to drag.
    init(area: Binding<FaceArea>, subtabs: Binding<[FaceArea: String]>, value: @escaping (FaceFeature) -> Binding<Float>,
         edited: @escaping (FaceFeature) -> Bool, whichFace: String?, editing: @escaping (Bool) -> Void) {
        self.init(area: area, subtabs: subtabs, offers: { $0 != .position }, value: value, edited: edited, whichFace: whichFace,
                  editing: editing, positionRow: { EmptyView() })
    }
}

// MARK: Parts, also used by Retouch, Makeup, Body, Warp and Remove

/// Shared geometry for the approved Face, Warp and Spot controls. Reset targets use the top bar's 44 pt size.
enum FaceControlLayout {
    static let rowHeight: CGFloat = 44
    static let tileHeight: CGFloat = 46
    static let pillHeight: CGFloat = 32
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
                .zeroMark(oneWay: oneWay, unavailable: unavailable)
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

/// Under a slider, only why it can't be used, and only when it can't: nothing else goes there (what a slider does is in
/// its name and, for VoiceOver, its hint). There's no Reset all and no "No face found" line (the user, 2026-12-17); each
/// slider has its own reset, and Undo takes back the rest.
struct PanelFooter: View {
    var note: String?

    var body: some View {
        if let note { HintText(note) }
    }
}

struct AdjustmentValueBadge: View {
    let label: String
    let edited: Bool
    let unavailable: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.inFolder) private var inFolder

    var body: some View {
        Text(label)
            .font(.subheadline.weight(.medium).monospacedDigit())
            .foregroundStyle(unavailable ? Color(.tertiaryLabel) : edited ? Color.accentText : Color.textSecondary)
            .padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? 6 : 0)
            .frame(minWidth: FaceControlLayout.valueWidth, minHeight: FaceControlLayout.valueHeight)
            .fixedSize()
            .background {
                RoundedRectangle(cornerRadius: FaceControlLayout.valueRadius, style: .continuous)
                    .fill(edited && !unavailable ? Color.brandSoft : inFolder ? Color.folderPick : Color(.secondarySystemBackground))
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
            StudioIcon("reset", size: 21)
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
    @Environment(\.inFolder) private var inFolder   // light on a folder's tint, like its picked option
    var primary = false
    var neutral = false

    init(primary: Bool = false, neutral: Bool = false) {
        self.primary = primary
        self.neutral = neutral
    }

    private var foreground: Color {
        if !isEnabled { return Color(.tertiaryLabel) }
        if primary { return .onBrand }
        return neutral ? .secondary : .accentColor
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(primary ? .body.weight(.semibold) : .system(size: 20))
            .foregroundStyle(foreground)
            .frame(minWidth: primary ? 76 : 44, minHeight: 44)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(primary ? Color.brand.opacity(isEnabled ? 1 : 0.35) : inFolder ? Color.folderPick : Color(.secondarySystemBackground))
            }
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

// MARK: Folder

/// A panel of categories over their options and slider, where the picked category's backing runs down behind
/// everything under it, like a folder's tab (the user, 2026-12-17): the tab says which category the options and slider
/// below belong to. The tab follows the picked tile, also as the rail scrolls, and slides to a new pick.
///
/// Its spacing is fixed (the user, 2026-12-17): every tab is the same width in every tool (`FolderLayout.tabWidth`),
/// and inside, every highlight (option pill, value box, reset) sits one `FolderLayout.gap` from the folder's edge and
/// from the row above it.
struct FolderPanel<Tabs: View, Options: View, Controls: View>: View {
    @ViewBuilder var tabs: () -> Tabs
    @ViewBuilder var options: () -> Options
    @ViewBuilder var controls: () -> Controls
    @State private var tab: FolderTab?

    var body: some View {
        // A row of options is 44 pt tall for touch, its pills 32, so their highlights sit this far inside the row.
        let pillInset = (FaceControlLayout.rowHeight - FaceControlLayout.pillHeight) / 2
        let hasOptions = Options.self != EmptyView.self
        VStack(alignment: .leading, spacing: 0) {
            tabs().environment(\.folderTabs, true)
            VStack(alignment: .leading, spacing: FolderLayout.gap - pillInset) {
                options()
                controls()
            }
            .padding(.top, hasOptions ? FolderLayout.gap - pillInset : FolderLayout.gap)
            .padding([.horizontal, .bottom], FolderLayout.gap)
            .clipShape(.rect(cornerRadius: FolderLayout.outerRadius, style: .circular))   // rail fades stay inside the corners
            .environment(\.inFolder, true)
        }
        .coordinateSpace(.named(FolderTab.space))
        .onPreferenceChange(FolderTabKey.self) { new in
            if let old = tab, let new, old.id != new.id {
                withAnimation(Motion.movement(.snappy(duration: 0.28))) { tab = new }
            } else {
                tab = new
            }
        }
        .background {
            if let tab { FolderShape(tab: tab.rect).fill(Color.brandSoft) }
        }
    }
}

extension FolderPanel where Options == EmptyView {
    /// A folder with only a slider under its tabs.
    init(@ViewBuilder tabs: @escaping () -> Tabs, @ViewBuilder controls: @escaping () -> Controls) {
        self.init(tabs: tabs, options: { EmptyView() }, controls: controls)
    }
}

enum FolderLayout {
    /// From the folder's edge to the highlights inside it, and between its rows.
    static let gap = Space.s
    /// Between tabs, and between options.
    static let itemGap = Space.xs
    /// Tabs are one width everywhere: the Face tool's six fill the row, and tools with fewer leave the rest empty.
    static let tabsPerRow: CGFloat = 6
    static func tabWidth(rail: CGFloat) -> CGFloat { (rail - (tabsPerRow - 1) * itemGap) / tabsPerRow }
    /// The tab's top corners and the pills'; the folder's own corners are one gap rounder, so they run alongside.
    static let innerRadius: CGFloat = 14
    static var outerRadius: CGFloat { innerRadius + gap }
}

/// Where the picked category tile is, in its folder.
struct FolderTab: Equatable {
    static let space = "folder"
    var id: String
    var rect: CGRect
}

struct FolderTabKey: PreferenceKey {
    static let defaultValue: FolderTab? = nil
    static func reduce(value: inout FolderTab?, nextValue: () -> FolderTab?) { value = value ?? nextValue() }
}

extension EnvironmentValues {
    @Entry var folderTabs = false   // a rail of categories whose pick is a folder's tab
    @Entry var inFolder = false     // controls on a folder's tint
    @Entry var tabWidth: CGFloat? = nil   // a folder's tab width, once its rail is measured
}

extension Color {
    /// The picked option on a folder's tint: lighter than the tint, like a segmented control's.
    static let folderPick = Color(UIColor { t in
        t.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.14) : .white
    })
    /// `brandSoft` over the panel's background, solid, for fades that end on a folder.
    static let folderSolid = Color(UIColor { t in
        let a: CGFloat = t.userInterfaceStyle == .dark ? 0.2 : 0.3, base: CGFloat = t.userInterfaceStyle == .dark ? 0 : 1
        return UIColor(red: base * (1 - a) + a * 0xAD / 255, green: base * (1 - a) + a * 0xBF / 255,
                       blue: base * (1 - a) + a * 0xFC / 255, alpha: 1)
    })
}

/// The tab (the picked tile, rounded on top) and the body under it (rounded at its corners) as one outline. Where they
/// meet, the corners curve the other way, and a tab at the panel's edge runs straight down it.
struct FolderShape: Shape {
    var tab: CGRect
    var radius = FolderLayout.innerRadius        // the tab's top and where it meets the body
    var bodyRadius = FolderLayout.outerRadius    // the body's own corners

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(tab.minX, tab.maxX), AnimatablePair(tab.minY, tab.maxY)) }
        set {
            tab = CGRect(x: newValue.first.first, y: newValue.second.first,
                         width: newValue.first.second - newValue.first.first, height: newValue.second.second - newValue.second.first)
        }
    }

    func path(in rect: CGRect) -> Path {
        let r = radius, br = bodyRadius
        let x0 = max(rect.minX, tab.minX), x1 = min(rect.maxX, tab.maxX)
        let top = tab.minY, joint = tab.maxY, bottom = rect.maxY
        var p = Path()
        guard x1 - x0 > 2 * r, joint - top > 2 * r, bottom - joint > 2 * br else {   // no tab to show: the body alone
            p.addRoundedRect(in: CGRect(x: rect.minX, y: min(joint, bottom), width: rect.width, height: max(0, bottom - joint)),
                             cornerSize: CGSize(width: br, height: br), style: .continuous)
            return p
        }
        // Corners in order, each with its radius. Beside the tab, the inward curve and the body's corner share the room.
        var corners: [(CGPoint, CGFloat)] = [(CGPoint(x: x0, y: top), r), (CGPoint(x: x1, y: top), r)]
        let right = rect.maxX - x1, left = x0 - rect.minX
        if right >= 1 {
            let f = min(r * 0.7, right / 2)
            corners += [(CGPoint(x: x1, y: joint), f), (CGPoint(x: rect.maxX, y: joint), min(br, right - f))]
        }
        corners += [(CGPoint(x: rect.maxX, y: bottom), br), (CGPoint(x: rect.minX, y: bottom), br)]
        if left >= 1 {
            let f = min(r * 0.7, left / 2)
            corners += [(CGPoint(x: rect.minX, y: joint), min(br, left - f)), (CGPoint(x: x0, y: joint), f)]
        }
        p.move(to: CGPoint(x: (x0 + x1) / 2, y: top))
        for i in 1...corners.count {
            let (corner, cr) = corners[i % corners.count], next = corners[(i + 1) % corners.count].0
            p.addArc(tangent1End: corner, tangent2End: next, radius: cr)
        }
        p.closeSubpath()
        return p
    }
}

/// The short line under a tile or pill whose option has edits: tools, Adjust's tools, the rails' parts and options, and a
/// filter that's on. It no longer marks the pick, which the soft backing shows (the user, 2026-12-17).
struct EditedLine: View {
    var width: CGFloat = 14

    var body: some View {
        Capsule().fill(Color.accentColor).frame(width: width, height: 2).accessibilityHidden(true)
    }
}

/// A choice in a rail: a category is its icon over its name, like Adjust's tiles, and shares the rail's width with the
/// others; an option is its name in a pill. The picked one has the soft backing; a short line under it means it has
/// edits (the user, 2026-12-17: the backing already shows the pick, so the line took the dot's place).
struct FaceNavigationButton: View {
    let title: String
    var icon: String?
    let selected: Bool
    let edited: Bool
    let category: Bool
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.folderTabs) private var folderTabs
    @Environment(\.inFolder) private var inFolder
    @Environment(\.tabWidth) private var tabWidth
    @ScaledMetric(relativeTo: .caption2) private var iconSize: CGFloat = 24

    /// A folder's tabs are all one width; with the largest text sizes they grow to fit instead, and the rail scrolls.
    private var fixedWidth: CGFloat? {
        folderTabs && !dynamicTypeSize.isAccessibilitySize ? tabWidth ?? 56 : nil
    }

    var body: some View {
        Button(action: action) {
            if let icon { tile(icon) } else { pill }
        }
        .buttonStyle(FaceNavigationButtonStyle())
        .accessibilityLabel(title)
        .accessibilityValue(edited ? "Edits applied" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func tile(_ icon: String) -> some View {
        VStack(spacing: 2) {
            StudioIcon(icon, size: iconSize, selected: selected)
            Text(title)
                .font(.caption2.weight(selected ? .semibold : .regular))
                .lineLimit(1).minimumScaleFactor(fixedWidth == nil ? 1 : 0.8)
                .fixedSize(horizontal: fixedWidth == nil, vertical: true)
        }
        .foregroundStyle(selected ? Color.accentText : Color.textSecondary)
        .padding(.horizontal, Space.xs)
        // As a folder's tab, the same gap above the icon and below the name as everywhere inside the folder (the user,
        // 2026-12-17: the top was too tight).
        .padding(.top, folderTabs ? FolderLayout.gap : 0)
        .padding(.bottom, folderTabs ? FolderLayout.gap : 3)
        .frame(width: fixedWidth)
        .frame(minWidth: fixedWidth == nil ? 56 : nil, maxWidth: fixedWidth == nil ? .infinity : nil, minHeight: FaceControlLayout.tileHeight)
        .background {
            if selected && folderTabs {
                // The folder draws this tile's backing as its tab; it needs to know where the tile is.
                GeometryReader { g in
                    Color.clear.preference(key: FolderTabKey.self, value: FolderTab(id: title, rect: g.frame(in: .named(FolderTab.space))))
                }
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(selected ? Color.brandSoft : .clear)
            }
        }
        .overlay(alignment: .bottom) {
            if edited { EditedLine().padding(.bottom, 2) }
        }
        .contentShape(Rectangle())
    }

    private var pill: some View {
        HStack(spacing: 6) {
            Text(title)
                .font((category ? Font.subheadline : Font.footnote).weight(selected ? .semibold : .regular))
                .lineLimit(1).fixedSize()
        }
        .foregroundStyle(selected ? Color.accentText : Color.textSecondary)
        .padding(.horizontal, Space.m)
        .frame(minWidth: inFolder ? nil : category ? 54 : 58)   // in a folder: the word plus the same padding, so gaps match
        .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 6 : 0)
        .frame(minHeight: FaceControlLayout.pillHeight)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(selected ? (inFolder ? Color.folderPick : Color.brandSoft) : .clear)
        }
        .overlay(alignment: .bottom) {
            if edited { EditedLine().padding(.bottom, 3) }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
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
    @State private var width: CGFloat = 0
    @Environment(\.inFolder) private var inFolder
    @Environment(\.folderTabs) private var folderTabs
    private let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            content.frame(minWidth: width, alignment: .leading)
                .environment(\.tabWidth, folderTabs && width > 0 ? FolderLayout.tabWidth(rail: width) : nil)
        }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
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
        LinearGradient(colors: [inFolder ? Color.folderSolid : Color(.systemBackground), .clear], startPoint: start, endPoint: end)
            .frame(width: Space.l)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: What the Face tool has

/// The Face tab's main tabs and their subtabs. Every slider is in one place only, under its `title`.
enum FaceArea: String, CaseIterable, Identifiable {
    case face = "Face", jaw = "Jaw", nose = "Nose", eyes = "Eyes", mouth = "Mouth", eyebrows = "Eyebrows"
    var id: String { rawValue }
    var icon: String { "part." + rawValue.lowercased() }

    var features: [FaceFeature] {
        switch self {
        case .face: return [.size, .width, .headHeight, .forehead, .position, .perspective]
        case .jaw: return [.jaw, .slim, .chin, .jawSize, .define, .jawLength]
        case .nose: return [.noseSize, .noseWidth, .nose, .noseLift, .noseTip]
        case .eyes: return [.eyes, .eyeWidth, .eyeHeight, .eyeTilt, .eyeDistance]
        case .mouth: return [.lipSize, .lipWidth, .lips, .smile, .smirk]
        case .eyebrows: return [.browRaise, .browThick, .browShape, .browLift, .browTilt]
        }
    }

    var subtabs: [String] { features.map(\.title) }

    /// The slider each subtab drives.
    func feature(_ sub: String) -> FaceFeature? { features.first { $0.title == sub } }
}

/// The Face tab's sliders. Jaw › Slim and Eyes › Size use Apple Vision's landmarks; the rest use MediaPipe's face mesh.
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
        case .position: return \.positionX   // Turn has an oval on the photo instead of a slider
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
        case .slim: return "Slim"
        case .jawSize: return "Size"
        case .jawLength: return "Length"
        case .lips: return "Fullness"
        case .lipSize: return "Size"
        case .lipWidth: return "Width"
        case .browThick: return "Thickness"
        case .browLift: return "Tail"
        case .browShape: return "Arch"
        case .browTilt: return "Tilt"
        case .browRaise: return "Position"
        case .position: return "Turn"
        case .headHeight: return "Height"
        case .eyes: return "Size"
        case .eyeWidth: return "Width"
        case .eyeHeight: return "Height"
        case .eyeTilt: return "Tilt"
        case .eyeDistance: return "Distance"
        case .nose: return "Bridge"
        case .noseSize: return "Size"
        case .noseWidth: return "Width"
        case .noseLift: return "Lift"
        case .noseTip: return "Tip"
        case .jaw: return "Width"
        default: return rawValue
        }
    }

    /// Two-way sliders start in the middle: left makes it smaller, right bigger.
    var range: ClosedRange<Float> {
        [.slim, .size, .width, .headHeight, .perspective, .eyes, .eyeWidth, .eyeHeight, .eyeTilt, .eyeDistance, .noseSize, .noseWidth, .noseLift, .noseTip, .jaw, .chin, .jawSize, .jawLength, .lips, .lipSize, .lipWidth, .browThick, .browLift, .browShape, .browTilt, .browRaise, .smirk,
         .forehead].contains(self) ? -1...1 : 0...1
    }

    var needsMesh: Bool { ![.slim, .eyes].contains(self) }   // these two fall back to Apple Vision's landmarks

    /// What each end does, for VoiceOver. One-way adjustments start at the original photo.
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
        case .position: return ("", "")   // Turn keeps its canvas control, not a slider.
        }
    }

    /// Anatomical guidance, announced with the slider and never shown.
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
