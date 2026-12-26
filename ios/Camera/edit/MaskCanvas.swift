import RawBoyEngine
import SwiftUI
import UIKit

/** The outlines and handles of the mask being edited, of all the masks when they are moved, and the brush (design page 37). */
struct MaskOutlines: View {
    @ObservedObject var layers: LayerEditor
    /** Has the masks and the zoom: drawn again with each of them. */
    @ObservedObject var model: PhotoEditorModel
    /** Screen pixels of a point. */
    let unit: CGFloat

    var body: some View {
        Canvas { context, _ in
            guard let place = model.maskPlace else { return }
            let corners = place.corners
            func point(_ p: SIMD2<Double>) -> CGPoint { CGPoint(x: p.x / unit, y: p.y / unit) }
            func outline(_ l: MaskLayer, _ alpha: Double) {
                for o in place.math.outlines(l, corners: corners) { draw(o, alpha) }
            }
            func draw(_ o: MaskMath.Outline, _ alpha: Double) {
                guard let first = o.points.first else { return }
                var path = Path()
                path.move(to: point(place.screen(first)))
                for p in o.points.dropFirst() { path.addLine(to: point(place.screen(p))) }
                // A dab is a stroke that went nowhere.
                if o.points.count == 1 { path.addLine(to: point(place.screen(first))) }
                let dash: [CGFloat] = o.dashed ? [5, 5] : [], a = alpha * (o.faint ? 0.55 : 1)
                context.stroke(path, with: .color(.black.opacity(0.35 * a)), style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round, dash: dash))
                context.stroke(path, with: .color(.white.opacity(a)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round, dash: dash))
            }
            func dot(_ at: CGPoint, _ r: CGFloat = 7) {
                let shape = Path(ellipseIn: CGRect(x: at.x - r, y: at.y - r, width: 2 * r, height: 2 * r))
                context.fill(shape, with: .color(.white))
                context.stroke(shape, with: .color(.black), lineWidth: 1.5)
            }
            if layers.movingAll {
                let move = layers.paintMove
                for l in model.params.masks where l.enabled {
                    if LayerKind(l) != .brush { outline(l, 0.75) }
                    for o in place.math.painted(l) { draw(.init(points: o.points.map { move($0) }, faint: true), 0.75) }
                }
                if let all = place.math.middle(model.params.masks.map { move.isNone ? $0 : place.math.placed($0, move) }) { dot(point(place.screen(all)), 9) }
            } else if layers.pasted ?? 0 > 0, model.tab != .crop {
                for l in model.params.masks where l.enabled { outline(l, 0.75) }
            } else if layers.hasHandles, let l = layers.layer {
                outline(l, 1)
                for (grip, at) in place.handles(l, unit: unit) { handle(context, grip, point(at), l, place) }
                if layers.shownMask != nil { tags(context, l, place, corners) }
            }
            if let at = layers.brushAt {
                let r = place.radius(layers.tip.radius(zoom: place.zoom), at: place.image(at)) / unit, c = point(at)
                let ring = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
                context.stroke(ring, with: .color(.black.opacity(0.5)), lineWidth: 3)
                context.stroke(ring, with: .color(.white), lineWidth: 1.5)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /** A white disc with what it does; the one under the finger in a yellow ring. */
    private func handle(_ context: GraphicsContext, _ grip: MaskGrip, _ at: CGPoint, _ l: MaskLayer, _ place: MaskPlace) {
        let shape = Path(ellipseIn: CGRect(x: at.x - 15, y: at.y - 15, width: 30, height: 30))
        if layers.held == grip {
            let ring = Path(ellipseIn: CGRect(x: at.x - 21, y: at.y - 21, width: 42, height: 42))
            context.fill(ring, with: .color(NoticeColors.lock.opacity(0.35)))
            context.stroke(ring, with: .color(NoticeColors.lock), lineWidth: 2)
        }
        context.fill(shape, with: .color(.white))
        context.stroke(shape, with: .color(.black.opacity(0.6)), lineWidth: 1)
        var c = context
        c.translateBy(x: at.x, y: at.y)
        let icon: String
        switch grip {
        case .all: icon = "plus"
        case .turn: icon = "arrow.counterclockwise"
        case .start, .end, .side:
            icon = "chevron.up.chevron.down"
            // Its arrows point the way the edge goes.
            if let way = way(grip, l, place) { c.rotate(by: .radians(atan2(way.y, way.x) + .pi / 2)) }
        }
        c.draw(Text(Image(systemName: icon)).font(.system(size: 13, weight: .bold)).foregroundColor(.black), at: .zero)
    }

    private func way(_ grip: MaskGrip, _ l: MaskLayer, _ place: MaskPlace) -> SIMD2<Double>? {
        if let g = place.math.line(l) { return place.screen(g.end) - place.screen(g.start) }
        guard case let .side(i) = grip, let e = place.math.ellipse(l) else { return nil }
        return (i % 2 == 0 ? place.screen(e.at(1, 0)) : place.screen(e.at(0, 1))) - place.screen(e.centre)
    }

    /** On a gradient's two lines: which side is which. */
    private func tags(_ context: GraphicsContext, _ l: MaskLayer, _ place: MaskPlace, _ corners: [SIMD2<Double>]) {
        let lines = place.math.outlines(l, corners: corners)
        guard let g = place.math.line(l), let full = lines.first, let none = lines.last else { return }
        let out = place.screen(g.end) - place.screen(g.start), length = max(hypot(out.x, out.y), 1)
        for (line, name, side) in [(full, l.invert ? "No effect" : "Full effect", -1.0), (none, l.invert ? "Full effect" : "No effect", 1.0)] {
            // At the line's left end, on its outer side.
            guard let end = line.points.map(place.screen).filter(place.isSeen).min(by: { $0.x < $1.x }) else { continue }
            let text = context.resolve(Text(tr(name)).font(.system(size: 11, weight: .semibold)).foregroundColor(.white))
            let size = text.measure(in: CGSize(width: 200, height: 40)), w = size.width + 16, h: CGFloat = 20
            let half = SIMD2<Double>(Double(w / 2 + 6) * unit, Double(h / 2 + 4) * unit)
            let away: SIMD2<Double> = out * (side * 18 * unit / length)
            let mid = place.clamped(end + away + SIMD2<Double>(half.x, 0), half: half)
            let at = CGPoint(x: mid.x / unit, y: mid.y / unit)
            context.fill(Path(roundedRect: CGRect(x: at.x - w / 2, y: at.y - h / 2, width: w, height: h), cornerRadius: h / 2), with: .color(.black.opacity(0.8)))
            context.draw(text, at: at)
        }
    }
}

/** The other local edits, each where it is: a tap picks it. */
struct MaskPins: View {
    @ObservedObject var layers: LayerEditor
    /** Has the masks and the zoom. */
    @ObservedObject var model: PhotoEditorModel
    let unit: CGFloat

    var body: some View {
        if layers.showsPins, let place = model.maskPlace {
            ZStack {
                ForEach(pins(place), id: \.layer.id) { pin($0.layer).position($0.at) }
            }
        }
    }

    /** Never two in one place, nor one under a handle: the list has them all. */
    private func pins(_ place: MaskPlace) -> [(layer: MaskLayer, at: CGPoint)] {
        func point(_ p: SIMD2<Double>) -> CGPoint { CGPoint(x: p.x / unit, y: p.y / unit) }
        var taken = layers.hasHandles ? layers.layer.map { place.handles($0, unit: unit).map { point($0.at) } } ?? [] : []
        var out: [(layer: MaskLayer, at: CGPoint)] = []
        for l in layers.layers.reversed() where l.enabled && l.id != layers.layer?.id {
            guard let p = place.math.place(l).map(place.screen), place.isSeen(p) else { continue }
            let at = point(place.inside(p, unit: unit))
            guard !taken.contains(where: { hypot($0.x - at.x, $0.y - at.y) < 34 }) else { continue }
            taken.append(at)
            out.append((l, at))
        }
        return out
    }

    private func pin(_ l: MaskLayer) -> some View {
        Button { layers.edit(l.id) } label: {
            Circle().fill(.black.opacity(0.75)).frame(width: 22, height: 22)
                .overlay { Circle().strokeBorder(.white, lineWidth: 2) }
                .overlay { Circle().fill(.white).frame(width: 6, height: 6) }
                .overlay(alignment: .top) {
                    Text(l.name).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .frame(height: 18)
                        .background(.black.opacity(0.8), in: Capsule())
                        .fixedSize()
                        .offset(y: 27)
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(l.name)
        .accessibilityIdentifier("editor.pin")
    }
}

/**
 * Fingers on the photo while they belong to the masks: on a handle, painting, or moving all of them. The others go to the photo itself
 * (PictureTouches), also two that turn the one mask. Raw touches: a stroke has to start where the finger came down, and stop being one when a second
 * finger joins.
 */
struct MaskTouches: UIViewRepresentable {
    let model: PhotoEditorModel
    let unit: CGFloat

    func makeUIView(context: Context) -> Surface { Surface(model, Double(unit)) }
    func updateUIView(_ view: Surface, context: Context) {}

    final class Surface: UIView {
        private enum Doing {
            case nothing
            /** Down, and not yet clear what for. */
            case waiting
            case mask, zooming
            /** Until every finger is up. */
            case over
        }

        private let model: PhotoEditorModel
        private var layers: LayerEditor { model.layers }
        private let unit: Double
        private var fingers: [UITouch] = []
        private var doing = Doing.nothing
        private var down = SIMD2<Double>(0, 0)
        private var last: (middle: SIMD2<Double>, apart: Double) = (.zero, 0)
        /** A tap that paints a dab unless a second one makes it a double tap. */
        private var dab: (item: DispatchWorkItem, at: SIMD2<Double>)?
        private var began: TimeInterval = 0
        private var tapped: (at: SIMD2<Double>, time: TimeInterval)?

        init(_ model: PhotoEditorModel, _ unit: Double) {
            self.model = model
            self.unit = unit
            super.init(frame: .zero)
            backgroundColor = .clear
            isMultipleTouchEnabled = true
        }

        required init?(coder: NSCoder) { fatalError("not from a nib") }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            super.point(inside: point, with: event) && layers.grabs(SIMD2(point.x * unit, point.y * unit), unit: unit)
        }

        private func at(_ t: UITouch) -> SIMD2<Double> {
            let p = t.location(in: self)
            return SIMD2(p.x * unit, p.y * unit)
        }

        private func pair() -> (middle: SIMD2<Double>, apart: Double) {
            let a = at(fingers[0]), b = at(fingers[1])
            return ((a + b) / 2, max(hypot(b.x - a.x, b.y - a.y), 1))
        }

        private func later(_ seconds: Double, _ work: @escaping () -> Void) -> DispatchWorkItem {
            let item = DispatchWorkItem(block: work)
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
            return item
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            for t in touches where fingers.count < 2 {
                fingers.append(t)
                if fingers.count == 1 { first(at(t)) } else { second() }
            }
        }

        private func first(_ p: SIMD2<Double>) {
            guard doing == .nothing else { return }
            down = p
            began = ProcessInfo.processInfo.systemUptime
            // The mask shows as soon as its handle is touched.
            doing = layers.paints || layers.movingAll ? .waiting : layers.touch(p, unit: unit) ? .mask : .over
        }

        private func second() {
            // The first of two fingers may start a stroke before the other one lands: they came to zoom.
            if doing == .mask, layers.paints, ProcessInfo.processInfo.systemUptime - began < 0.2 {
                layers.abandon()
                doing = .waiting
            }
            guard doing == .waiting else { return }
            if layers.touch(at(fingers[0]), at(fingers[1])) {
                doing = .mask
            } else {
                doing = .zooming
                last = pair()
            }
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let finger = fingers.first else { return }
            let p = at(finger)
            if doing == .waiting, hypot(p.x - down.x, p.y - down.y) > 4 * unit {
                paintDab()
                doing = layers.touch(down, unit: unit) ? .mask : .over
            }
            switch doing {
            case .mask: layers.drag(p, fingers.count > 1 ? at(fingers[1]) : nil)
            case .zooming where fingers.count > 1:
                let now = pair()
                model.pinch(Float(now.middle.x), Float(now.middle.y), factor: Float(now.apart / last.apart))
                model.pan(Float(now.middle.x - last.middle.x), Float(now.middle.y - last.middle.y))
                last = now
            default: break
            }
        }

        /** The dab of the tap before, if it still waits to know whether it was half a double tap. */
        private func paintDab() {
            guard let dab else { return }
            self.dab = nil
            dab.item.cancel()
            if layers.paints, layers.touch(dab.at, unit: unit) { layers.lift() }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { up(touches, cancelled: false) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { up(touches, cancelled: true) }

        private func up(_ touches: Set<UITouch>, cancelled: Bool) {
            let was = fingers.count
            fingers.removeAll { touches.contains($0) }
            guard fingers.count < was else { return }
            switch doing {
            case .mask: layers.lift()
            case .waiting: if !cancelled { tap() }
            default: break
            }
            doing = fingers.isEmpty ? .nothing : .over
        }

        private func tap() {
            let now = ProcessInfo.processInfo.systemUptime, p = down
            if let tapped, now - tapped.time < 0.35, hypot(p.x - tapped.at.x, p.y - tapped.at.y) < 40 * unit {
                self.tapped = nil
                dab?.item.cancel()
                dab = nil
                return model.toggleZoom(Float(p.x), Float(p.y))
            }
            tapped = (p, now)
            guard layers.paints else { return }
            paintDab()
            // Once a finger is on its way, that stroke paints the dab first.
            dab = (later(0.3) { [weak self] in self?.paintDab() }, p)
        }

        /** Gone under the fingers (undo took the layer away, another section): whatever they did ends all the same. */
        override func willMove(toWindow window: UIWindow?) {
            super.willMove(toWindow: window)
            guard window == nil else { return }
            dab?.item.cancel()
            dab = nil
            if doing == .mask { layers.lift() }
            fingers = []
            doing = .nothing
        }
    }
}
