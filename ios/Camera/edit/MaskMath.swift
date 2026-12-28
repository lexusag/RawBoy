import CoreGraphics
import Foundation
import RawBoyEngine

/** What a local edit is. */
enum LayerKind: String, CaseIterable {
    case radial, gradient, brush, whole

    init(_ l: MaskLayer) {
        switch l.shape {
        case .linear: self = .gradient
        case .brush: self = .brush
        case .stripe: self = .radial
        case let .radial(_, _, rx, ry, _, _): self = min(rx, ry) >= LayerKind.everywhere ? .whole : .radial
        }
    }

    /**
     * A whole photo's mask is a circle this large (in long sides): it covers every frame, needs nothing new in the shader or the file,
     * and can be painted on, erased from and inverted as any other.
     */
    static let everywhere: Float = 3

    /** In the list: a gradient shows the side it works on, as the photo stands on the screen ([place]), however it was turned or flipped. */
    static func icon(_ l: MaskLayer, _ place: MaskPlace?) -> String {
        if case let .linear(_, y0, _, y1, _) = l.shape {
            var down = Double(y1 - y0)
            if let place, let g = place.math.line(l) { down = place.screen(g.end).y - place.screen(g.start).y }
            return (down > 0) != l.invert ? LayerWay.sky.icon : LayerWay.ground.icon
        }
        return switch LayerKind(l) {
        case .radial, .gradient: LayerWay.radial.icon
        case .brush: LayerWay.brush.icon
        case .whole: LayerWay.whole.icon
        }
    }
}

/** The ways to a new local edit, as What to change? offers them. */
enum LayerWay: String, CaseIterable {
    case sky, ground, radial, brush, whole

    var kind: LayerKind {
        switch self {
        case .sky, .ground: .gradient
        case .radial: .radial
        case .brush: .brush
        case .whole: .whole
        }
    }

    /** What it is for. */
    var title: String {
        switch self {
        case .sky: "Sky"
        case .ground: "Ground"
        case .radial: "A spot"
        case .brush: "Paint it"
        case .whole: "Everything again"
        }
    }

    var hint: String {
        switch self {
        case .sky: "A soft edge from the top"
        case .ground: "A soft edge from the bottom"
        case .radial: "Face, eyes, an object: a soft circle"
        case .brush: "Any shape, with a finger"
        case .whole: "A second pass over the whole photo"
        }
    }

    /** What a new one is called in the list. */
    var name: String {
        switch self {
        case .sky: "Sky"
        case .ground: "Ground"
        case .radial: "Spot"
        case .brush: "Brush"
        case .whole: "Everything"
        }
    }

    var icon: String {
        switch self {
        case .sky: "rectangle.tophalf.inset.filled"
        case .ground: "rectangle.bottomhalf.inset.filled"
        case .radial: "circle.dashed"
        case .brush: "paintbrush.pointed"
        case .whole: "rectangle.inset.filled"
        }
    }
}

/** What a finger on a mask holds. */
enum MaskGrip: Equatable {
    case all
    /** An ellipse's edge, clockwise from its right. */
    case side(Int)
    /** A gradient's line where the effect is still full, and where it ends. */
    case start, end
    case turn
}

/** Two fingers, or a drag of all the masks: turned and scaled about [pivot], then shifted. Image pixels, the angle in radians clockwise. */
struct MaskMove: Equatable {
    var pivot = SIMD2<Double>(0, 0)
    var shift = SIMD2<Double>(0, 0)
    var scale = 1.0
    var turn = 0.0

    var isNone: Bool { shift == .zero && scale == 1 && turn == 0 }

    func callAsFunction(_ p: SIMD2<Double>) -> SIMD2<Double> { pivot + shift + scale * MaskMath.turned(p - pivot, turn) }
}

/**
 * The masks' geometry: outlines, handles, what a drag makes of them. In pixels of an image [width] x [height]; the layers themselves
 * keep fractions of it. Pure, so the rules are tested without a screen.
 */
struct MaskMath: Equatable, Codable {
    let width: Double
    let height: Double

    var long: Double { max(width, height) }
    private static let minRadius = 0.005
    /** Closest a gradient's two lines may come, in long sides. */
    private static let minLength = 0.01

    static func turned(_ v: SIMD2<Double>, _ a: Double) -> SIMD2<Double> {
        SIMD2(v.x * cos(a) - v.y * sin(a), v.x * sin(a) + v.y * cos(a))
    }

    private static func length(_ v: SIMD2<Double>) -> Double { hypot(v.x, v.y) }

    func fraction(_ p: SIMD2<Double>) -> (x: Float, y: Float) {
        // Edits read positions back from -1...2.
        (Float(min(max(p.x / width, -1), 2)), Float(min(max(p.y / height, -1), 2)))
    }

    /** Within -180...180. */
    static func wrapped(_ degrees: Double) -> Double {
        let d = degrees.truncatingRemainder(dividingBy: 360)
        return d > 180 ? d - 360 : d < -180 ? d + 360 : d
    }

    // MARK: - An ellipse and a gradient in pixels

    struct Ellipse {
        var centre: SIMD2<Double>
        var rx: Double, ry: Double
        /** Radians. */
        var angle: Double
        var feather: Double

        func at(_ u: Double, _ v: Double) -> SIMD2<Double> { centre + MaskMath.turned(SIMD2(u * rx, v * ry), angle) }
    }

    func ellipse(_ l: MaskLayer) -> Ellipse? {
        switch l.shape {
        case let .radial(cx, cy, rx, ry, angle, feather), let .stripe(cx, cy, rx, ry, angle, feather, _, _):
            Ellipse(centre: SIMD2(Double(cx) * width, Double(cy) * height), rx: Double(rx) * long, ry: Double(ry) * long,
                    angle: Double(angle) * .pi / 180, feather: Double(feather) / 100)
        case .linear, .brush: nil
        }
    }

    private func shape(_ e: Ellipse, like old: MaskShape) -> MaskShape {
        let c = fraction(e.centre)
        let rx = Float(min(max(e.rx / long, Self.minRadius), 2.9)), ry = Float(min(max(e.ry / long, Self.minRadius), 2.9))
        let angle = Float(Self.wrapped(e.angle * 180 / .pi)), feather = Float(e.feather * 100)
        if case let .stripe(_, _, _, _, _, _, bend, taper) = old {
            return .stripe(cx: c.x, cy: c.y, rx: rx, ry: ry, angle: angle, feather: feather, bend: bend, taper: taper)
        }
        return .radial(cx: c.x, cy: c.y, rx: rx, ry: ry, angle: angle, feather: feather)
    }

    func line(_ l: MaskLayer) -> (start: SIMD2<Double>, end: SIMD2<Double>, bend: Float)? {
        guard case let .linear(x0, y0, x1, y1, curve) = l.shape else { return nil }
        return (SIMD2(Double(x0) * width, Double(y0) * height), SIMD2(Double(x1) * width, Double(y1) * height), curve)
    }

    private func shape(_ start: SIMD2<Double>, _ end: SIMD2<Double>, _ bend: Float) -> MaskShape {
        let a = fraction(start), b = fraction(end)
        return .linear(x0: a.x, y0: a.y, x1: b.x, y1: b.y, curve: bend)
    }

    // MARK: - New masks

    /** [centre] of what is on screen and its [height] there: a mask made while zoomed in is small. [down]: the screen's own way down. */
    func new(_ kind: LayerKind, name: String, centre: SIMD2<Double>, height seen: Double, down: SIMD2<Double>) -> MaskLayer {
        let id = Masks.newId()
        let c = fraction(centre)
        switch kind {
        case .radial:
            // Upright, about a face.
            let tilt = Float(Self.wrapped(atan2(-down.x, down.y) * 180 / .pi))
            return MaskLayer(id: id, name: name, shape: .radial(cx: c.x, cy: c.y, rx: Float(seen * 0.2 / long), ry: Float(seen * 0.27 / long), angle: tilt, feather: 45))
        case .gradient:
            return MaskLayer(id: id, name: name, shape: shape(centre + down * (seen * 0.13), centre - down * (seen * 0.13), 0))
        case .brush:
            return MaskLayer(id: id, name: name, shape: .brush)
        case .whole:
            return MaskLayer(id: id, name: name, shape: .radial(cx: 0.5, cy: 0.5, rx: LayerKind.everywhere, ry: LayerKind.everywhere, angle: 0, feather: 0))
        }
    }

    /** A soft circle around a face whose box [face] is in fractions of the picture. */
    func around(_ face: CGRect, up: SIMD2<Double>, name: String) -> MaskLayer {
        let c = fraction(SIMD2(face.midX * width, face.midY * height)), box = SIMD2(face.width * width, face.height * height)
        // A face is longer than it is wide, whichever way it is turned.
        let across = min(box.x, box.y), along = max(box.x, box.y, across * 1.3)
        let tilt = Float(Self.wrapped(atan2(up.x, -up.y) * 180 / .pi))
        return MaskLayer(id: Masks.newId(), name: name,
                         shape: .radial(cx: c.x, cy: c.y, rx: Float(across * 0.75 / long), ry: Float(along * 0.75 / long), angle: tilt, feather: 45))
    }

    // MARK: - Fingers

    /** [l] after a finger that holds [grip] went from [from] to [to]. */
    func dragged(_ l: MaskLayer, _ grip: MaskGrip, from: SIMD2<Double>, to: SIMD2<Double>) -> MaskLayer {
        var out = l
        if grip == .all { return moved(l, MaskMove(shift: to - from)) }
        if var e = ellipse(l) {
            switch grip {
            case let .side(i):
                // That edge alone goes with the finger, the one across stays.
                let axis = Self.turned([SIMD2(1, 0), SIMD2(0, 1), SIMD2(-1, 0), SIMD2(0, -1)][i], e.angle)
                let r = i % 2 == 0 ? e.rx : e.ry
                let by = max((((to - from) * axis).sum()) / 2, Self.minRadius * long - r)
                if i % 2 == 0 { e.rx = r + by } else { e.ry = r + by }
                e.centre += axis * by
            case .turn:
                e.angle += Self.angle(from - e.centre, to - e.centre)
            case .all, .start, .end: return l
            }
            out.shape = shape(e, like: l.shape)
        } else if let g = line(l) {
            var (start, end) = (g.start, g.end)
            switch grip {
            // Anywhere the finger goes; the other end stays, so the gradient turns with it.
            case .start: start = apart(start + to - from, end, from: g.start - g.end)
            case .end: end = apart(end + to - from, start, from: g.end - g.start)
            case .turn:
                let mid = (start + end) / 2
                let m = MaskMove(pivot: mid, turn: Self.angle(from - mid, to - mid))
                (start, end) = (m(start), m(end))
            case .all, .side: return l
            }
            out.shape = shape(start, end, g.bend)
        }
        return out
    }

    /** [p], but not closer to [other] than a gradient's ends may be; [was]: which way it lay before. */
    private func apart(_ p: SIMD2<Double>, _ other: SIMD2<Double>, from was: SIMD2<Double>) -> SIMD2<Double> {
        let v = p - other, least = Self.minLength * long
        guard Self.length(v) < least else { return p }
        let way = Self.length(v) > 1e-6 ? v : was
        return other + way / max(Self.length(way), 1e-6) * least
    }

    private static func angle(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        guard length(a) > 1e-6, length(b) > 1e-6 else { return 0 }
        return atan2(a.x * b.y - a.y * b.x, a.x * b.x + a.y * b.y)
    }

    /** The mask moved, resized and turned. [strokes]: what is painted goes with it; a whole photo's mask stays everywhere. */
    func moved(_ l: MaskLayer, _ m: MaskMove, strokes: Bool = false) -> MaskLayer {
        guard !m.isNone else { return l }
        var out = l
        if LayerKind(l) != .whole {
            if var e = ellipse(l) {
                e.centre = m(e.centre)
                e.rx *= m.scale
                e.ry *= m.scale
                e.angle += m.turn
                out.shape = shape(e, like: l.shape)
            } else if let g = line(l) {
                out.shape = shape(m(g.start), m(g.end), g.bend)
            }
        }
        if strokes, !l.strokes.isEmpty {
            out.strokes = l.strokes.map { s in
                var t = s
                // Another stroke for the raster, which draws only what is new under an id it knows.
                t.id = Masks.newId()
                t.radius = min(max(s.radius * Float(m.scale), Masks.minBrushRadius), Masks.maxBrushRadius)
                for i in stride(from: 0, to: s.points.count - 1, by: 2) {
                    let p = fraction(m(SIMD2(Double(s.points[i]) * width, Double(s.points[i + 1]) * height)))
                    t.points[i] = p.x
                    t.points[i + 1] = p.y
                }
                return t
            }
        }
        return out
    }

    /** [l] with what is painted where [move] would bring it, for its place alone: the strokes keep their ids. */
    func placed(_ l: MaskLayer, _ move: MaskMove) -> MaskLayer {
        guard LayerKind(l) == .brush || LayerKind(l) == .whole else { return l }
        return moved(l, move, strokes: true)
    }

    /** The middle of all the masks that have a place, to turn them about; nil when there is nothing to move. */
    func middle(_ layers: [MaskLayer]) -> SIMD2<Double>? {
        let all = layers.compactMap(place)
        return all.isEmpty ? nil : all.reduce(.zero, +) / Double(all.count)
    }

    /** Where a mask is; nil for one without a place (the whole photo, nothing painted yet). */
    func place(_ l: MaskLayer) -> SIMD2<Double>? {
        switch LayerKind(l) {
        case .radial: return ellipse(l)?.centre
        case .gradient: return line(l).map { ($0.start + $0.end) / 2 }
        case .brush, .whole:
            let p = l.strokes.flatMap(\.points)
            guard p.count >= 2 else { return nil }
            var lo = SIMD2(Double.infinity, .infinity), hi = -lo
            for i in stride(from: 0, to: p.count - 1, by: 2) {
                let q = SIMD2(Double(p[i]) * width, Double(p[i + 1]) * height)
                lo = SIMD2(min(lo.x, q.x), min(lo.y, q.y))
                hi = SIMD2(max(hi.x, q.x), max(hi.y, q.y))
            }
            return (lo + hi) / 2
        }
    }

    // MARK: - Outlines

    struct Outline {
        let points: [SIMD2<Double>]
        /** Where a circle's effect is still full; the solid one is where it ends. */
        var dashed = false
        /** The middle of a gradient, and what is painted. */
        var faint = false
    }

    /** [corners]: the frame's, for how far a gradient's lines go. */
    func outlines(_ l: MaskLayer, corners: [SIMD2<Double>]) -> [Outline] {
        if LayerKind(l) == .whole { return painted(l) }
        if let e = ellipse(l) {
            func ring(_ k: Double) -> [SIMD2<Double>] {
                (0...72).map { (i: Int) -> SIMD2<Double> in
                    let turn: Double = Double(i) * .pi / 36
                    return e.at(k * cos(turn), k * sin(turn))
                }
            }
            let full = 1 - e.feather
            return [Outline(points: ring(1))] + (full > 0.02 && full < 0.99 ? [Outline(points: ring(full), dashed: true)] : [])
        }
        guard let g = line(l) else { return painted(l) }
        let v = g.end - g.start, len = max(Self.length(v), 1e-6), dir = v / len, side = SIMD2(-dir.y, dir.x)
        let across = corners.map { (($0 - g.start) * side).sum() }
        guard let lo = across.min(), let hi = across.max() else { return [] }
        func at(_ along: Double) -> [SIMD2<Double>] {
            (0...48).map { i in
                let s = lo + (hi - lo) * Double(i) / 48
                return g.start + side * s + dir * (along - Double(Masks.curveOffset(curve: g.bend, s: Float(s), long: Float(long))))
            }
        }
        return [Outline(points: at(0)), Outline(points: at(len / 2), faint: true), Outline(points: at(len))]
    }

    /** How much of the effect [p] gets, 0...1, about: to tell what lies under the mask, not to draw it. */
    func weight(_ l: MaskLayer, at p: SIMD2<Double>) -> Double {
        var w = 0.0
        if let e = ellipse(l) {
            let d = Self.turned(p - e.centre, -e.angle), r = hypot(d.x / max(e.rx, 1), d.y / max(e.ry, 1))
            w = r >= 1 ? 0 : min((1 - r) / max(e.feather, 1e-3), 1)
        } else if let g = line(l) {
            let v = g.end - g.start
            w = min(max(1 - ((p - g.start) * v).sum() / max((v * v).sum(), 1e-6), 0), 1)
        }
        for s in l.strokes {
            let r = Double(s.radius) * long
            let on = stride(from: 0, to: s.points.count - 1, by: 2).contains { i in
                hypot(Double(s.points[i]) * width - p.x, Double(s.points[i + 1]) * height - p.y) < r
            }
            if on { w = s.erase ? 0 : 1 }
        }
        return l.invert ? 1 - w : w
    }

    /** What was painted, as the ways the brush went. */
    func painted(_ l: MaskLayer) -> [Outline] {
        l.strokes.filter { !$0.erase }.map { s in
            var points: [SIMD2<Double>] = []
            for i in stride(from: 0, to: s.points.count - 1, by: 2) {
                points.append(SIMD2<Double>(Double(s.points[i]) * width, Double(s.points[i + 1]) * height))
            }
            return Outline(points: points, faint: true)
        }
    }
}

/** A value of the mask itself or of the brush, on the ruler. Pure, as EditDial. */
enum MaskDial: String, CaseIterable, RulerScale {
    case feather, strength, bend
    /** Of the brush; [edge] is its feather. */
    case size, edge, flow

    static func of(_ l: MaskLayer, brushing: Bool) -> [MaskDial] {
        let kind = LayerKind(l)
        if kind == .brush { return [.size, .edge, .flow, .strength] }
        if brushing { return [.size, .edge, .flow] }
        return switch kind {
        case .gradient: [.strength, .bend]
        case .whole: [.strength]
        case .radial, .brush: [.feather, .strength]
        }
    }

    var title: String {
        switch self {
        case .feather, .edge: "Feather"
        case .strength: "Strength"
        case .bend: "Bend"
        case .size: "Size"
        case .flow: "Flow"
        }
    }

    var range: ClosedRange<Float> {
        switch self {
        case .bend: -100...100
        case .size, .flow: 1...100
        case .feather, .strength, .edge: 0...100
        }
    }

    /** What a double tap goes back to. */
    var home: Float {
        switch self {
        case .feather: 45
        case .strength: 100
        case .bend: 0
        case .size: 28
        case .edge: 60
        case .flow: 80
        }
    }

    // MARK: - Of a mask

    func value(_ l: MaskLayer, _ math: MaskMath) -> Float {
        switch self {
        case .strength: return l.opacity
        case .feather: return Float((math.ellipse(l)?.feather ?? 0) * 100)
        case .bend: return math.line(l)?.bend ?? 0
        case .size, .edge, .flow: return 0
        }
    }

    func set(_ v: Float, on l: inout MaskLayer, stepped: Bool = true) {
        let to = min(max(stepped ? v.rounded() : v, range.lowerBound), range.upperBound)
        switch self {
        case .strength: l.opacity = to
        case .feather:
            if case let .radial(cx, cy, rx, ry, angle, _) = l.shape { l.shape = .radial(cx: cx, cy: cy, rx: rx, ry: ry, angle: angle, feather: to) }
            if case let .stripe(cx, cy, rx, ry, angle, _, bend, taper) = l.shape {
                l.shape = .stripe(cx: cx, cy: cy, rx: rx, ry: ry, angle: angle, feather: to, bend: bend, taper: taper)
            }
        case .bend:
            if case let .linear(x0, y0, x1, y1, _) = l.shape { l.shape = .linear(x0: x0, y0: y0, x1: x1, y1: y1, curve: to) }
        case .size, .edge, .flow: break
        }
    }

    // MARK: - The ruler

    private static let major: Float = 10

    func text(_ v: Float, turning: Bool) -> String {
        let n = Int(v.rounded())
        let t = (n < 0 ? "\u{2212}" : "") + String(abs(n))
        // As wide with one digit as with three: see EditDial.text.
        return turning ? String(repeating: "\u{2007}", count: max(3 - t.count, 0)) + t : t
    }

    /** With its unit, over the ruler. */
    func text(_ v: Float) -> String { text(v, turning: false) + (self == .strength ? "%" : "") }

    func dragged(from start: Float, travel: Float, in range: ClosedRange<Float>) -> Float {
        min(max(start + travel / EditDial.majorSpacing * Self.major, range.lowerBound), range.upperBound)
    }

    func ticks(at v: Float, reach: Float, in range: ClosedRange<Float>) -> [EditDial.Tick] {
        let small = Float(EditDial.ticksPerMajor), per = Self.major / small, spacing = EditDial.majorSpacing / small
        let ends = Int((range.lowerBound / per).rounded(.up))...Int((range.upperBound / per).rounded(.down))
        guard let seen = DialMath.visible(position: Double(v / per), spacing: Double(spacing), reach: Double(reach), range: ends) else { return [] }
        return seen.map { i in
            EditDial.Tick(x: (Float(i) - v / per) * spacing, label: i % EditDial.ticksPerMajor == 0 ? text(Float(i / EditDial.ticksPerMajor) * Self.major, turning: false) : nil)
        }
    }
}

/** The brush in hand. [size] is of what is on screen: zoomed in, the same finger paints finer. */
struct BrushTip: Equatable {
    var erase = false
    /** Paints only on colours like the one under its middle. */
    var auto = true
    var size: Float = MaskDial.size.home
    var edge: Float = MaskDial.edge.home
    var flow: Float = MaskDial.flow.home

    subscript(_ d: MaskDial) -> Float {
        get { d == .size ? size : d == .edge ? edge : flow }
        set {
            switch d {
            case .size: size = newValue
            case .edge: edge = newValue
            case .flow: flow = newValue
            default: break
            }
        }
    }

    /** The radius in long sides of the photo, [zoom] times larger than the whole of it on screen. */
    func radius(zoom: Double) -> Float {
        let whole = Masks.minBrushRadius + (Masks.maxBrushRadius - Masks.minBrushRadius) * (size - 1) / 99
        return min(max(whole / Float(max(zoom, 1)), Masks.minBrushRadius), Masks.maxBrushRadius)
    }

    func stroke(at p: (x: Float, y: Float), zoom: Double) -> BrushStroke {
        BrushStroke(id: Masks.newId(), erase: erase, auto: auto && !erase, radius: radius(zoom: zoom), hardness: 100 - edge, flow: flow, points: [p.x, p.y])
    }
}

/** Which colour a mask is tinted with. */
enum MaskTint {
    /** The mean colour under the mask is red or orange: red over it wouldn't show. [c]: 0...1, as it is displayed. */
    static func isWarm(_ c: SIMD3<Double>) -> Bool {
        let top = c.max(), spread = top - c.min()
        guard top > 0, spread / top > 0.35 else { return false }
        let sixth = top == c.x ? (c.y - c.z) / spread : top == c.y ? 2 + (c.z - c.x) / spread : 4 + (c.x - c.y) / spread
        let hue = (sixth * 60 + 360).truncatingRemainder(dividingBy: 360)
        return hue >= 345 || hue <= 40
    }
}

/** An adjustment of a layer: 0 = none. Its ruler is the photo's own. Pure. */
enum LayerDial: String, CaseIterable, RulerScale {
    case exposure, contrast, highlights, shadows, clarity
    case warmth, tint, saturation

    var title: String {
        switch self {
        case .exposure: "Exposure"
        case .contrast: "Contrast"
        case .highlights: "Highlights"
        case .shadows: "Shadows"
        case .clarity: "Clarity"
        case .warmth: "Warmth"
        case .tint: "Tint"
        case .saturation: "Saturation"
        }
    }

    var path: WritableKeyPath<LayerAdjust, Float> {
        switch self {
        case .exposure: \.exposure
        case .contrast: \.contrast
        case .highlights: \.highlights
        case .shadows: \.shadows
        case .clarity: \.clarity
        case .warmth: \.temperature
        case .tint: \.tint
        case .saturation: \.saturation
        }
    }

    /** The photo's dial that counts the same way. */
    private var like: EditDial { self == .exposure ? .exposure : .contrast }
    var range: ClosedRange<Float> { like.limits }
    var nudge: Float { like.nudge }

    func set(_ v: Float, on a: inout LayerAdjust, stepped: Bool = true) {
        a[keyPath: path] = min(max(stepped ? like.snapped(v) : v, range.lowerBound), range.upperBound)
    }

    func text(_ v: Float, turning: Bool = false) -> String { like.text(v, turning: turning) }
    func ticks(at v: Float, reach: Float, in range: ClosedRange<Float>) -> [EditDial.Tick] { like.ticks(at: v, reach: reach, in: range) }
    func dragged(from start: Float, travel: Float, in range: ClosedRange<Float>) -> Float { like.dragged(from: start, travel: travel, in: range) }
}

/**
 * Where the frame of a photo stands in its image, for masks copied to a photo with another crop or turn: they land at the same place of
 * the frame, and a circle stays a circle. The lens's own bending is left out: it moves a mask by less than its feather.
 */
struct MaskFrame: Equatable, Codable {
    /** Output pixel to image pixel, 3 x 3. */
    let toImage: [Double]
    let width: Double
    let height: Double
    let image: MaskMath

    init(_ lens: LensTransform) {
        toImage = lens.outToImage
        width = Double(lens.outputWidth)
        height = Double(lens.outputHeight)
        image = MaskMath(width: Double(lens.width), height: Double(lens.height))
    }

    init(toImage: [Double], width: Double, height: Double, image: MaskMath) {
        self.toImage = toImage
        self.width = width
        self.height = height
        self.image = image
    }

    /** The frame in fractions of the image: the same for two photos that differ in size alone. */
    private var corners: [SIMD2<Double>] {
        [SIMD2(0, 0), SIMD2(1, 0), SIMD2(0, 1)].map {
            let p = LensTransform.project(toImage, $0.x * width, $0.y * height)
            return SIMD2(p[0] / image.width, p[1] / image.height)
        }
    }

    func isLike(_ o: MaskFrame) -> Bool { zip(corners, o.corners).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) < 0.001 } }

    /** [layers] of a photo framed as this, for one framed as [to]. */
    func carried(_ layers: [MaskLayer], to: MaskFrame) -> [MaskLayer] {
        guard !isLike(to) else { return layers }
        let inverse = Mat3.inverse(toImage)
        func map(_ x: Float, _ y: Float) -> SIMD2<Double> {
            let o = LensTransform.project(inverse, Double(x) * image.width, Double(y) * image.height)
            let p = LensTransform.project(to.toImage, o[0] / width * to.width, o[1] / height * to.height)
            return SIMD2(p[0], p[1])
        }
        // Sizes go by the frames' long sides, angles by which way is up.
        let scale = max(to.width, to.height) / max(width, height) * to.unit / unit * image.long / to.image.long
        let turn = to.angle - angle
        func at(_ p: SIMD2<Double>) -> (x: Float, y: Float) {
            (Float(min(max(p.x / to.image.width, -1), 2)), Float(min(max(p.y / to.image.height, -1), 2)))
        }
        func radius(_ r: Float) -> Float { min(max(r * Float(scale), 0.005), 2.9) }
        // The shape's own direction taken along, not the turn added: between a mirrored frame and one that is not, a
        // tilt leans the other way.
        func degrees(_ a: Float, _ cx: Float, _ cy: Float) -> Float {
            let r = Double(a) * .pi / 180, d = image.long / 100
            let p = map(cx, cy), q = map(cx + Float(cos(r) * d / image.width), cy + Float(sin(r) * d / image.height))
            guard hypot(q.x - p.x, q.y - p.y) > 0 else { return Float(MaskMath.wrapped(Double(a) + turn * 180 / .pi)) }
            return Float(MaskMath.wrapped(atan2(q.y - p.y, q.x - p.x) * 180 / .pi))
        }
        return layers.map { l in
            var out = l
            switch l.shape {
            case let .linear(x0, y0, x1, y1, curve):
                let a = at(map(x0, y0)), b = at(map(x1, y1))
                out.shape = .linear(x0: a.x, y0: a.y, x1: b.x, y1: b.y, curve: curve)
            case let .radial(cx, cy, rx, ry, angle, feather):
                guard LayerKind(l) != .whole else { break }
                let c = at(map(cx, cy))
                out.shape = .radial(cx: c.x, cy: c.y, rx: radius(rx), ry: radius(ry), angle: degrees(angle, cx, cy), feather: feather)
            case let .stripe(cx, cy, rx, ry, angle, feather, bend, taper):
                let c = at(map(cx, cy))
                out.shape = .stripe(cx: c.x, cy: c.y, rx: radius(rx), ry: radius(ry), angle: degrees(angle, cx, cy), feather: feather, bend: bend, taper: taper)
            case .brush: break
            }
            out.strokes = l.strokes.map { s in
                var t = s
                t.radius = min(max(s.radius * Float(scale), Masks.minBrushRadius), Masks.maxBrushRadius)
                for i in stride(from: 0, to: s.points.count - 1, by: 2) {
                    let p = at(map(s.points[i], s.points[i + 1]))
                    t.points[i] = p.x
                    t.points[i + 1] = p.y
                }
                t.id = Self.carriedId(t)
                return t
            }
            return out
        }
    }

    /**
     * Another stroke for the raster, which draws only what is new under an id it knows (`MaskMath.moved`). The same place gives
     * the same id, or a paste of what a photo has already would look like a change.
     */
    private static func carriedId(_ s: BrushStroke) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325  // FNV-1a
        func add(_ byte: UInt8) { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        s.id.utf8.forEach(add)
        for v in [s.radius] + s.points { withUnsafeBytes(of: v.bitPattern.littleEndian) { $0.forEach(add) } }
        return "carried-" + String(hash, radix: 16)
    }

    /** Image pixels to an output pixel, and the angle of the output's x axis in the image, at the frame's middle. */
    private var across: SIMD2<Double> {
        let a = LensTransform.project(toImage, width / 2, height / 2), b = LensTransform.project(toImage, width / 2 + 1, height / 2)
        return SIMD2(b[0] - a[0], b[1] - a[1])
    }
    private var unit: Double { hypot(across.x, across.y) }
    private var angle: Double { atan2(across.y, across.x) }
}
