#if os(macOS)
import AppKit
import RawBoyEngine
import SwiftUI

/** What a press on the photo does in the Censor tool. */
enum CensorTool: CaseIterable, Equatable {
    case ellipse, rect, stripe, paint, erase, pick

    var label: String {
        switch self {
        case .ellipse: "Ellipse"
        case .rect: "Rectangle"
        case .stripe: "Stripe"
        case .paint: "Paint"
        case .erase: "Erase"
        case .pick: "Pick colour"
        }
    }

    /** What the tool drags out on the photo, nil for the brush and the eyedropper. */
    var shape: CensorShape.Kind? {
        switch self {
        case .ellipse: .ellipse
        case .rect: .rect
        case .stripe: .stripe
        case .paint, .erase, .pick: nil
        }
    }
}

/** What new Censor strokes start with (the panel's brush settings; never changes strokes already painted). */
struct CensorBrush: Equatable {
    /** Fraction of the long side. */
    var radius: Float = Censor.radiusMax
    var hardness: Float = 5
    /** 0..100: how far the drawn line trails the pointer (a steadier line for a mouse). */
    var smoothing: Float = 50
    /** Display sRGB "#rrggbb", or nil: the area's own colours. */
    var colour: String?
    var colourMix: Float = 100
}

/** What the overlay asks of the editor. A layer's id comes back when a stroke or shape was started on it, nil when it is full. */
struct CensorOverlayActions {
    let onBegin: (CensorStroke) -> String?
    /** The stroke grows by flat x, y image fractions and, for a pen stroke, one width each. */
    let onExtend: (_ layer: String, _ stroke: String, _ points: [Float], _ widths: [Float]) -> Void
    let onSelectShape: (String) -> Void
    let onAddShape: (CensorShape) -> String?
    let onShape: (_ layer: String, CensorShape) -> Void
    /** The eyedropper picked image fractions (x, y). */
    let onPick: (Float, Float) -> Void
    /** A pan, view pixels. */
    let onPan: (Float, Float) -> Void
    /** A trackpad pinch: zoom by a factor around (x, y), view pixels. */
    let onZoom: (Float, Float, Float) -> Void
}

/**
 * The Censor's covers over the preview, fit or zoomed (port of the web's CensorOverlay). The ellipse, rectangle and stripe
 * tools drag out a new shape each time (Shift: a circle, a square, steps of 15 degrees); the selected one has handles to
 * move, size, turn and (a stripe) bend it, the others a dot to select them by, whatever the tool. Paint lays a stroke that
 * the censor pass draws live underneath, Erase (or Option) takes coverage away; a tablet pen's pressure changes the brush
 * size only, never how solid the cover is. Space, and a drag beside the photo, pan.
 */
struct CensorOverlay: View {
    let lens: LensTransform
    let layer: CensorLayer?
    /** The shape with the handles, or nil. */
    let shapeId: String?
    let tool: CensorTool
    let brush: CensorBrush
    let frame: Int
    let zoomCenter: (Float, Float)?
    let zoomScale: Float
    let zoomFrame: Int
    let actions: CensorOverlayActions
    let panning: () -> Bool

    /** A press this close (points) to a handle grabs it. */
    private static let grab: CGFloat = 12
    /** The turn knob lies this far (points) outside the shape. */
    private static let knobGap: CGFloat = 18

    private struct Painting {
        let layer: String
        let stroke: String
        var line: CensorStabiliser
        let pen: Bool
        var width: Float
    }

    private struct ShapeDrag {
        let layer: String
        let handle: CensorShape.Handle
        let from: CGPoint
        let start: CensorShape
        var now: CensorShape
    }

    private enum Drag { case paint(Painting), shape(ShapeDrag), pan, spent }

    @Environment(\.displayScale) private var scale
    @State private var hover: CGPoint?
    @State private var drag: Drag?
    @State private var panLast = CGSize.zero
    @State private var pinchLast: CGFloat?
    /** True while the button is down; resets by itself when the system cancels the drag (onEnded isn't called then). */
    @GestureState private var touching = false

    private var shapes: [CensorShape] { layer?.shapes ?? [] }
    private var optionHeld: Bool { NSEvent.modifierFlags.contains(.option) }
    private var shiftHeld: Bool { NSEvent.modifierFlags.contains(.shift) }

    /** A tablet pen's pressure as a width factor, nil for a mouse or trackpad. */
    private var penWidth: Float? {
        guard let e = NSApp.currentEvent, [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(e.type),
              e.subtype == .tabletPoint else { return nil }
        let least = Censor.pressureMinRadius
        return least + (1 - least) * e.pressure.clamped(0, 1)
    }

    private func geometry(_ size: CGSize) -> MaskGeometry {
        MaskGeometry(lens: lens, viewW: Int(size.width * scale), viewH: Int(size.height * scale), frame: frame,
                     zoomCenter: zoomCenter, zoomScale: zoomScale, zoomFrame: zoomFrame)
    }

    /** Image pixels to view points. */
    private func onScreen(_ g: MaskGeometry, _ p: CGPoint) -> CGPoint {
        let s = g.toScreen(p.x, p.y)
        return CGPoint(x: s.x / scale, y: s.y / scale)
    }

    private func onImage(_ g: MaskGeometry, _ p: CGPoint) -> CGPoint { g.toImage(CGPoint(x: p.x * scale, y: p.y * scale)) }

    /** Two image points 10 view points apart, across the middle of the picture. */
    private func across(_ g: MaskGeometry) -> (CGPoint, CGPoint) {
        let middle = CGPoint(x: (g.r[0] + g.r[2] / 2) / scale, y: (g.r[1] + g.r[3] / 2) / scale)
        return (onImage(g, middle), onImage(g, CGPoint(x: middle.x + 10, y: middle.y)))
    }

    /** Image pixels per view point around the picture's middle. */
    private func pixelsPerPoint(_ g: MaskGeometry) -> CGFloat {
        let (a, b) = across(g)
        return max(1e-6, hypot(b.x - a.x, b.y - a.y) / 10)
    }

    /** The view's own turn (degrees, within a quarter turn): new shapes lie straight on the screen whatever the photo's rotation. */
    private func viewAngle(_ g: MaskGeometry) -> Float {
        let (a, b) = across(g)
        let degrees = atan2(b.y - a.y, b.x - a.x) * 180 / .pi
        return Float(((degrees - 90 * (degrees / 90).rounded()) * 10).rounded() / 10)
    }

    private func onPhoto(_ g: MaskGeometry, _ p: CGPoint) -> Bool {
        CGRect(x: g.r[0], y: g.r[1], width: g.r[2], height: g.r[3]).contains(CGPoint(x: p.x * scale, y: p.y * scale))
    }

    private func place(_ g: MaskGeometry, _ s: CensorShape, _ handle: CensorShape.Handle) -> CGPoint {
        let at: CGPoint = switch handle {
        case .new, .move: s.along(0, g.w, g.h)
        case .rx: s.along(1, g.w, g.h)
        case .ry: s.point(0, 1, g.w, g.h)
        case .bend: s.along(0.5, g.w, g.h)
        case .turn: s.along(1 + knobGap(g, s), g.w, g.h)
        }
        return onScreen(g, at)
    }

    /** From the end of [s] to its knob along the middle line, in half lengths. */
    private func knobGap(_ g: MaskGeometry, _ s: CensorShape) -> CGFloat {
        Self.knobGap * pixelsPerPoint(g) / (CGFloat(s.rx) * g.long)
    }

    /** The handles of [s], the first to grab first. */
    private func handles(_ s: CensorShape) -> [CensorShape.Handle] {
        s.kind == .stripe ? [.turn, .rx, .ry, .bend, .move] : [.turn, .rx, .ry, .move]
    }

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in draw(ctx, geometry(size)) }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($touching) { _, state, _ in state = true }
                    .onChanged { v in changed(v, geometry(geo.size)) }
                    .onEnded { _ in ended(geometry(geo.size)) })
                .onChange(of: touching) { _, down in if !down { ended(geometry(geo.size)) } }
                .simultaneousGesture(MagnifyGesture()
                    .onChanged { v in
                        let factor = v.magnification / (pinchLast ?? 1)
                        pinchLast = v.magnification
                        actions.onZoom(Float(v.startLocation.x * scale), Float(v.startLocation.y * scale), Float(factor))
                    }
                    .onEnded { _ in pinchLast = nil })
                .onContinuousHover { phase in
                    switch phase {
                    case let .active(p): hover = p
                    case .ended: hover = nil
                    }
                }
        }
        .accessibilityElement()
        .accessibilityLabel("Censor covers on the photo")
    }

    // MARK: - Drawing

    private func dot(_ ctx: GraphicsContext, _ at: CGPoint, _ r: CGFloat, knob: Bool = false) {
        let path = Path(ellipseIn: CGRect(x: at.x - r, y: at.y - r, width: 2 * r, height: 2 * r))
        ctx.fill(path, with: .color(knob ? .black.opacity(0.6) : .white))
        ctx.stroke(path, with: .color(knob ? .white : .black.opacity(0.6)), lineWidth: 1.5)
    }

    private func draw(_ ctx: GraphicsContext, _ g: MaskGeometry) {
        let ink = layer?.effect.isInk ?? false
        for s in shapes {
            let on = s.id == shapeId
            func outline(_ grow: CGFloat = 0) -> Path {
                var path = Path()
                path.addLines(s.outline(g.w, g.h, grow: grow, square: ink).map { onScreen(g, $0) })
                path.closeSubpath()
                return path
            }
            let path = outline()
            // Where the selected stripe's soft edge ends: how far its gradient reaches.
            if on, !ink, s.kind == .stripe, let softness = layer?.softness, softness > 0 {
                let reach = CGFloat(Censor.fadeMax * softness / 100 * min(s.rx, s.ry))
                ctx.stroke(outline(reach), with: .color(.white.opacity(0.45)), lineWidth: 1)
            }
            var faint = ctx
            faint.opacity = on ? 1 : 0.6
            faint.stroke(path, with: .color(.black.opacity(0.55)), lineWidth: on ? 3.5 : 2.5)
            faint.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: on ? 1.5 : 1, dash: [6, 5]))
            if on {
                for h in handles(s).reversed() {
                    if h == .bend {
                        let at = place(g, s, h)
                        let square = Path(CGRect(x: at.x - 5, y: at.y - 5, width: 10, height: 10))
                        ctx.fill(square, with: .color(.white))
                        ctx.stroke(square, with: .color(.black.opacity(0.6)), lineWidth: 1.5)
                    } else {
                        dot(ctx, place(g, s, h), h == .move ? 6 : 5, knob: h == .turn)
                    }
                }
            } else {
                dot(faint, place(g, s, .move), 4)
            }
        }
        guard let hover, drag == nil, !panning(), onPhoto(g, hover) else { return }
        func ring(_ r: CGFloat, _ colour: Color, _ width: CGFloat, dash: [CGFloat] = []) {
            let path = Path(ellipseIn: CGRect(x: hover.x - r, y: hover.y - r, width: 2 * r, height: 2 * r))
            ctx.stroke(path, with: .color(colour), style: StrokeStyle(lineWidth: width, dash: dash))
        }
        switch tool {
        case .paint, .erase:
            let r = max(4, CGFloat(brush.radius) * g.long / pixelsPerPoint(g))
            ring(r, .black.opacity(0.5), 3.5)
            ring(r, .white, 1.5, dash: tool == .erase || optionHeld ? [4, 4] : [])
            if brush.hardness < 100 { ring(r * CGFloat(0.5 + brush.hardness / 200), .white.opacity(0.45), 1) }
        case .pick:
            ring(6, .black.opacity(0.5), 3)
            ring(6, .white, 1.5)
        case .ellipse, .rect, .stripe: break
        }
    }

    // MARK: - The pointer

    /** What a press at [p] (view points) starts. */
    private func begin(_ p: CGPoint, _ g: MaskGeometry) -> Drag {
        if panning() { return .pan }
        let at = onImage(g, p)
        func near(_ q: CGPoint) -> Bool { hypot(p.x - q.x, p.y - q.y) < Self.grab }
        // The shapes' handles and dots first, whatever the tool.
        if let layer {
            if let s = shapes.first(where: { $0.id == shapeId }),
               let h = handles(s).first(where: { near(place(g, s, $0)) }) {
                return .shape(ShapeDrag(layer: layer.id, handle: h, from: at, start: s, now: s))
            }
            if let s = shapes.last(where: { $0.id != shapeId && near(place(g, $0, .move)) }) {
                actions.onSelectShape(s.id)
                return .shape(ShapeDrag(layer: layer.id, handle: .move, from: at, start: s, now: s))
            }
        }
        if !onPhoto(g, p) { return .pan }
        let (x, y) = (Float(at.x / g.w), Float(at.y / g.h))
        switch tool {
        case .pick:
            actions.onPick(x, y)
            return .spent
        case .ellipse, .rect, .stripe:
            let least = CensorShape.minRadius
            let s = CensorShape(kind: tool.shape ?? .ellipse, cx: x, cy: y, rx: least, ry: tool == .stripe ? nil : least, angle: viewAngle(g))
            guard let id = actions.onAddShape(s) else { return .spent }
            return .shape(ShapeDrag(layer: id, handle: .new, from: at, start: s, now: s))
        case .paint, .erase:
            let pen = penWidth
            let s = CensorStroke(erase: tool == .erase || optionHeld, radius: brush.radius, hardness: brush.hardness, points: [x, y],
                                 widths: pen.map { [$0] }, colour: brush.colour, colourMix: brush.colour == nil ? nil : brush.colourMix)
            guard let id = actions.onBegin(s) else { return .spent }
            let line = CensorStabiliser(at: at, radius: brush.radius, smoothing: brush.smoothing, long: g.long)
            return .paint(Painting(layer: id, stroke: s.id, line: line, pen: pen != nil, width: pen ?? 1))
        }
    }

    private func changed(_ v: DragGesture.Value, _ g: MaskGeometry) {
        hover = v.location
        let started = drag == nil
        if started { panLast = .zero }
        var now = drag ?? begin(v.startLocation, g)
        switch now {
        case .pan:
            let d = CGSize(width: v.translation.width - panLast.width, height: v.translation.height - panLast.height)
            panLast = v.translation
            actions.onPan(Float(d.width * scale), Float(d.height * scale))
        case var .paint(p):
            if let w = penWidth { p.width = w }
            if let to = p.line.move(to: onImage(g, v.location)) { extend(p, to, g) }
            now = .paint(p)
        case var .shape(d) where !started || v.translation != .zero:
            d.now = d.start.dragged(d.handle, from: d.from, to: onImage(g, v.location), even: shiftHeld, g.w, g.h)
            actions.onShape(d.layer, d.now)
            now = .shape(d)
        case .shape, .spent: break
        }
        drag = now
    }

    private func extend(_ p: Painting, _ to: CGPoint, _ g: MaskGeometry) {
        actions.onExtend(p.layer, p.stroke, [Float(to.x / g.w), Float(to.y / g.h)], p.pen ? [p.width] : [])
    }

    private func ended(_ g: MaskGeometry) {
        switch drag {
        case let .paint(p):
            if let to = p.line.end() { extend(p, to, g) }
        case let .shape(d) where d.handle == .new && (d.now.kind == .stripe ? d.now.rx : max(d.now.rx, d.now.ry)) < 2 * CensorShape.minRadius:
            // A click: a shape of a useful size there, to be pulled into place.
            var s = d.start
            if s.kind == .stripe {
                s.rx = CensorShape(kind: .stripe).rx
            } else {
                (s.rx, s.ry) = (CensorShape.clickRadius, CensorShape.clickRadius)
            }
            actions.onShape(d.layer, s)
        default: break
        }
        drag = nil
    }
}
#endif
