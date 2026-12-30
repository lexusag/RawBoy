import RawBoyEngine
import SwiftUI

extension PhotoEditorModel {
    /** Out of what was opened from a row, to that row: first in it, or the title of the column beside the photo. */
    var back: RowAction? {
        func to(_ title: String, _ action: @escaping () -> Void) -> RowAction {
            RowAction(id: "editor.row.back", title: tr(title), spoken: tr("Back to %s", tr(title)), arrow: .back, action: action)
        }
        if color.isOpen { return to("Adjust") { [color] in color.close() } }
        if tone.active {
            if tone.inFinish { return to("Tone") { [tone] in tone.show(.basic) } }
            return to("Adjust") { [weak self] in
                guard let self else { return }
                tone.show(.basic)
                if layers.onPhoto { showMain() }
            }
        }
        if tab == .look {
            switch film.page {
            case .looks: return nil
            case .effects: return to("Look") { [film] in film.show(.looks) }
            case .frame, .tone: return to("Effects") { [film] in film.show(.effects) }
            }
        }
        guard tab == .adjust else { return nil }
        if layers.brushing { return to("Mask") { [layers] in layers.brush(false) } }
        return layers.onPhoto && (dial.isRest || pickingWhite) ? to("Adjust") { [weak self] in self?.showMain() } : nil
    }

    /** The same beside the photo, where all of Adjust is one list. */
    var sideBack: RowAction? {
        // The column says where it is: there is no row of names to show it.
        if color.isOpen {
            return RowAction(id: "editor.row.back", title: tr("Colors"), spoken: tr("Back to %s", tr("Adjust")), arrow: .back) { [color] in color.close() }
        }
        return tab == .adjust && layers.onPhoto && !tone.active && onMore ? nil : back
    }

    /** The way into the Color Editor, as a value of the row: how many colours there are, or that one can be picked. */
    var colorsCell: ValueItem {
        let n: Int = ColorPick.list(params, layer: layers.layer?.id).count
        let colorless: Bool = ColorPick.isColorless(params)
        var text = "\(n)"
        var spoken = "\(n)"
        if n == 0 {
            text = tr("Pick") + " \u{203A}"
            spoken = tr("Pick")
        }
        if colorless { spoken = tr("A black and white photo has no colors to pick") }
        return ValueItem(id: "editor.colors", title: tr("Colors"), text: text, spoken: spoken,
                         selected: false, home: n == 0, opens: true, dimmed: colorless, pick: color.open)
    }
}

/** What the open tab has for the photo or a part of it: under the photo, or beside it (design page 40). */
struct EditorControls: View {
    @ObservedObject var model: PhotoEditorModel

    var body: some View {
        Group {
            if model.tone.active {
                ToneControls(tone: model.tone, model: model)
            } else if model.color.isOpen {
                ColorControls(color: model.color, model: model)
            } else if model.layers.layer != nil {
                LayerControls(layers: model.layers, model: model)
            } else {
                switch model.tab {
                case .look: LookPanel(looks: model.film, model: model)
                case .adjust: PhotoControls(model: model)
                case .retouch: RetouchPanel(retouch: model.retouch, model: model)
                case .crop: CropPanel(crop: model.crop, model: model)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

/** The way into the curve, and into Levels where there are some. */
struct CurvePill: View {
    @ObservedObject var tone: ToneEditor

    var body: some View {
        RowPill(item: RowAction(id: "editor.curve", title: tr("Curve"), spoken: tr(tone.inFinish ? "Curve" : "Curve and Levels"), arrow: .into, edited: tone.isEdited) {
            tone.show(.curve)
        })
    }
}

/**
 * Adjust, of the whole photo. Under it the row has the first dials, and More puts the rest in their place; beside it all of them are in one list.
 * While the white balance's dropper is out there are the two values it sets.
 */
private struct PhotoControls: View {
    @ObservedObject var model: PhotoEditorModel
    @Environment(\.editorWide) private var wide

    var body: some View {
        let dial = model.dial, picking = model.pickingWhite, more = model.onMore
        let auto = RowAction(id: "editor.auto", title: tr("Auto"), spoken: tr("Auto light and color"), icon: "wand.and.stars", round: true, action: model.auto)
        ControlPanel(layers: model.layers, parts: parts, back: model.back, left: picking || more && !wide ? nil : auto, enabled: model.canTurn) {
            ValueRuler(title: tr(dial.title), spoken: dial.text(model.value(dial)), scale: dial, value: model.value(dial), home: model.home(dial),
                       range: model.range(dial), enabled: model.canTurn, begin: model.beginDrag, move: model.drag(to:), end: model.endDrag,
                       reset: { model.reset(dial) }, nudge: { model.nudge(dial, up: $0) })
                .id(dial)
        } right: {
            ResetValue(shown: !model.isHome(dial)) { model.reset(dial) }
        } pinned: {
            if picking {
                RoundButton(icon: "eyedropper", label: tr("Pick white in the photo"), enabled: model.canTurn, on: true, size: 40, action: model.toggleWhitePicker)
                    .accessibilityAddTraits(.isSelected)
                    .accessibilityIdentifier("editor.whitePicker")
            } else if wide || more {
                CurvePill(tone: model.tone)
            } else {
                RowPill(item: RowAction(id: "editor.adjust.more", title: tr("More"), spoken: tr("More adjustments"), arrow: .into, round: true, edited: model.moreEdited, action: model.showMore))
            }
        }
    }

    private var parts: [RowPart] {
        if model.pickingWhite { return EditDial.white(raw: model.raw).map { .value(item($0)) } }
        let main = model.mainDials.map { RowPart.value(item($0)) }
        // Colors is the first of its group beside the photo, and the first behind More under it.
        let colors = RowPart.value(model.colorsCell)
        if wide { return main + EditDial.more.flatMap { [.header($0.title)] + ($0.title == "Color" ? [colors] : []) + rest($0.dials) } }
        return model.onMore ? [colors] + rest(EditDial.rest) : main
    }

    /** The dropper stands after Tint, which it sets too. */
    private func rest(_ dials: [EditDial]) -> [RowPart] {
        let white = ValueItem(id: "editor.white", title: tr("White balance"), text: tr("Pick"), selected: false, home: false, opens: true, pick: model.toggleWhitePicker)
        return dials.flatMap { d -> [RowPart] in d == .tint ? [.value(item(d)), .value(white)] : [.value(item(d))] }
    }

    private func item(_ d: EditDial) -> ValueItem {
        let v = model.value(d), on = d == model.dial
        return ValueItem(id: "editor.\(d.rawValue)", title: tr(d.title), text: d.text(v, turning: on && model.dragging), spoken: d.text(v),
                         selected: on, home: model.isHome(d), pick: { if !model.dragging { model.dial = d } }, reset: { model.reset(d) })
    }
}

/** The values of a part of the photo, or its mask, or the brush: the switch on the photo tells which. */
private struct LayerControls: View {
    @ObservedObject var layers: LayerEditor
    @ObservedObject var model: PhotoEditorModel

    var body: some View {
        let dial = layers.dial, value = layers.value(dial)
        ControlPanel(layers: layers, parts: parts, back: model.back, enabled: model.canTurn) {
            ValueRuler(title: tr(dial.title), spoken: dial.text(value), scale: dial.scale, value: value, home: layers.home(dial), range: layers.range(dial),
                       enabled: model.photo != nil, begin: layers.beginDial, move: layers.drag(to:), end: layers.endDial, reset: { layers.reset(dial) },
                       nudge: { layers.nudge(up: $0) })
                .id("\(dial.id).\(layers.layer?.id ?? "")")
        } right: {
            ResetValue(shown: value != layers.home(dial)) { layers.reset(dial) }
        } pinned: {
            if !layers.onMask {
                CurvePill(tone: model.tone)
            } else if layers.paints {
                RowPill(item: RowAction(id: "editor.mask.paint", title: tr("Paint"), icon: "paintbrush.pointed", on: !layers.tip.erase) { layers.set(erase: false) })
                RowPill(item: RowAction(id: "editor.mask.erase", title: tr("Erase"), icon: "eraser", on: layers.tip.erase) { layers.set(erase: true) })
            } else if let l = layers.layer {
                RowPill(item: RowAction(id: "editor.mask.invert", title: tr("Invert"), icon: "circle.righthalf.filled.inverse", on: l.invert) { layers.invert(l.id) })
                RowPill(item: RowAction(id: "editor.mask.brush", title: tr("Brush"), icon: "paintbrush.pointed") { layers.brush(true) })
            }
        }
    }

    private var parts: [RowPart] {
        let values = layers.shownDials.map { d in
            let v = layers.value(d), on = d == layers.dial
            return RowPart.value(ValueItem(id: "editor.\(d.id)", title: tr(d.title), text: d.scale.text(v, turning: on && model.dragging), spoken: d.text(v),
                                           selected: on, home: v == layers.home(d), pick: { layers.pick(d) }, reset: { layers.reset(d) }))
        }
        // The last of the part's row; its mask has no colours.
        guard layers.paints else { return values + (layers.onMask ? [] : [.value(model.colorsCell)]) }
        // Erasing isn't held back by an edge.
        let auto = layers.tip.auto && !layers.tip.erase
        return values + [.value(ValueItem(id: "editor.mask.auto", title: tr("Auto edge"), text: tr(auto ? "On" : "Off"), selected: false, home: !auto, opens: true,
                                          pick: { if !layers.tip.erase { layers.toggleAuto() } }))]
    }
}

/** On the photo while a part of it is edited: its values or its mask. */
struct PartSwitch: View {
    @ObservedObject var layers: LayerEditor

    var body: some View {
        SegmentBar(items: [.init(value: false, title: tr("Adjust"), id: "editor.part.adjust"), .init(value: true, title: tr("Mask"), id: "editor.part.mask")],
                   picked: layers.onMask, background: .black.opacity(0.8), onPick: { layers.show(mask: $0) })
            .environment(\.editorWide, false)
            .fixedSize()
    }
}

/** On the photo while a curve is open: the curves of RGB or those of Lab. */
struct CurveSwitch: View {
    @ObservedObject var tone: ToneEditor
    /** Has the values: the dots follow them. */
    @ObservedObject var model: PhotoEditorModel

    var body: some View {
        SegmentBar(items: [.init(value: false, title: "RGB", id: "editor.curves.rgb", edited: tone.hasCurves(lab: false)),
                           .init(value: true, title: "Lab", id: "editor.curves.lab", edited: tone.hasCurves(lab: true))],
                   picked: tone.lab, background: .black.opacity(0.8), width: 50, onPick: tone.show(lab:))
            .environment(\.editorWide, false)
            .fixedSize()
    }
}

/** On the photo while Levels or Curve is open: from one to the other. */
struct ToneSwitch: View {
    @ObservedObject var tone: ToneEditor

    var body: some View {
        SegmentBar(items: [.init(value: LightSection.curve, title: tr("Curve"), id: "editor.section.curve"),
                           .init(value: .levels, title: tr("Levels"), id: "editor.section.levels")],
                   picked: tone.section, background: .black.opacity(0.8), width: 66, onPick: tone.show)
            .environment(\.editorWide, false)
            .fixedSize()
    }
}

/** A word about something, once: how to see the photo as it was, what the layers' button is for. */
struct EditorTip: View {
    let icon: String
    let title: String
    let text: String
    let id: String
    let close: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 18)).foregroundStyle(.white.opacity(0.72)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(text).font(.system(size: 12)).foregroundStyle(.white.opacity(0.8))
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            CardClose(id: id, close: close)
        }
        .foregroundStyle(.white)
        .padding(.leading, 14)
        .padding(.vertical, 6)
        .background(NoticeColors.card, in: RoundedRectangle(cornerRadius: 12))
        .transition(.opacity)
    }
}

/** The cross of a card on the photo. */
struct CardClose: View {
    let id: String
    let close: () -> Void

    var body: some View {
        Button(action: close) {
            Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(tr("Close"))
        .accessibilityIdentifier(id)
    }
}
