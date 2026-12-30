import RawBoyEngine
import SwiftUI

/** Colours of the editor's controls (design page 40). */
enum EditorStyle {
    static let button = Color(red: 0x2A / 255, green: 0x2A / 255, blue: 0x2C / 255)
    static let bar = Color(red: 0x29 / 255, green: 0x29 / 255, blue: 0x29 / 255)
    static let thumb = Color(red: 0xD1 / 255, green: 0xD1 / 255, blue: 0xD1 / 255)
    /** The picked word of a switch. */
    static let picked = Color(red: 0x5A / 255, green: 0x5A / 255, blue: 0x5C / 255)
}

private struct EditorWideKey: EnvironmentKey { static let defaultValue = false }
private struct EditorNamesKey: EnvironmentKey { static let defaultValue: CGFloat = 84 }
private struct EditorRulerKey: EnvironmentKey { static let defaultValue: CGFloat = 72 }
private struct PillIconsKey: EnvironmentKey { static let defaultValue = false }
private struct EditorCoveredKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /** The controls stand beside the photo: values in a list, the buttons of the ruler's row under it. */
    var editorWide: Bool {
        get { self[EditorWideKey.self] }
        set { self[EditorWideKey.self] = newValue }
    }

    /** The height between the photo and the ruler (EditorShape.names). */
    var editorNames: CGFloat {
        get { self[EditorNamesKey.self] }
        set { self[EditorNamesKey.self] = newValue }
    }

    /** The height of the ruler (EditorShape.ruler): a low one has no numbers under it. */
    var editorRuler: CGFloat {
        get { self[EditorRulerKey.self] }
        set { self[EditorRulerKey.self] = newValue }
    }

    /** There is no room for the words of the pills that have an icon too. */
    var pillIcons: Bool {
        get { self[PillIconsKey.self] }
        set { self[PillIconsKey.self] = newValue }
    }

    /** A panel stands over the values, but not over the ruler. */
    var editorCovered: Bool {
        get { self[EditorCoveredKey.self] }
        set { self[EditorCoveredKey.self] = newValue }
    }
}

/** A row of a few words, one of them picked. */
struct SegmentBar<S: Hashable>: View {
    struct Item {
        let value: S
        let title: String
        /** For tests and VoiceOver's rotor: "editor.section.levels". */
        let id: String
        /** Something was changed in this part. */
        var edited = false
    }

    let items: [Item]
    let picked: S
    var background: Color? = EditorStyle.bar
    /** nil: each as wide as its word. */
    var width: CGFloat?
    let onPick: (S) -> Void
    @Environment(\.editorWide) private var wide

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.value) { item in
                let on = item.value == picked
                Button { onPick(item.value) } label: {
                    Text(item.title).font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(.white.opacity(on ? 1 : 0.72))
                        .padding(.horizontal, width == nil ? 9 : 2)
                        .frame(minWidth: wide ? 0 : width, maxWidth: wide && width != nil ? .infinity : width, minHeight: 28)
                        .background(on ? EditorStyle.picked : .clear, in: Capsule())
                        .overlay(alignment: .top) {
                            Circle().fill(NoticeColors.lock).frame(width: 4, height: 4).padding(.top, 2).opacity(item.edited ? 1 : 0)
                        }
                        .frame(height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityValue(item.edited ? tr("Edited") : "")
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier(item.id)
            }
        }
        .padding(.horizontal, 2)
        .background { if let background { Capsule().fill(background).frame(height: 32) } }
        .frame(height: 32)
    }
}

/** A value to pick for the ruler. */
struct ValueItem: Identifiable {
    /** The accessibility identifier. */
    let id: String
    let title: String
    let text: String
    /** For VoiceOver, when [text] is padded to keep its width. */
    var spoken: String?
    let selected: Bool
    let home: Bool
    /** It switches or opens something, and has nothing to put on the ruler or to put back. */
    var opens = false
    /** It can't be used on this photo; a tap still says why. */
    var dimmed = false
    let pick: () -> Void
    var reset: () -> Void = {}

    /** Yellow is the one the ruler turns; dim, and the number more so, is one nobody has changed. */
    var nameColor: Color { selected ? NoticeColors.lock : .white.opacity(dimmed ? 0.35 : home ? 0.72 : 1) }
    var numberColor: Color { selected ? NoticeColors.lock : .white.opacity(dimmed ? 0.25 : home ? 0.4 : 1) }
}

/** A dark pill in the row of names: done with one tap, or with an arrow the way into a mode, or back out of it. */
struct RowAction: Identifiable {
    enum Arrow { case none, into, back }

    /** The accessibility identifier. */
    let id: String
    let title: String
    /** What VoiceOver says, when the title is too short to tell. */
    var spoken: String?
    /** Instead of the title where the row is too narrow for it. */
    var icon: String?
    var arrow = Arrow.none
    /** A circle with the icon or the arrow alone, which leaves the row to the values. */
    var round = false
    var on = false
    /** Something was changed in what it opens. */
    var edited = false
    var enabled = true
    let action: () -> Void

    var rounded: RowAction {
        var a = self
        a.round = true
        return a
    }
}

struct RowPill: View {
    let item: RowAction
    @Environment(\.pillIcons) private var icons

    var body: some View {
        Button(action: item.action) {
            Group {
                if item.round {
                    Image(systemName: item.icon ?? (item.arrow == .back ? "chevron.left" : "chevron.right")).font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(EditorStyle.bar, in: Circle())
                } else {
                    HStack(spacing: 4) {
                        if item.arrow == .back { arrow("chevron.left") }
                        if icons, let icon = item.icon { Image(systemName: icon).font(.system(size: 14, weight: .semibold)) } else { Text(item.title) }
                        if item.arrow == .into { arrow("chevron.right") }
                    }
                    .modifier(PillLook(on: item.on))
                }
            }
            .overlay(alignment: .topTrailing) { Circle().fill(NoticeColors.lock).frame(width: 6, height: 6).opacity(item.edited ? 1 : 0) }
            .opacity(item.enabled ? 1 : 0.35)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .disabled(!item.enabled)
        .accessibilityLabel(item.spoken ?? item.title)
        .accessibilityValue(item.edited ? tr("Edited") : "")
        .accessibilityAddTraits(item.on ? .isSelected : [])
        .accessibilityIdentifier(item.id)
    }

    private func arrow(_ name: String) -> some View { Image(systemName: name).font(.system(size: 9, weight: .bold)) }
}

/** The look of a pill; menus wear it too. */
struct PillLook: ViewModifier {
    var on = false
    @Environment(\.editorWide) private var wide

    func body(content: Content) -> some View {
        content.font(.system(size: 11, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(on ? .black : .white)
            // Beside the photo three of them stand next to the layers' button.
            .padding(.horizontal, wide ? 8 : 12)
            .frame(height: 32)
            .background(on ? EditorStyle.thumb : EditorStyle.bar, in: Capsule())
    }
}

/** What stands in the row above the ruler. */
enum RowPart: Identifiable {
    case value(ValueItem)
    case action(RowAction)
    /** A menu, in the look of a pill. */
    case menu(String, AnyView)
    /** Between two groups. */
    case line(String)
    /** Over a group, in the list beside the photo alone. */
    case header(String)

    var id: String {
        switch self {
        case let .value(v): v.id
        case let .action(a): a.id
        case let .menu(id, _), let .line(id), let .header(id): id
        }
    }

    fileprivate var value: ValueItem? { if case let .value(v) = self { v } else { nil } }
}

/**
 * The controls of a tab: the row of names and the ruler under the photo, or a list, the ruler and the pills beside it. The layers' button is always
 * there. Only the names scroll: [back] and [left] stay at the row's start, [pinned] at its end. Beside the photo the way back is the
 * column's title (PhotoEditorView).
 */
struct ControlPanel<Ruler: View, Right: View, Pinned: View>: View {
    let layers: LayerEditor
    let parts: [RowPart]
    var back: RowAction?
    /** Done with one tap, before the values. */
    var left: RowAction?
    /** Nothing works but the layers' button and the way back. */
    var enabled = true
    /** The row's last buttons work all the same: the colour's dropper while there is no value to turn. nil: as [enabled]. */
    var pinnedEnabled: Bool?
    @ViewBuilder let ruler: Ruler
    /** Right of the ruler. */
    @ViewBuilder let right: Right
    @ViewBuilder let pinned: Pinned
    @Environment(\.editorWide) private var wide
    @Environment(\.editorNames) private var names
    @Environment(\.editorRuler) private var rulerHeight
    @Environment(\.editorCovered) private var covered
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var items: [ValueItem] { parts.compactMap(\.value) }
    private var selected: String? { items.first(where: \.selected)?.id }
    private var pills: [RowPart] {
        parts.filter {
            switch $0 {
            case .action, .menu: true
            case .value, .line, .header: false
            }
        }
    }
    private var dim: Double { enabled ? 1 : 0.4 }
    private var pinOn: Bool { pinnedEnabled ?? enabled }
    private var pinDim: Double { pinOn ? 1 : 0.4 }

    var body: some View {
        if wide {
            VStack(spacing: 8) {
                list.frame(maxHeight: .infinity).opacity(dim).disabled(!enabled)
                    .modifier(Covered(covered: covered))
                ruler.frame(height: rulerHeight).opacity(dim).disabled(!enabled)
                HStack(spacing: 2) {
                    LayersButton(layers: layers)
                    Spacer(minLength: 0)
                    ViewThatFits(in: .horizontal) {
                        buttons
                        buttons.environment(\.pillIcons, true)
                        ScrollView(.horizontal, showsIndicators: false) { buttons }
                    }
                    .opacity(pinDim).disabled(!pinOn)
                    right.opacity(dim).disabled(!enabled)
                }
                .frame(height: 44)
            }
        } else {
            VStack(spacing: 0) {
                row.frame(height: 48)
                    .padding(.bottom, names > 70 ? 14 : 6)
                    .frame(height: names, alignment: .bottom)
                    .modifier(Covered(covered: covered))
                RulerRow(layers: layers) { ruler.opacity(dim).disabled(!enabled) } right: { right.opacity(dim).disabled(!enabled) }
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: 4) {
            if let left { RowPill(item: left) }
            pinned
            ForEach(pills) { part($0) }
        }
    }

    @ViewBuilder private func part(_ p: RowPart) -> some View {
        switch p {
        case let .value(v): NameCell(item: v)
        case let .action(a): RowPill(item: a).padding(.horizontal, wide ? 0 : 3)
        case let .menu(_, v): v.padding(.horizontal, wide ? 0 : 3)
        case .line: line
        case .header: EmptyView()
        }
    }

    private var line: some View { Rectangle().fill(.white.opacity(0.2)).frame(width: 1, height: 28).padding(.horizontal, 5).accessibilityHidden(true) }

    private var row: some View {
        HStack(spacing: 0) {
            HStack(spacing: 4) {
                if let back { RowPill(item: back.rounded) }
                if let left { RowPill(item: left).opacity(dim).disabled(!enabled) }
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.leading, back == nil && left == nil ? 0 : 8)
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) { ForEach(parts) { part($0).id($0.id) } }
                        // Nothing before them: they start under the layers' button.
                        .padding(.leading, back == nil && left == nil ? 8 : 2)
                        .padding(.trailing, Self.fade / 2)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                // The names go out at the edge: there are more.
                .mask {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 8)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: Self.fade)
                    }
                }
                .onChange(of: selected, initial: true) { _, id in if let id { withAnimation(reduceMotion ? nil : .smooth(duration: 0.28)) { scroll.scrollTo(id, anchor: .center) } } }
            }
            // The picked value and a bit of the next.
            .frame(minWidth: 100)
            .opacity(dim).disabled(!enabled)
            if Pinned.self != EmptyView.self {
                ViewThatFits(in: .horizontal) {
                    end
                    end.environment(\.pillIcons, true)
                }
                .layoutPriority(1)
                .padding(.trailing, 8)
                .opacity(pinDim).disabled(!pinOn)
            }
        }
    }

    private var end: some View {
        HStack(spacing: 4) { pinned }
    }

    private static var fade: CGFloat { 12 }

    private var list: some View {
        ScrollViewReader { scroll in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 2) {
                    ForEach(parts) {
                        switch $0 {
                        case let .value(v): ListCell(item: v)
                        case let .header(title):
                            Text(tr(title)).font(.system(size: 11)).textCase(.uppercase).foregroundStyle(.white.opacity(0.6))
                                .frame(maxWidth: .infinity, minHeight: 28, alignment: .bottomLeading)
                                .padding(.horizontal, 12)
                                .accessibilityLabel(tr(title))
                                .accessibilityAddTraits(.isHeader)
                        default: EmptyView()
                        }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: selected, initial: true) { _, id in if let id { withAnimation(reduceMotion ? nil : .default) { scroll.scrollTo(id) } } }
        }
    }
}

extension ControlPanel where Pinned == EmptyView {
    init(layers: LayerEditor, parts: [RowPart], left: RowAction? = nil, enabled: Bool = true, @ViewBuilder ruler: () -> Ruler, @ViewBuilder right: () -> Right) {
        self.init(layers: layers, parts: parts, left: left, enabled: enabled, ruler: ruler, right: right) { EmptyView() }
    }
}

/** Under a panel the values are gone, for VoiceOver too, and keep their place. */
struct Covered: ViewModifier {
    let covered: Bool

    func body(content: Content) -> some View { content.opacity(covered ? 0 : 1).disabled(covered).accessibilityHidden(covered) }
}

/** A value in the row: its name and its number, always, 0 too. */
private struct NameCell: View {
    let item: ValueItem

    var body: some View {
        VStack(spacing: 3) {
            Text(item.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(item.nameColor)
            Text(item.text).font(.system(size: 15, weight: item.home && !item.selected ? .regular : .semibold).monospacedDigit()).foregroundStyle(item.numberColor)
        }
        .lineLimit(1)
        // A long word gets the room it needs: the row scrolls.
        .fixedSize()
        .padding(.horizontal, 6)
        .frame(minWidth: 44, minHeight: 48)
        .modifier(Pickable(item: item))
    }
}

/** The same in the list beside the photo. */
private struct ListCell: View {
    let item: ValueItem

    var body: some View {
        HStack(spacing: 8) {
            Text(item.title).font(.system(size: 14, weight: .medium)).foregroundStyle(item.nameColor)
            Spacer(minLength: 4)
            Text(item.text).font(.system(size: 14, weight: item.home && !item.selected ? .regular : .semibold).monospacedDigit()).foregroundStyle(item.numberColor)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(item.selected ? EditorStyle.bar : .clear, in: RoundedRectangle(cornerRadius: 10))
        .modifier(Pickable(item: item))
    }
}

/** A tap picks the value, a double tap puts it back. */
private struct Pickable: ViewModifier {
    let item: ValueItem

    func body(content: Content) -> some View {
        tapped(content.contentShape(Rectangle()))
            .id(item.id)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.title)
            .accessibilityValue(item.spoken ?? item.text)
            .accessibilityAddTraits(item.selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { item.pick() }
            .accessibilityIdentifier(item.id)
    }

    @ViewBuilder private func tapped(_ content: some View) -> some View {
        if item.opens {
            content.onTapGesture(perform: item.pick)
        } else {
            content
                .onTapGesture(count: 2) {
                    item.pick()
                    item.reset()
                }
                // At once, not after waiting for a second tap.
                .simultaneousGesture(TapGesture().onEnded { item.pick() })
        }
    }
}

/** The ruler under the photo between the layers' button and what belongs to the value; beside the photo the buttons stand under it. */
struct RulerRow<Ruler: View, Right: View>: View {
    let layers: LayerEditor
    /** Left of the ruler, where no row above it says what it turns. */
    var label: String?
    @ViewBuilder let ruler: Ruler
    @ViewBuilder let right: Right
    @Environment(\.editorWide) private var wide
    @Environment(\.editorRuler) private var height

    var body: some View {
        if wide {
            VStack(spacing: 8) {
                ruler.frame(height: height).overlay(alignment: .topLeading) { name }
                HStack(spacing: 2) {
                    LayersButton(layers: layers)
                    Spacer(minLength: 0)
                    right
                }
                .frame(height: 44)
            }
        } else {
            HStack(spacing: 0) {
                LayersButton(layers: layers).frame(width: 60)
                name
                ruler.frame(maxWidth: .infinity)
                ZStack { right }.frame(minWidth: 60)
            }
            .frame(height: height)
        }
    }

    @ViewBuilder private var name: some View {
        if let label { Text(label).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.72)).lineLimit(1).accessibilityHidden(true) }
    }
}

/** On its side the phone shows a sheet over the whole screen, with nothing to pull it down by: there it gets a cross. */
struct SheetClose: ViewModifier {
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.overlay(alignment: .topTrailing) {
            if height == .compact {
                RoundButton(icon: "xmark", label: tr("Close"), size: 32) { dismiss() }
                    .buttonStyle(.plain)
                    .padding(.top, 8)
                    .padding(.trailing, 12)
                    .accessibilityIdentifier("sheet.close")
            }
        }
    }
}

/** A round button of the row or beside the ruler. */
struct RoundButton: View {
    let icon: String
    let label: String
    var enabled = true
    var on = false
    var size: CGFloat = 44
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size > 40 ? 17 : 14, weight: .medium))
                .foregroundStyle(on ? .black : .white.opacity(enabled ? 1 : 0.35))
                .frame(width: size, height: size)
                .background(on ? NoticeColors.lock : EditorStyle.button, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

/** Right of the ruler while the value on it was changed: puts it back, as a double tap does. */
struct ResetValue: View {
    let shown: Bool
    let action: () -> Void
    @Environment(\.editorWide) private var wide

    var body: some View {
        ZStack {
            if shown {
                RoundButton(icon: "arrow.counterclockwise", label: tr("Reset"), size: 36, action: action)
                    .accessibilityIdentifier("editor.value.reset")
                    .transition(.opacity)
            }
        }
        // Its place stays under the photo; beside it the pills need it.
        .frame(width: wide && !shown ? 0 : 44, height: 44)
        .animation(.easeOut(duration: 0.15), value: shown)
    }
}

/** The ruler of a value, with what VoiceOver needs to turn it. */
struct ValueRuler: View {
    let title: String
    /** The value in words. */
    let spoken: String
    /** Said in the ruler's bubble, where nothing else tells what it turns. */
    var named = false
    let scale: any RulerScale
    let value: Float
    let home: Float
    let range: ClosedRange<Float>
    let enabled: Bool
    let begin: () -> Void
    let move: (Float) -> Void
    let end: () -> Void
    let reset: () -> Void
    let nudge: (Bool) -> Void
    /** A colour under the ticks: what each value of the ruler does. */
    var strip: ((Float) -> Color?)?

    var body: some View {
        EditRuler(name: named ? title : nil, scale: scale, value: value, home: home, range: range, enabled: enabled, begin: begin, move: move, end: end, reset: reset, strip: strip)
            .accessibilityElement()
            .accessibilityLabel(title)
            .accessibilityValue(spoken)
            .accessibilityAdjustableAction { nudge($0 == .increment) }
            .accessibilityAction(named: tr("Reset"), reset)
            .accessibilityIdentifier("editor.ruler")
    }
}
