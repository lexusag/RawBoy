#if os(macOS)
import AppKit
import RawBoyEngine
import SwiftUI

/**
 * Lens flares over the preview, fit or zoomed (port of the web's FlareOverlay): each flare's light is a dot to drag, the
 * selected one has a line to a knob that sets where its ghosts, streak or rays go and how large it is (Shift: steps of
 * 15 degrees, the size stays). Other presses are the preview's own.
 */
struct FlareOverlay: View {
    let lens: LensTransform
    let flares: [LensFlare]
    let selectedId: String?
    let frame: Int
    let zoomCenter: (Float, Float)?
    let zoomScale: Float
    let zoomFrame: Int
    let onSelect: (String) -> Void
    let onChange: (String, (inout LensFlare) -> Void) -> Void

    /** The knob lies this share of the flare's size from its light. */
    private static let knobAt: CGFloat = 0.3
    private static let space = "lensFlares"

    @Environment(\.displayScale) private var scale
    /** The flare as it was when the drag began. */
    @State private var start: LensFlare?

    private func onScreen(_ g: MaskGeometry, _ x: CGFloat, _ y: CGFloat) -> CGPoint {
        let p = g.toScreen(x, y)
        return CGPoint(x: p.x / scale, y: p.y / scale)
    }

    private func light(_ g: MaskGeometry, _ f: LensFlare) -> CGPoint { onScreen(g, CGFloat(f.x) * g.w, CGFloat(f.y) * g.h) }

    private func knob(_ g: MaskGeometry, _ f: LensFlare) -> CGPoint {
        let a = CGFloat(f.angle) * .pi / 180
        let arm = Self.knobAt * CGFloat(f.size) * g.long
        return onScreen(g, CGFloat(f.x) * g.w + cos(a) * arm, CGFloat(f.y) * g.h + sin(a) * arm)
    }

    var body: some View {
        GeometryReader { geo in
            let g = MaskGeometry(lens: lens, viewW: Int(geo.size.width * scale), viewH: Int(geo.size.height * scale),
                                 frame: frame, zoomCenter: zoomCenter, zoomScale: zoomScale, zoomFrame: zoomFrame)
            let selected = flares.first { $0.id == selectedId }
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in draw(ctx, g, selected) }.allowsHitTesting(false)
                // The selected flare's light and knob are on top where flares lie together.
                ForEach(flares) { f in
                    grip(light(g, f), "Light of \(f.type.label)").gesture(dragLight(f, g)).zIndex(f.id == selectedId ? 1 : 0)
                }
                if let f = selected {
                    grip(knob(g, f), "Direction and size of \(f.type.label)").gesture(dragKnob(f, g)).zIndex(2)
                }
            }
            .coordinateSpace(name: Self.space)
        }
    }

    private func grip(_ at: CGPoint, _ label: String) -> some View {
        Color.clear.frame(width: 28, height: 28).contentShape(Circle()).position(at).accessibilityLabel(label)
    }

    private func draw(_ ctx: GraphicsContext, _ g: MaskGeometry, _ selected: LensFlare?) {
        func dot(_ ctx: GraphicsContext, _ at: CGPoint, _ r: CGFloat, knob: Bool = false) {
            let path = Path(ellipseIn: CGRect(x: at.x - r, y: at.y - r, width: 2 * r, height: 2 * r))
            ctx.fill(path, with: .color(knob ? .black.opacity(0.6) : .white))
            ctx.stroke(path, with: .color(knob ? .white : .black.opacity(0.6)), lineWidth: 1.5)
        }
        if let f = selected {
            var arm = Path()
            arm.move(to: light(g, f))
            arm.addLine(to: knob(g, f))
            ctx.stroke(arm, with: .color(.black.opacity(0.55)), lineWidth: 3.5)
            ctx.stroke(arm, with: .color(.white), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
        }
        for f in flares {
            var faint = ctx
            faint.opacity = f.id == selectedId ? 1 : 0.6
            dot(faint, light(g, f), f.id == selectedId ? 7 : 5)
        }
        if let f = selected { dot(ctx, knob(g, f), 6, knob: true) }
    }

    private func image(_ g: MaskGeometry, _ p: CGPoint) -> CGPoint { g.toImage(CGPoint(x: p.x * scale, y: p.y * scale)) }

    private func dragLight(_ f: LensFlare, _ g: MaskGeometry) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { v in
                if start?.id != f.id {
                    start = f
                    if f.id != selectedId { onSelect(f.id) }
                }
                guard let s = start, v.translation != .zero else { return }
                let (a, b) = (image(g, v.startLocation), image(g, v.location))
                onChange(f.id) {
                    $0.x = (s.x + Float((b.x - a.x) / g.w)).clamped(-2, 3)
                    $0.y = (s.y + Float((b.y - a.y) / g.h)).clamped(-2, 3)
                }
            }
            .onEnded { _ in start = nil }
    }

    private func dragKnob(_ f: LensFlare, _ g: MaskGeometry) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
            .onChanged { v in
                if start?.id != f.id { start = f }
                guard let s = start else { return }
                let p = image(g, v.location)
                let (dx, dy) = (p.x - CGFloat(s.x) * g.w, p.y - CGFloat(s.y) * g.h)
                let degrees = Float(atan2(dy, dx) * 180 / .pi)
                let steps = NSEvent.modifierFlags.contains(.shift)
                onChange(f.id) {
                    $0.angle = steps ? (degrees / 15).rounded() * 15 : degrees
                    $0.size = steps ? s.size : Float(hypot(dx, dy) / g.long / Self.knobAt).clamped(LensFlares.sizeMin, LensFlares.sizeMax)
                }
            }
            .onEnded { _ in start = nil }
    }
}
#endif
