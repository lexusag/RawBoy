import RawBoyEngine
import SwiftUI

/** The Retouch tab under the photo, or beside it: its parts, the values and their ruler, or what to do when there is no face. */
struct RetouchPanel: View {
    @ObservedObject var retouch: RetouchEditor
    @ObservedObject var model: PhotoEditorModel
    @Environment(\.editorWide) private var wide
    @Environment(\.editorNames) private var names

    var body: some View {
        if retouch.noFaces { nobody } else { values }
    }

    /** The words about it are on the photo (NoFaces). */
    private var nobody: some View {
        VStack(spacing: 0) {
            if wide { Spacer(minLength: 0) } else { Color.clear.frame(height: names) }
            RulerRow(layers: model.layers) { HStack(spacing: 8) { ways }.frame(maxHeight: .infinity) } right: { EmptyView() }
        }
    }

    @ViewBuilder private var ways: some View {
        button(tr("Select a face"), "editor.retouch.select") { retouch.add() }
        button(tr("Open Heal"), "editor.retouch.openHeal") { retouch.show(.heal) }
    }

    private func button(_ title: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .frame(maxWidth: 150, minHeight: 32)
                .background(EditorStyle.bar, in: Capsule())
                .frame(height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier(id)
    }

    private var values: some View {
        let d = retouch.dial, v = retouch.value(d)
        return ControlPanel(layers: model.layers, parts: parts, left: retouch.section == .heal ? nil : auto, enabled: retouch.canTurn) {
            ValueRuler(title: tr(d.title), spoken: retouch.shown(d) == nil ? tr("Mixed") : d.text(v, turning: false), scale: d, value: v, home: d.home,
                       range: RetouchDial.range, enabled: retouch.canTurn, begin: model.beginDrag, move: retouch.drag(to:), end: model.endDrag,
                       reset: { retouch.set(d, to: d.home) }, nudge: { retouch.nudge(up: $0) })
                .id(d)
        } right: {
            if retouch.section == .heal, retouch.selected != nil {
                RoundButton(icon: "trash", label: tr("Delete spot"), size: 36, action: retouch.delete)
                    .accessibilityIdentifier("editor.retouch.delete")
            } else {
                ResetValue(shown: retouch.shown(d) != d.home) { retouch.set(d, to: d.home) }
            }
        }
    }

    private var auto: RowAction { RowAction(id: "editor.retouch.auto", title: tr("Auto"), spoken: tr("Auto retouch"), icon: "wand.and.stars", round: true, action: retouch.auto) }

    private var parts: [RowPart] {
        retouch.section.dials.map { d in
            let v = retouch.shown(d), text = v.map { d.text($0, turning: false) } ?? tr("Mixed")
            return .value(ValueItem(id: "editor.retouch.\(d.rawValue)", title: tr(d.title), text: text, selected: d == retouch.dial, home: v == d.home,
                                    pick: { retouch.pick(d) }, reset: { retouch.set(d, to: d.home) }))
        }
    }
}

/** On the photo in Retouch: from part to part. */
struct RetouchSwitch: View {
    @ObservedObject var retouch: RetouchEditor
    /** Has the values: the dots follow them. */
    @ObservedObject var model: PhotoEditorModel

    var body: some View {
        SegmentBar(items: RetouchSection.allCases.map { .init(value: $0, title: tr($0.title), id: "editor.retouch.\($0.rawValue)", edited: retouch.isEdited($0)) },
                   picked: retouch.section, background: .black.opacity(0.8), onPick: retouch.show)
            .environment(\.editorWide, false)
            .fixedSize()
    }
}

/** On a photo without a face: what can be done about it. */
struct NoFaces: View {
    var body: some View {
        VStack(spacing: 4) {
            Text(tr("No faces found")).font(.system(size: 15, weight: .semibold))
            Text(tr("If there is one, tap it on the photo. Heal works on any photo."))
                .font(.system(size: 12)).foregroundStyle(.white.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(NoticeColors.card, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
        .allowsHitTesting(false)
    }
}

/** Over the photo's lower edge: whose values are turned, or how spots are healed. */
struct RetouchPills: View {
    @ObservedObject var retouch: RetouchEditor
    @ObservedObject var model: PhotoEditorModel
    /** The room there is. */
    let width: CGFloat

    var body: some View {
        VStack(spacing: 8) {
            if retouch.section == .heal {
                if retouch.spots.isEmpty, retouch.stroke.isEmpty {
                    Text(tr("Tap a blemish")).font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .frame(height: 32)
                        .background(NoticeColors.card, in: Capsule())
                        .allowsHitTesting(false)
                }
                SegmentBar(items: [.init(value: HealMode.heal, title: tr("Heal"), id: "editor.heal.heal"), .init(value: .clone, title: tr("Clone"), id: "editor.heal.clone")],
                           picked: retouch.mode, background: .black.opacity(0.8), width: 96, onPick: retouch.setMode)
                    .environment(\.editorWide, false)
            } else if !retouch.faces.isEmpty {
                row.frame(width: width).overlay(alignment: .trailing) {
                    RoundButton(icon: "eye", label: tr("Show the skin area"), on: retouch.showsArea, size: 40, action: retouch.toggleArea)
                        .accessibilityAddTraits(retouch.showsArea ? .isSelected : [])
                        .accessibilityIdentifier("editor.retouch.area")
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var row: some View {
        ViewThatFits(in: .horizontal) {
            faces
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) { faces }
                    .onChange(of: retouch.face) { _, id in if let id { withAnimation { scroll.scrollTo(id, anchor: .center) } } }
            }
        }
        .background { Capsule().fill(.black.opacity(0.8)).frame(height: 40) }
        .clipShape(Capsule())
        // The eye is beside it.
        .frame(maxWidth: max(width - 2 * 48, 88))
    }

    private var faces: some View {
        HStack(spacing: 0) {
            if retouch.faces.count > 1 {
                let on = retouch.face == nil
                Button { retouch.pick(face: nil) } label: {
                    Text(tr("All")).font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(on ? .black : .white)
                        .frame(width: 32, height: 32)
                        .background(on ? NoticeColors.lock : EditorStyle.button, in: Circle())
                        .frame(width: 40, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(tr("All faces"))
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("editor.face.all")
            }
            ForEach(Array(retouch.faces.enumerated()), id: \.element.id) { i, f in face(i, f) }
            Button(action: retouch.add) {
                Image(systemName: "plus").font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(retouch.adding ? .black : .white)
                    .frame(width: 32, height: 32)
                    .background(retouch.adding ? NoticeColors.lock : EditorStyle.button, in: Circle())
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(tr("Add a face"))
            .accessibilityAddTraits(retouch.adding ? .isSelected : [])
            .accessibilityIdentifier("editor.face.add")
        }
        .padding(.horizontal, 4)
    }

    private func face(_ i: Int, _ f: FaceRecord) -> some View {
        let on = retouch.face == f.id, own = retouch.hasOwn(f.id)
        return Button { retouch.tapped(face: f.id) } label: {
            ZStack {
                if let thumb = retouch.thumbs[f.id] {
                    Image(uiImage: thumb).resizable().scaledToFill()
                } else {
                    EditorStyle.button
                    Text("\(i + 1)").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                }
            }
            .frame(width: 32, height: 32)
            .clipShape(Circle())
            .overlay { Circle().strokeBorder(on ? NoticeColors.lock : .white.opacity(0.3), lineWidth: on ? 2 : 1) }
            .overlay(alignment: .bottomTrailing) {
                if own { Circle().fill(.white).frame(width: 7, height: 7).overlay { Circle().stroke(.black, lineWidth: 1.5) } }
            }
            .frame(width: 40, height: 44)
            .contentShape(Rectangle())
        }
        .id(f.id)
        .accessibilityLabel(tr("Face %s of %s", "\(i + 1)", "\(retouch.faces.count)"))
        .accessibilityValue(own ? tr("Edited") : "")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityHint(on ? tr("Tap again to look closer") : "")
        .accessibilityIdentifier("editor.face.\(i + 1)")
    }
}

/** On the photo: corners around the faces, or the healed spots with the selected one's source. */
struct RetouchMarks: View {
    @ObservedObject var retouch: RetouchEditor
    @ObservedObject var model: PhotoEditorModel

    var body: some View {
        Canvas { context, size in
            guard let place = model.retouchPlace else { return }
            if retouch.section == .heal { return spots(context, place) }
            if retouch.showsArea { for f in retouch.faces where retouch.face == nil || retouch.face == f.id { if let a = retouch.areas[f.id] { area(context, place, a) } } }
            frames(context, place)
        }
        // While a value is turned the skin is what to look at.
        .opacity(model.dragging && !(retouch.section == .heal) ? 0 : 1)
        .animation(.easeOut(duration: 0.15), value: model.dragging)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func area(_ context: GraphicsContext, _ place: RetouchPlace, _ a: FaceArea) {
        if let skin = a.skin {
            // Where the picture's corners lie on the photo as it is cut and turned.
            let r = a.rect, o = place.screen(SIMD2(Float(r.minX), Float(r.minY)))
            let x = place.screen(SIMD2(Float(r.maxX), Float(r.minY))), y = place.screen(SIMD2(Float(r.minX), Float(r.maxY)))
            var c = context
            c.concatenate(CGAffineTransform(a: x.x - o.x, b: x.y - o.y, c: y.x - o.x, d: y.y - o.y, tx: o.x, ty: o.y))
            c.draw(Image(decorative: skin, scale: 1), in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        func closed(_ points: [SIMD2<Float>]) -> Path {
            var path = Path()
            path.addLines(points.map(place.screen))
            path.closeSubpath()
            return path
        }
        if !a.outline.isEmpty { context.stroke(closed(a.outline), with: .color(.white), lineWidth: 1.5) }
        for f in a.features { context.stroke(closed(f), with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 1, dash: [3, 3])) }
    }

    private func frames(_ context: GraphicsContext, _ place: RetouchPlace) {
        // One face is known to be the one.
        guard retouch.faces.count > 1 || retouch.adding else { return }
        for f in retouch.faces {
            let r = place.screen(RetouchEditor.frame(f.place)), on = f.id == retouch.face || (retouch.face == nil && !retouch.adding)
            let arm = min(14, r.width / 3, r.height / 3)
            var corners = Path()
            for (x, dx) in [(r.minX, arm), (r.maxX, -arm)] {
                for (y, dy) in [(r.minY, arm), (r.maxY, -arm)] {
                    corners.move(to: CGPoint(x: x + dx, y: y))
                    corners.addLine(to: CGPoint(x: x, y: y))
                    corners.addLine(to: CGPoint(x: x, y: y + dy))
                }
            }
            let style = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
            context.stroke(corners, with: .color(.black.opacity(0.35)), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            context.stroke(corners, with: .color(on ? NoticeColors.lock : .white.opacity(0.9)), style: style)
        }
    }

    private func spots(_ context: GraphicsContext, _ place: RetouchPlace) {
        for s in retouch.spots where s.id != retouch.spot {
            let at = SIMD2(s.x, s.y), p = place.screen(at)
            circle(context, p, max(place.radius(s.radius, at: at), 3), .white.opacity(0.75), 1.5)
        }
        if let s = retouch.selected {
            let at = SIMD2(s.x, s.y), p = place.screen(at), r = max(place.radius(s.radius, at: at), 3)
            if !s.path.isEmpty { outline(context, [at] + stride(from: 0, to: s.path.count - 1, by: 2).map { SIMD2(s.path[$0], s.path[$0 + 1]) }, r, place, NoticeColors.lock.opacity(0.35)) }
            circle(context, p, r, NoticeColors.lock, 2)
            if let from = s.source, from.count == 2, !model.comparing {
                let q = place.screen(SIMD2(from[0], from[1])), d = hypot(q.x - p.x, q.y - p.y), big = max(r, 5)
                if d > r + big {
                    var line = Path()
                    line.move(to: CGPoint(x: p.x + (q.x - p.x) * r / d, y: p.y + (q.y - p.y) * r / d))
                    line.addLine(to: CGPoint(x: q.x - (q.x - p.x) * big / d, y: q.y - (q.y - p.y) * big / d))
                    context.stroke(line, with: .color(.white.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                circle(context, q, big, .white, 2)
            }
        }
        if let first = retouch.stroke.first {
            outline(context, retouch.stroke, max(place.radius(HealSpots.sizeRadius(retouch.brushSize), at: first), 3), place, .white.opacity(0.45))
        }
    }

    private func circle(_ context: GraphicsContext, _ p: CGPoint, _ r: CGFloat, _ color: Color, _ width: CGFloat) {
        let path = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        context.stroke(path, with: .color(.black.opacity(0.4)), lineWidth: width + 2)
        context.stroke(path, with: .color(color), lineWidth: width)
    }

    private func outline(_ context: GraphicsContext, _ points: [SIMD2<Float>], _ r: CGFloat, _ place: RetouchPlace, _ color: Color) {
        var path = Path()
        path.addLines(points.map(place.screen))
        if points.count == 1 { path.addLine(to: place.screen(points[0])) }
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: r * 2, lineCap: .round, lineJoin: .round))
    }
}
