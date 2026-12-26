import RawBoyEngine
import SwiftUI

/** The Look tab: the looks, or the effects over them. */
struct LookPanel: View {
    @ObservedObject var looks: LookEditor
    @ObservedObject var model: PhotoEditorModel

    var body: some View {
        switch looks.page {
        case .looks: FilmPanel(looks: looks, model: model)
        case .effects: EffectControls(looks: looks, model: model)
        case .frame: FrameControls(looks: looks, model: model)
        case .tone: EffectToneControls(looks: looks, model: model)
        }
    }
}

/** Every effect, on or off, and how strong. */
private struct EffectControls: View {
    @ObservedObject var looks: LookEditor
    @ObservedObject var model: PhotoEditorModel

    var body: some View {
        let e = looks.effect, on = looks.isOn(e), baked = looks.isBaked(e)
        ControlPanel(layers: model.layers, parts: PhotoEffect.allCases.map { .value(item($0)) }, back: model.back, enabled: model.canTurn) {
            if baked {
                RulerWords(tr("Already in this JPEG"))
            } else if let d = looks.dial(e) {
                let v = model.value(d)
                ValueRuler(title: tr(e.title), spoken: d.text(v), scale: d, value: v, home: model.home(d), range: model.range(d), enabled: model.canTurn,
                           begin: model.beginDrag, move: model.drag(to:), end: model.endDrag, reset: { model.reset(d) }, nudge: { model.nudge(d, up: $0) })
                    .id(d)
            } else if e == .leak {
                let v = looks.leak
                ValueRuler(title: tr(e.title), spoken: StrengthScale().text(v, turning: false), scale: StrengthScale(), value: v, home: looks.homeLeak,
                           range: StrengthScale.range, enabled: model.photo != nil, begin: model.beginDrag, move: looks.turnLeak(to:), end: model.endDrag,
                           reset: { looks.setLeak(looks.homeLeak) }, nudge: { looks.setLeak(v + ($0 ? 5 : -5)) })
                    .id(e)
                    .opacity(on || v == 0 ? 1 : 0.4)
            } else {
                RulerWords(tr(e == .tone ? "Light and color over the finished look" : "A film frame or the date"))
            }
        } right: {
            if baked {
                EmptyView()
            } else if let d = looks.dial(e) {
                ResetValue(shown: !model.isHome(d)) { model.reset(d) }
            } else if e == .leak {
                ResetValue(shown: on && looks.leak != looks.homeLeak) { looks.setLeak(looks.homeLeak) }
            }
        } pinned: {
            if !baked {
                if e == .leak { RowPill(item: RowAction(id: "editor.leak.another", title: tr("Another"), spoken: tr("Another light leak"), action: looks.anotherLeak)) }
                RoundButton(icon: on ? "eye" : "eye.slash", label: tr(e.title), enabled: e != .tone || !looks.finish.isEmpty, on: on, size: 36) { looks.toggle(e) }
                    .accessibilityValue(tr(on ? "On" : "Off"))
                    .accessibilityIdentifier("editor.effect.eye")
            }
        }
    }

    private func item(_ e: PhotoEffect) -> ValueItem {
        let on = looks.isOn(e), selected = e == looks.effect, dial = looks.dial(e)
        var text = tr("Off"), spoken: String?
        if looks.isBaked(e) {
            text = tr("In photo")
        } else if on {
            if let dial {
                text = dial.text(model.value(dial), turning: selected && model.dragging)
                spoken = dial.text(model.value(dial))
            } else {
                text = e == .leak ? StrengthScale().text(looks.leak, turning: selected && model.dragging) : tr(e == .tone ? "On" : looks.frame == .dateStamp ? "Date" : "Film")
            }
        }
        // What only opens something has nothing to put back.
        let opens = looks.isBaked(e) || dial == nil && e != .leak
        return ValueItem(id: "editor.effect.\(e.rawValue)", title: tr(e.title), text: text, spoken: spoken, selected: selected, home: !on, opens: opens, pick: { looks.pick(e) },
                         reset: { if let dial { model.reset(dial) } else { looks.setLeak(looks.homeLeak) } })
    }
}

/** Frame, one of the effects: a film's edge or the date, made the way the camera is set up. */
private struct FrameControls: View {
    @ObservedObject var looks: LookEditor
    @ObservedObject var model: PhotoEditorModel

    var body: some View {
        ControlPanel(layers: model.layers, parts: [.none, film, .dateStamp].map { .value(item($0)) }, back: model.back, enabled: model.canTurn) {
            RulerWords(tr("The camera's settings choose how it looks"))
        } right: {
            EmptyView()
        } pinned: {
            EmptyView()
        }
    }

    /** The one on the photo, else the camera's. */
    private var film: PhotoFrame { looks.frame == .none || looks.frame == .dateStamp ? looks.usualFrame : looks.frame }

    private func item(_ kind: PhotoFrame) -> ValueItem {
        let on = looks.frame == kind
        return ValueItem(id: "editor.frame.\(kind == .none ? "none" : kind == .dateStamp ? "date" : "film")",
                         title: tr(kind == .none ? "None" : kind == .dateStamp ? "Date stamp" : "Film frame"), text: on ? "✓" : "", spoken: tr(on ? "On" : "Off"),
                         selected: on, home: !on, opens: true, pick: { looks.set(frame: kind) })
    }
}

/** Tone, the last of the effects: light and colour over the finished look. */
private struct EffectToneControls: View {
    @ObservedObject var looks: LookEditor
    @ObservedObject var model: PhotoEditorModel

    var body: some View {
        let d = looks.finishDial, v = d.value(looks.finish)
        ControlPanel(layers: model.layers, parts: FinishDial.allCases.map { d in
            let v = d.value(looks.finish), on = d == looks.finishDial
            return .value(ValueItem(id: "editor.finish.\(d.rawValue)", title: tr(d.title), text: d.text(v, turning: on && model.dragging),
                                    spoken: d.text(v, turning: false), selected: on, home: v == 0, pick: { looks.pick(d) }, reset: { looks.set(d, to: 0) }))
        }, back: model.back, enabled: model.canTurn) {
            ValueRuler(title: tr(d.title), spoken: d.text(v, turning: false), scale: d, value: v, home: 0, range: d.range, enabled: model.photo != nil,
                       begin: model.beginDrag, move: looks.turnFinish(to:), end: model.endDrag, reset: { looks.set(d, to: 0) },
                       nudge: { looks.set(d, to: v + ($0 ? d.nudge : -d.nudge)) })
                .id(d)
                // Switched off it can still be turned, which switches it on.
                .opacity(looks.finish.on || looks.finish.isEmpty ? 1 : 0.4)
        } right: {
            ResetValue(shown: v != 0) { looks.set(d, to: 0) }
        } pinned: {
            // Only when there is something to reset: it takes the place of a value.
            if !looks.finish.isEmpty { RowPill(item: RowAction(id: "editor.finish.reset", title: tr("Reset"), action: looks.resetFinish)) }
            CurvePill(tone: model.tone)
        }
    }
}

/** In the ruler's place where there is nothing to turn. */
struct RulerWords: View {
    private let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(.white.opacity(0.72))
            .multilineTextAlignment(.center)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/** The films, each with the photo as it would be, and the strength of the one picked. */
private struct FilmPanel: View {
    @ObservedObject var looks: LookEditor
    @ObservedObject var model: PhotoEditorModel
    @Environment(\.editorWide) private var wide
    @Environment(\.editorNames) private var names
    @Environment(\.editorCovered) private var covered

    var body: some View {
        VStack(spacing: wide ? 8 : 0) {
            FilmCards(looks: looks, model: model, thumbs: looks.thumbs)
                .frame(height: wide ? nil : names)
                .frame(maxHeight: wide ? .infinity : nil)
                .modifier(Covered(covered: covered))
            RulerRow(layers: model.layers, label: looks.strength == nil ? nil : tr("Strength")) { ruler } right: {
                HStack(spacing: 4) {
                    RowPill(item: RowAction(id: "editor.effects", title: tr("Effects"), arrow: .into, edited: PhotoEffect.allCases.contains(where: looks.isChanged)) { looks.show(.effects) })
                    // Under the photo there is room for one: a double tap on the ruler puts the strength back.
                    if wide { ResetValue(shown: looks.strength.map { $0 != looks.homeStrength } ?? false) { looks.setStrength(looks.homeStrength) } }
                }
                .padding(.trailing, wide ? 0 : 8)
            }
        }
        .opacity(model.canTurn ? 1 : 0.4)
    }

    @ViewBuilder private var ruler: some View {
        if let strength = looks.strength {
            ValueRuler(title: tr("Strength"), spoken: StrengthScale().text(strength, turning: false), scale: StrengthScale(), value: strength,
                       home: looks.homeStrength, range: StrengthScale.range, enabled: model.photo != nil, begin: looks.beginStrength,
                       move: looks.turnStrength(to:), end: looks.endStrength, reset: { looks.setStrength(looks.homeStrength) },
                       nudge: { looks.setStrength(strength + ($0 ? 5 : -5)) })
        } else {
            RulerWords(tr("Choose a look to set its strength"))
        }
    }
}

private struct FilmCards: View {
    @ObservedObject var looks: LookEditor
    @ObservedObject var model: PhotoEditorModel
    @ObservedObject var thumbs: LookThumbs
    @Environment(\.editorWide) private var wide
    @Environment(\.editorNames) private var names
    /** With the name under it a card fills the room between the photo and the ruler. */
    private var side: CGFloat { wide || names > 70 ? 64 : 42 }

    /** The photo's own film is As shot, not a second card. */
    private var cards: [LookCard] {
        let own = model.photo?.looks.shotLook
        return LookCard.all.filter { $0.pick == nil || !($0.pick?.same(look: own) ?? false) }
    }

    var body: some View {
        let picked = cards.first(where: looks.isPicked)?.id
        ScrollViewReader { scroll in
            Group {
                if wide {
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 8) { all }
                    }
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 0) { all }.padding(.horizontal, 10)
                    }
                }
            }
            .onChange(of: picked, initial: true) { _, id in
                if let id { withAnimation(.smooth(duration: 0.28)) { scroll.scrollTo(id, anchor: .center) } }
            }
        }
    }

    private var all: some View {
        ForEach(cards) { c in
            card(c).id(c.id)
                .onAppear { thumbs.want(c, owner: model) }
                .onDisappear { thumbs.leave(c) }
                .onChange(of: model.photo?.key) { _, _ in thumbs.want(c, owner: model) }
        }
    }

    private func card(_ c: LookCard) -> some View {
        let on = looks.isPicked(c)
        return Button { looks.pick(c) } label: {
            VStack(spacing: wide ? 6 : 2) {
                ZStack {
                    EditorStyle.bar
                    if let image = thumbs.images[c.id] {
                        Image(uiImage: image).resizable().scaledToFill().frame(width: side, height: side).transition(.opacity)
                    }
                }
                .frame(width: side, height: side)
                .overlay(alignment: .bottom) {
                    if c.pick == nil, looks.isLookBaked {
                        Text(tr("In photo")).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
                            .frame(maxWidth: .infinity, minHeight: 15)
                            .background(.black.opacity(0.72))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay { if on { RoundedRectangle(cornerRadius: 10).strokeBorder(NoticeColors.lock, lineWidth: 2.5) } }
                .animation(.easeOut(duration: 0.15), value: thumbs.images[c.id] == nil)
                Text(tr(c.title)).font(.system(size: 11, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? NoticeColors.lock : .white.opacity(0.72))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: wide ? 66 : 74, height: 16)
            }
            .frame(width: wide ? 68 : 76)
            .contentShape(Rectangle())
            .overlay(alignment: .leading) {
                if c.starts, !wide { Capsule().fill(.white.opacity(0.28)).frame(width: 1.5, height: 40).offset(x: -1, y: -11) }
            }
        }
        .accessibilityLabel(tr(c.pick?.look.name ?? c.title))
        .accessibilityValue(c.pick == nil && looks.isLookBaked ? tr("In photo") : "")
        .accessibilityHint(c.pick?.look.note.map { tr($0) } ?? "")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("editor.film.\(c.id)")
    }
}

/** The Crop tab: shape, turn and mirror, then the angle and the tilts. */
struct CropPanel: View {
    @ObservedObject var crop: CropEditor
    @ObservedObject var model: PhotoEditorModel

    var body: some View {
        let d = crop.dial, v = crop.value(d)
        ControlPanel(layers: model.layers, parts: parts, enabled: model.canTurn) {
            ValueRuler(title: tr(d.title), spoken: d.text(v, turning: false), scale: d, value: v, home: 0, range: d.range, enabled: model.photo != nil,
                       begin: model.beginDrag, move: crop.turn(to:), end: model.endDrag, reset: { crop.set(d, to: 0) },
                       nudge: { crop.set(d, to: v + ($0 ? d.nudge : -d.nudge)) })
                .id(d)
        } right: {
            ResetValue(shown: v != 0) { crop.set(d, to: 0) }
        }
    }

    private var parts: [RowPart] {
        CropDial.allCases.map { d in
            let v = crop.value(d)
            return .value(ValueItem(id: "editor.crop.\(d.rawValue)", title: tr(d.title), text: d.text(v, turning: false), selected: d == crop.dial, home: v == 0,
                                    pick: { crop.pick(d) }, reset: { crop.set(d, to: 0) }))
        } + [
            .line("turns"), .menu("aspect", AnyView(shapes)),
            .action(RowAction(id: "editor.crop.rotate", title: tr("Rotate"), spoken: tr("Rotate 90°"), icon: "rotate.right", action: crop.rotate)),
            .action(RowAction(id: "editor.crop.flip", title: tr("Flip"), icon: "arrow.left.and.right.righttriangle.left.righttriangle.right", action: crop.flip)),
        ]
    }

    private var shapes: some View {
        Menu {
            ForEach(CropEditor.aspects, id: \.self) { a in
                Button { crop.set(a) } label: {
                    if a == crop.aspect { Label(tr(a.label(portrait: crop.portrait)), systemImage: "checkmark") } else { Text(tr(a.label(portrait: crop.portrait))) }
                }
            }
            if ![.free, .square].contains(crop.aspect) {
                Divider()
                Button { crop.turnShape() } label: {
                    Label(tr(crop.portrait ? "Horizontal shape" : "Vertical shape"), systemImage: crop.portrait ? "rectangle" : "rectangle.portrait")
                }
            }
        } label: {
            Text(crop.aspect == .free ? tr("Aspect") : tr(crop.aspect.label(portrait: crop.portrait))).modifier(PillLook())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(tr("Aspect ratio"))
        .accessibilityIdentifier("editor.crop.aspect")
    }
}
