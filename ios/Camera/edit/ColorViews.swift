import RawBoyEngine
import SwiftUI

/** The Color Editor's row and ruler (design page 47): the values of the colour in hand, and the dropper at the row's end. */
struct ColorControls: View {
    @ObservedObject var color: ColorEditor
    /** Has the values: the ruler and the dots follow them. */
    @ObservedObject var model: PhotoEditorModel

    /** There is a colour to turn. */
    private var turns: Bool { color.selected != nil && !color.picking && model.canTurn }

    var body: some View {
        ControlPanel(layers: model.layers, parts: parts, back: model.back, enabled: turns, pinnedEnabled: model.canTurn) {
            ruler
        } right: {
            ResetValue(shown: turns && !color.isHome(color.dial)) { color.reset(color.dial) }
        } pinned: {
            dropper
        }
    }

    private var parts: [RowPart] { ColorDial.allCases.map { .value(item($0)) } }

    private func item(_ d: ColorDial) -> ValueItem {
        let v = color.value(d), on = d == color.dial
        return ValueItem(id: "editor.colors.\(d.rawValue)", title: tr(d.title), text: d.text(v, turning: on && model.dragging),
                         spoken: d.text(v, turning: false), selected: on, home: color.isHome(d), pick: { color.pick(d) }, reset: { color.reset(d) })
    }

    private var ruler: some View {
        let d = color.dial, v = color.value(d)
        return ValueRuler(title: tr(d.title), spoken: d.text(v, turning: false), scale: d, value: v, home: d.home, range: color.range,
                          enabled: turns, begin: color.beginDial, move: color.drag(to:), end: color.endDial, reset: { color.reset(d) },
                          nudge: { color.nudge(up: $0) }, strip: color.strip)
            .id("colors.\(d.rawValue).\(color.index ?? -1).\(model.layers.layer?.id ?? "")")
    }

    private var dropper: some View {
        RoundButton(icon: "eyedropper", label: tr("Pick a color in the photo"), enabled: model.canTurn, on: color.picking, size: 40,
                    action: color.toggleDropper)
            // At the limit it still says why it does nothing.
            .opacity(color.full ? 0.35 : 1)
            .accessibilityValue(color.full ? tr("No more than 8 colors") : "")
            .accessibilityAddTraits(color.picking ? .isSelected : [])
            .accessibilityActions {
                ForEach(color.offered, id: \.at) { o in
                    Button(tr("Take %s", tr(ColorPick.name(o.color)))) { color.take(o) }
                }
            }
            .accessibilityIdentifier("editor.colors.dropper")
    }
}

/** On the photo: the ring where the colour in hand was taken, what the dropper says, and a chip for each colour. */
struct ColorTools: View {
    @ObservedObject var color: ColorEditor
    @ObservedObject var model: PhotoEditorModel
    /** The room for the chips, and the empty room under the photo. */
    let width: CGFloat
    let below: CGFloat

    private var words: String? {
        guard model.loupe == nil else { return nil }
        return color.message ?? (color.picking ? tr("Tap a color in the photo") : nil)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ring
            VStack(spacing: 8) {
                if let words { pill(words) }
                if !color.colors.isEmpty { ColorChips(color: color, model: model, width: width) }
            }
            .padding(.bottom, below + 6)
        }
    }

    private func pill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .frame(minHeight: 32)
            .background(NoticeColors.card, in: RoundedRectangle(cornerRadius: 12))
            .frame(maxWidth: width)
            .allowsHitTesting(false)
    }

    /** Under the finger while it takes the colour elsewhere. */
    private var ringAt: CGPoint? {
        guard color.repicking, let held = model.loupe else { return model.colorRing }
        let density = UIScreen.main.scale
        return CGPoint(x: CGFloat(held.finger.0) / density, y: CGFloat(held.finger.1) / density)
    }

    private var ring: some View {
        let at = ringAt
        let fill = color.selected.map { color.color($0.chip(p3: color.isP3).before) } ?? .clear
        return Canvas { context, _ in
            guard let at else { return }
            func circle(_ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: at.x - r, y: at.y - r, width: 2 * r, height: 2 * r)) }
            context.stroke(circle(9), with: .color(.black.opacity(0.5)), lineWidth: 4)
            context.stroke(circle(9), with: .color(.white), lineWidth: 2)
            context.fill(circle(4), with: .color(fill))
            context.stroke(circle(4), with: .color(.white), lineWidth: 1)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/** A chip for each colour, left half before, right half after; the one in hand has its name and its menu. The eye stands beside them. */
private struct ColorChips: View {
    @ObservedObject var color: ColorEditor
    /** Has the colours: without it the chips would keep their old halves while a value is turned. */
    @ObservedObject var model: PhotoEditorModel
    let width: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /** Beside a narrow photo the chip in hand would push its own menu out of sight. */
    private var hasNames: Bool { width >= 250 }

    var body: some View {
        row.frame(width: width)
            .overlay(alignment: .trailing) { eye }
            .buttonStyle(.plain)
    }

    private var eye: some View {
        RoundButton(icon: color.eye || color.view != nil ? "eye" : "eye.slash", label: tr("Show what the color reaches"), size: 40,
                    action: color.toggleEye)
            .accessibilityAddTraits(color.eye ? .isSelected : [])
            .accessibilityIdentifier("editor.colors.eye")
    }

    private var row: some View {
        ViewThatFits(in: .horizontal) {
            chips
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) { chips }
                    .onChange(of: color.index, initial: true) { _, i in
                        if let i { withAnimation(reduceMotion ? nil : .default) { scroll.scrollTo(i, anchor: .center) } }
                    }
                    // The phone was turned: the chip in hand and its menu would stay past the edge of the shorter row.
                    .onChange(of: width) {
                        Task { if let i = color.index { scroll.scrollTo(i, anchor: .center) } }
                    }
            }
        }
        .background { Capsule().fill(.black.opacity(0.8)).frame(height: 40) }
        .clipShape(Capsule())
        // The eye is beside it.
        .frame(maxWidth: max(width - 2 * 48, 88))
    }

    private var chips: some View {
        HStack(spacing: 0) {
            ForEach(Array(color.colors.enumerated()), id: \.offset) { i, c in
                chip(i, c).id(i)
            }
        }
        .padding(.horizontal, 4)
    }

    private func chip(_ i: Int, _ c: ColorEdit) -> some View {
        let on = i == color.index, name = tr(ColorPick.name(c))
        return HStack(spacing: 0) {
            Button { color.choose(i) } label: {
                HStack(spacing: 6) {
                    swatch(c, on: on)
                    if on, hasNames { Text(name).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).lineLimit(1).fixedSize() }
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(name)
            .accessibilityValue(spoken(c))
            .accessibilityAddTraits(on ? .isSelected : [])
            .accessibilityIdentifier("editor.colors.chip.\(i + 1)")
            if on { menu(c) }
        }
    }

    private func spoken(_ c: ColorEdit) -> String {
        let changed = ColorDial.allCases.filter { $0.isChange && $0.value(c) != 0 }.map { "\(tr($0.title)) \($0.text($0.value(c), turning: false))" }
        return ((c.on ? [] : [tr("Turned off")]) + changed).joined(separator: ", ")
    }

    private func swatch(_ c: ColorEdit, on: Bool) -> some View {
        let halves = c.chip(p3: color.isP3)
        return HStack(spacing: 0) {
            color.color(halves.before)
            color.color(halves.after)
        }
        .frame(width: 26, height: 26)
        .clipShape(Circle())
        .overlay { Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1) }
        // Off: struck through, not told by colour.
        .overlay {
            if !c.on {
                Slash().stroke(.black, lineWidth: 4)
                Slash().stroke(.white, lineWidth: 2)
            }
        }
        .padding(3)
        .overlay { if on { Circle().strokeBorder(NoticeColors.lock, lineWidth: 2) } }
    }

    private func menu(_ c: ColorEdit) -> some View {
        Menu {
            Button(tr(c.on ? "Turn off" : "Turn on"), action: color.toggleOn)
            Button(tr("Reset"), action: color.resetColor)
            Button(tr("Delete"), role: .destructive, action: color.delete)
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .accessibilityLabel(tr("Color options"))
        .accessibilityIdentifier("editor.colors.menu")
    }
}

/** From corner to corner of a chip. */
private struct Slash: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.minX + rect.width * 0.18, y: rect.maxY - rect.height * 0.18))
            p.addLine(to: CGPoint(x: rect.maxX - rect.width * 0.18, y: rect.minY + rect.height * 0.18))
        }
    }
}
