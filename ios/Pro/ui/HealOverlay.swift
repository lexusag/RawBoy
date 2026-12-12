import RawBoyEngine
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/** A new point on a stroke once the pointer moved this fraction of the brush radius. */
private let healStep: CGFloat = 0.2

/** What the overlay asks of the editor. */
struct HealOverlayActions {
    let onSelect: (String?) -> Void
    let onPickSource: (_ x: Float, _ y: Float) -> Void
    /** A click or the start of a drag: a new spot at (x, y) image fractions; the id it got, nil when full. */
    let onBegin: (_ x: Float, _ y: Float) -> String?
    /** The stroke grows by flat x, y image fractions. */
    let onExtend: (String, [Float]) -> Void
    let onEnd: () -> Void
    /** The selected stroke's source circle was dragged to (x, y). */
    let onSource: (String, Float, Float) -> Void
    /** An existing stroke was dragged on canvas by image-fraction delta (dx, dy). */
    let onMove: (String, Float, Float) -> Void
    /** A pan (view pixels) while Space is held. */
    let onPan: (Float, Float) -> Void
    /** A pinch: zoom by factor around (x, y), view pixels. */
    var onZoom: (Float, Float, Float) -> Void = { _, _, _ in }
    /** A second finger landed while a stroke was painted (iOS, whenever it lands): drop the stroke, the two fingers pan and pinch. */
    var onCancel: (String) -> Void = { _ in }
}

/**
 * Pro Healing & Clone canvas overlay (port of web's HealOverlay):
 * - Click or drag on empty space to heal/clone a continuous stroke;
 * - Option+click on macOS to sample a source anchor directly on the photo;
 * - Click an existing spot pin to select it, drag it to move, or drag its dashed source circle to adjust donor;
 * - Synchronized live source reticle while hovering in Manual Source / Clone mode;
 * - Pin visibility modes (.auto / .always / .hidden, shortcut H) so outlines never obscure repaired pixels.
 */
struct HealOverlay: View {
    let lens: LensTransform
    let spots: [HealSpot]
    let selectedId: String?
    let resolvedSources: [String: [Float]]
    let brush: HealBrush
    let pinVisibility: HealPinVisibility
    let frame: Int
    let zoomCenter: (Float, Float)?
    var zoomScale: Float = 1
    var zoomFrame = 0
    var pickingSource = false
    let actions: HealOverlayActions
    /** Space is held: a drag pans the zoomed photo (RawBoy Desktop). */
    var panning: () -> Bool = { false }

    @Environment(\.displayScale) private var scale
    @State private var hover: CGPoint?
    private enum Drag { case paint(String), source(String), move(String), pan, pick }
    @State private var drag: Drag?
    @State private var last = CGPoint.zero
    @State private var panLast = CGSize.zero
    #if !canImport(UIKit)
    @State private var pinchLast: CGFloat?
    /** True while the button is down; resets by itself when the system cancels the drag (onEnded isn't called then). */
    @GestureState private var touching = false
    #endif

    private static let grab: CGFloat = 14

    private var optionHeld: Bool {
        #if os(macOS)
        return NSEvent.modifierFlags.contains(.option)
        #else
        return false
        #endif
    }

    private func geometry(_ size: CGSize) -> MaskGeometry {
        MaskGeometry(lens: lens, viewW: Int(size.width * scale), viewH: Int(size.height * scale), frame: frame,
                     zoomCenter: zoomCenter, zoomScale: zoomScale, zoomFrame: zoomFrame)
    }

    private func screenRadius(_ g: MaskGeometry, _ x: CGFloat, _ y: CGFloat, _ radius: Float) -> CGFloat {
        let a = g.toScreen(x, y)
        let b = g.toScreen(x + CGFloat(radius) * g.long, y)
        return max(hypot(a.x - b.x, a.y - b.y), 3)
    }

    private func fraction(_ g: MaskGeometry, _ img: CGPoint) -> (Float, Float) {
        (Float(img.x / g.w).clamped(0, 1), Float(img.y / g.h).clamped(0, 1))
    }

    private func effectiveSource(_ s: HealSpot) -> [Float]? {
        s.source ?? resolvedSources[s.id]
    }

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in draw(ctx, geometry(size)) }
                .contentShape(Rectangle())
                #if canImport(UIKit)
                // Fingers are counted in UIKit (as the masks' touch layer does): a SwiftUI drag + pinch only learns of the
                // second finger once it has moved, which left a stroke whenever the pinch started slowly.
                .overlay(HealTouchLayer(
                    onDown: { p in changed(at: p, translation: .zero, geo.size) },
                    onMove: { p, t in changed(at: p, translation: t, geo.size) },
                    onUp: { ended() },
                    onSecondFinger: {
                        // The stroke in progress was the start of a pinch: drop it (history step and all). A mark being
                        // dragged just stops: two fingers never move it.
                        if case let .paint(id) = drag { actions.onCancel(id) }
                        drag = nil
                    },
                    onPan: { dx, dy in actions.onPan(Float(dx * scale), Float(dy * scale)) },
                    onZoom: { x, y, f in actions.onZoom(Float(x * scale), Float(y * scale), Float(f)) }))
                #else
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($touching) { _, state, _ in state = true }
                    .onChanged { v in changed(at: v.location, translation: v.translation, geo.size) }
                    .onEnded { _ in ended() })
                .onChange(of: touching) { _, down in if !down { ended() } }
                .simultaneousGesture(MagnifyGesture()
                    .onChanged { v in
                        let factor = v.magnification / (pinchLast ?? 1)
                        pinchLast = v.magnification
                        actions.onZoom(Float(v.startLocation.x * scale), Float(v.startLocation.y * scale), Float(factor))
                    }
                    .onEnded { _ in pinchLast = nil })
                #endif
                .onContinuousHover { phase in
                    switch phase {
                    case let .active(p): hover = p
                    case .ended: hover = nil
                    }
                }
        }
    }

    private func draw(_ ctx: GraphicsContext, _ g: MaskGeometry) {
        func ring(_ c: CGPoint, _ r: CGFloat, width: CGFloat, alpha: Double, dashed: Bool = false, tint: Color = .white) {
            let rect = CGRect(x: c.x / scale - r / scale, y: c.y / scale - r / scale, width: 2 * r / scale, height: 2 * r / scale)
            let dash: [CGFloat] = dashed ? [5, 4] : []
            ctx.stroke(Path(ellipseIn: rect), with: .color(.black.opacity(0.5 * alpha)), style: StrokeStyle(lineWidth: width + 1.5, dash: dash))
            ctx.stroke(Path(ellipseIn: rect), with: .color(tint.opacity(alpha)), style: StrokeStyle(lineWidth: width, dash: dash))
        }
        #if os(macOS)
        let showPins = pinVisibility == .always || (pinVisibility == .auto && hover != nil)
        #else
        let showPins = pinVisibility == .always || (pinVisibility == .auto && drag == nil)
        #endif
        let paintingId: String? = if case let .paint(id) = drag { id } else { nil }

        for s in spots {
            let selected = s.id == selectedId
            let live = s.id == paintingId
            if !live && pinVisibility == .hidden { continue }
            if !live && !showPins && !selected { continue }
            let alpha = selected ? 1.0 : 0.65
            var pts = [(CGFloat(s.x) * g.w, CGFloat(s.y) * g.h)]
            var i = 0
            while i + 1 < s.path.count {
                pts.append((CGFloat(s.path[i]) * g.w, CGFloat(s.path[i + 1]) * g.h))
                i += 2
            }
            let r = screenRadius(g, pts[0].0, pts[0].1, s.radius)
            let anchor = g.toScreen(pts[0].0, pts[0].1)
            let showOutline = live || selected || pinVisibility == .always

            if showOutline {
                if pts.count > 1 {
                    var path = Path()
                    path.addLines(pts.map { let p = g.toScreen($0.0, $0.1); return CGPoint(x: p.x / scale, y: p.y / scale) })
                    let fill: Color = live ? .red.opacity(0.42) : .white.opacity(0.18 * alpha)
                    ctx.stroke(path, with: .color(fill),
                               style: StrokeStyle(lineWidth: max(1, 2 * r / scale), lineCap: .round, lineJoin: .round))
                }
                for (k, p) in pts.enumerated() where k == 0 || k == pts.count - 1 {
                    ring(g.toScreen(p.0, p.1), r, width: selected ? 1.6 : 1, alpha: alpha)
                }
            }
            if showPins && !live {
                let pinR: CGFloat = selected ? 4.2 : 3.0
                let pinRect = CGRect(x: anchor.x / scale - pinR, y: anchor.y / scale - pinR, width: pinR * 2, height: pinR * 2)
                ctx.fill(Path(ellipseIn: pinRect), with: .color(.white.opacity(selected ? 1.0 : 0.85)))
                ctx.stroke(Path(ellipseIn: pinRect), with: .color(.black.opacity(0.75)), lineWidth: 1.2)
            }
            let src = selected ? effectiveSource(s) : s.source
            if let src, src.count >= 2, selected || pinVisibility == .always {
                let autoSrc = selected && s.source == nil
                let to = g.toScreen(CGFloat(src[0]) * g.w, CGFloat(src[1]) * g.h)
                var link = Path()
                link.move(to: CGPoint(x: anchor.x / scale, y: anchor.y / scale))
                link.addLine(to: CGPoint(x: to.x / scale, y: to.y / scale))
                let tint: Color = autoSrc ? .cyan : .white
                ctx.stroke(link, with: .color(tint.opacity(selected ? 0.75 : 0.45)), style: StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
                ring(to, r, width: selected ? 1.6 : 1.0, alpha: autoSrc ? 0.65 : alpha, dashed: true, tint: tint)
            }
        }

        if let picked = brush.pickedSource, picked.count >= 2, drag == nil {
            let sp = g.toScreen(CGFloat(picked[0]) * g.w, CGFloat(picked[1]) * g.h)
            let curR = screenRadius(g, CGFloat(picked[0]) * g.w, CGFloat(picked[1]) * g.h, brush.radius)
            ring(sp, max(8 * scale, curR), width: 1.5, alpha: 0.9, dashed: true, tint: .cyan)
        }

        if let h = hover, drag == nil {
            let p = CGPoint(x: h.x * scale, y: h.y * scale)
            let img = g.toImage(p)
            let curR = screenRadius(g, img.x, img.y, brush.radius)
            if optionHeld || pickingSource {
                ring(p, max(8 * scale, curR), width: 1.6, alpha: 0.95, tint: .cyan)
                var cross = Path()
                cross.move(to: CGPoint(x: h.x - 8, y: h.y))
                cross.addLine(to: CGPoint(x: h.x + 8, y: h.y))
                cross.move(to: CGPoint(x: h.x, y: h.y - 8))
                cross.addLine(to: CGPoint(x: h.x, y: h.y + 8))
                ctx.stroke(cross, with: .color(.cyan), lineWidth: 1.4)
            } else {
                if brush.chooseSource {
                    let (fx, fy) = fraction(g, img)
                    let sx = brush.pickedSource?[0] ?? (fx + brush.offset[0]).clamped(0, 1)
                    let sy = brush.pickedSource?[1] ?? (fy + brush.offset[1]).clamped(0, 1)
                    let sp = g.toScreen(CGFloat(sx) * g.w, CGFloat(sy) * g.h)
                    var link = Path()
                    link.move(to: h)
                    link.addLine(to: CGPoint(x: sp.x / scale, y: sp.y / scale))
                    ctx.stroke(link, with: .color(.white.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                    ring(sp, curR, width: 1.1, alpha: 0.75, dashed: true)
                }
                ring(p, curR, width: 1.2, alpha: 0.9)
            }
        }
    }

    private func hitSpot(_ g: MaskGeometry, _ at: CGPoint) -> HealSpot? {
        guard pinVisibility != .hidden else { return nil }
        let limit = Self.grab * scale
        var best: HealSpot?
        var bestDist = limit
        for s in spots.reversed() {
            let c = g.toScreen(CGFloat(s.x) * g.w, CGFloat(s.y) * g.h)
            let d = hypot(at.x - c.x, at.y - c.y)
            if d <= bestDist {
                bestDist = d
                best = s
            }
        }
        return best
    }

    /** The pointer (view points) and how far it moved since it went down. */
    private func changed(at location: CGPoint, translation: CGSize, _ size: CGSize) {
        let g = geometry(size)
        let at = CGPoint(x: location.x * scale, y: location.y * scale)
        hover = location
        if drag == nil {
            panLast = .zero
            if panning() {
                drag = .pan
            } else if optionHeld || pickingSource {
                let (x, y) = fraction(g, g.toImage(at))
                actions.onPickSource(x, y)
                drag = .pick
            } else if pinVisibility != .hidden,
                      let s = spots.first(where: { $0.id == selectedId }),
                      let src = effectiveSource(s), src.count >= 2,
                      hypot(at.x - g.toScreen(CGFloat(src[0]) * g.w, CGFloat(src[1]) * g.h).x,
                            at.y - g.toScreen(CGFloat(src[0]) * g.w, CGFloat(src[1]) * g.h).y)
                      < max(Self.grab * scale, screenRadius(g, CGFloat(s.x) * g.w, CGFloat(s.y) * g.h, s.radius)) {
                drag = .source(s.id)
            } else if let hit = hitSpot(g, at) {
                actions.onSelect(hit.id)
                drag = .move(hit.id)
                last = g.toImage(at)
            } else {
                let img = g.toImage(at)
                let (x, y) = fraction(g, img)
                guard let id = actions.onBegin(x, y) else { return }
                drag = .paint(id)
                last = img
            }
        }
        switch drag {
        case .pan:
            let d = CGSize(width: translation.width - panLast.width, height: translation.height - panLast.height)
            panLast = translation
            actions.onPan(Float(d.width * scale), Float(d.height * scale))
        case let .source(id):
            let (x, y) = fraction(g, g.toImage(at))
            actions.onSource(id, x, y)
        case let .move(id):
            let img = g.toImage(at)
            let dx = Float((img.x - last.x) / g.w)
            let dy = Float((img.y - last.y) / g.h)
            if abs(dx) > 1e-5 || abs(dy) > 1e-5 {
                last = img
                actions.onMove(id, dx, dy)
            }
        case let .paint(id):
            let img = g.toImage(at)
            if hypot(img.x - last.x, img.y - last.y) < max(0.5, CGFloat(brush.radius) * g.long * healStep) { return }
            last = img
            let (x, y) = fraction(g, img)
            actions.onExtend(id, [x, y])
        case .pick, nil:
            break
        }
    }

    private func ended() {
        if case .paint = drag { actions.onEnd() }
        drag = nil
        #if canImport(UIKit)
        // No pointer stays after a finger lifts: the reticle goes with it.
        hover = nil
        #endif
    }
}

#if canImport(UIKit)
/**
 * The heal tool's touches (iOS). One finger reports down / move / up in view points; the moment a second finger lands, at
 * any time, [onSecondFinger] fires once and from then on, until every finger is lifted, the fingers only pan and pinch
 * (as the masks' touch layer does): never a stroke, a drag of a mark or a source. A system cancel counts as all lifted.
 */
private struct HealTouchLayer: UIViewRepresentable {
    let onDown: (CGPoint) -> Void
    let onMove: (CGPoint, CGSize) -> Void
    let onUp: () -> Void
    let onSecondFinger: () -> Void
    /** Pan in view points. */
    let onPan: (CGFloat, CGFloat) -> Void
    /** Pinch: view point and factor. */
    let onZoom: (CGFloat, CGFloat, CGFloat) -> Void

    func makeUIView(context: Context) -> HealTouchView {
        let v = HealTouchView()
        v.isMultipleTouchEnabled = true
        v.backgroundColor = .clear
        return v
    }

    func updateUIView(_ view: HealTouchView, context: Context) {
        view.onDown = onDown
        view.onMove = onMove
        view.onUp = onUp
        view.onSecondFinger = onSecondFinger
        view.onPan = onPan
        view.onZoom = onZoom
    }
}

private final class HealTouchView: UIView {
    var onDown: (CGPoint) -> Void = { _ in }
    var onMove: (CGPoint, CGSize) -> Void = { _, _ in }
    var onUp: () -> Void = {}
    var onSecondFinger: () -> Void = {}
    var onPan: (CGFloat, CGFloat) -> Void = { _, _ in }
    var onZoom: (CGFloat, CGFloat, CGFloat) -> Void = { _, _, _ in }

    /** A one-finger gesture was reported (onDown) and not yet ended or turned into a pan. */
    private var single = false
    /** Two fingers have been down since the last time none were: only pan and pinch until all lift. */
    private var panning = false
    private var start = CGPoint.zero
    private var lastCentroid: CGPoint?
    /** The fingers' mean distance from their centroid at the last move, for a pinch. */
    private var lastSpread: CGFloat?

    private func live(_ touches: Set<UITouch>, _ event: UIEvent?) -> Set<UITouch> {
        event?.touches(for: self)?.filter { $0.phase != .ended && $0.phase != .cancelled } ?? touches
    }

    private func centroid(_ touches: Set<UITouch>) -> CGPoint {
        let pts = touches.map { $0.location(in: self) }
        return CGPoint(x: pts.map(\.x).reduce(0, +) / CGFloat(pts.count), y: pts.map(\.y).reduce(0, +) / CGFloat(pts.count))
    }

    private func spread(_ touches: Set<UITouch>, _ c: CGPoint) -> CGFloat {
        let pts = touches.map { $0.location(in: self) }
        return pts.map { hypot($0.x - c.x, $0.y - c.y) }.reduce(0, +) / CGFloat(pts.count)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let all = live(touches, event)
        if all.count >= 2 || panning {
            if single {
                single = false
                onSecondFinger()
            }
            panning = true
            lastCentroid = centroid(all)
            lastSpread = all.count >= 2 ? spread(all, lastCentroid!) : nil
            return
        }
        guard let t = touches.first else { return }
        start = t.location(in: self)
        single = true
        onDown(start)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if panning {
            let active = live(touches, event)
            guard !active.isEmpty else { return }
            let c = centroid(active)
            let d = active.count >= 2 ? spread(active, c) : nil
            if active.count >= 2, let prev = lastCentroid {
                // Pinch around where the fingers were, then follow them.
                if let d, let before = lastSpread, before > 0, d > 0, abs(d / before - 1) > 0.001 {
                    onZoom(prev.x, prev.y, d / before)
                }
                onPan(c.x - prev.x, c.y - prev.y)
            }
            lastCentroid = c
            lastSpread = d
            return
        }
        guard single, let t = touches.first else { return }
        let p = t.location(in: self)
        onMove(p, CGSize(width: p.x - start.x, height: p.y - start.y))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if live(touches, event).isEmpty { finish() }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { finish() }

    private func finish() {
        single = false
        panning = false
        lastCentroid = nil
        lastSpread = nil
        onUp()
    }
}
#endif
