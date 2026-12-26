import CoreGraphics
import Foundation
import RawBoyEngine

/** Where the photo's image lies in the editor's view: masks are kept in the image, fingers and outlines are on the screen (pixels). */
struct MaskPlace {
    let lens: LensTransform
    let math: MaskMath
    /** The photo on screen: left, top, width, height. */
    private let rect: [Double]
    /** Screen pixels of one pixel of the finished photo. */
    let scale: Double
    /** How many times larger than the whole photo it is shown. */
    let zoom: Double
    let view: SIMD2<Double>

    init?(lens: LensTransform, view: (width: Int, height: Int), center: (Float, Float)?, scale: Float) {
        guard view.width > 0, view.height > 0 else { return nil }
        self.lens = lens
        math = MaskMath(width: Double(lens.width), height: Double(lens.height))
        let w = lens.outputWidth, h = lens.outputHeight
        let fit = ZoomMath.fitRect(viewW: view.width, viewH: view.height, imgW: w, imgH: h, frame: 0)
        let r = center.map { ZoomMath.zoomedRect(cx: $0.0, cy: $0.1, viewW: view.width, viewH: view.height, imgW: w, imgH: h, scale: scale) } ?? fit
        rect = r.map(Double.init)
        self.scale = rect[2] / Double(w)
        zoom = rect[2] / Double(fit[2])
        self.view = SIMD2(Double(view.width), Double(view.height))
    }

    func image(_ p: SIMD2<Double>) -> SIMD2<Double> {
        let s = lens.source((p.x - rect[0]) / scale, (p.y - rect[1]) / scale)
        return SIMD2(s[0], s[1])
    }

    func screen(_ p: SIMD2<Double>) -> SIMD2<Double> {
        let o = lens.output(p.x, p.y)
        return SIMD2(rect[0] + o[0] * scale, rect[1] + o[1] * scale)
    }

    /** The part of the photo that is on screen. */
    private var seen: (min: SIMD2<Double>, max: SIMD2<Double>) {
        (SIMD2(max(rect[0], 0), max(rect[1], 0)), SIMD2(min(rect[0] + rect[2], view.x), min(rect[1] + rect[3], view.y)))
    }

    var middle: SIMD2<Double> { (seen.min + seen.max) / 2 }

    /** The corners of what is on screen, in the image: a gradient's lines go from edge to edge. */
    var corners: [SIMD2<Double>] {
        let (a, b) = seen
        return [a, SIMD2(b.x, a.y), b, SIMD2(a.x, b.y)].map(image)
    }

    /** Sky and ground start at their own side of what is on screen, the full effect outwards; the others in the middle. */
    func new(_ way: LayerWay, name: String) -> MaskLayer {
        switch way {
        case .sky: new(way.kind, name: name, at: -Self.side, up: true)
        case .ground: new(way.kind, name: name, at: Self.side)
        case .radial, .brush, .whole: new(way.kind, name: name)
        }
    }

    /** How far from the middle a gradient's own middle is, in heights of what is on screen. */
    private static let side = 0.15

    /** A new mask on what is on screen, upright there: [at] heights below its middle, or turned over ([up]). */
    func new(_ kind: LayerKind, name: String, at: Double = 0, up: Bool = false) -> MaskLayer {
        let (a, b) = seen, x = (a.x + b.x) / 2
        let top = image(SIMD2(x, a.y)), bottom = image(SIMD2(x, b.y)), way = bottom - top
        let length = max(hypot(way.x, way.y), 1)
        return math.new(kind, name: name, centre: image(middle) + way * at, height: length, down: way / (up ? -length : length))
    }

    /** Screen pixels of a brush's radius (long sides of the image) at a place of the image. */
    func radius(_ r: Float, at p: SIMD2<Double>) -> Double {
        let a = screen(p), b = screen(p + SIMD2(Double(r) * math.long, 0))
        return hypot(b.x - a.x, b.y - a.y)
    }

    /** [p], kept so far inside what is on screen that a whole handle shows. */
    func inside(_ p: SIMD2<Double>, unit: Double) -> SIMD2<Double> {
        let (a, b) = seen, m = 22 * unit
        func kept(_ v: Double, _ lo: Double, _ hi: Double) -> Double { hi - lo < 2 * m ? (lo + hi) / 2 : min(max(v, lo + m), hi - m) }
        return SIMD2(kept(p.x, a.x, b.x), kept(p.y, a.y, b.y))
    }

    func isSeen(_ p: SIMD2<Double>) -> Bool {
        let (a, b) = seen
        return p.x >= a.x - 1 && p.x <= b.x + 1 && p.y >= a.y - 1 && p.y <= b.y + 1
    }

    /** The middle of something [half] large, moved so that all of it is on the photo. */
    func clamped(_ p: SIMD2<Double>, half: SIMD2<Double>) -> SIMD2<Double> {
        let (a, b) = seen
        let low: SIMD2<Double> = a + half, high: SIMD2<Double> = b - half
        return SIMD2<Double>(min(max(p.x, low.x), max(high.x, low.x)), min(max(p.y, low.y), max(high.y, low.y)))
    }

    /** What a finger can take hold of, on the screen; [unit]: pixels of a point. A handle of an edge beyond the photo waits at the photo's edge. */
    func handles(_ l: MaskLayer, unit: Double) -> [(grip: MaskGrip, at: SIMD2<Double>)] {
        ends(l, unit: unit).map { ($0.grip, inside($0.at, unit: unit)) }
    }

    private func ends(_ l: MaskLayer, unit: Double) -> [(grip: MaskGrip, at: SIMD2<Double>)] {
        if LayerKind(l) == .whole { return [] }
        if let e = math.ellipse(l) {
            let c = screen(e.centre)
            let sides = [(1.0, 0.0), (0, 1), (-1, 0), (0, -1)].map { screen(e.at($0.0, $0.1)) }
            // Around something small, a face in a group, they all stand outside it, or they would hide it.
            let small = sides.contains { hypot($0.x - c.x, $0.y - c.y) < 44 * unit }
            func off(_ p: SIMD2<Double>, _ by: Double) -> SIMD2<Double> { p + (p - c) / max(hypot(p.x - c.x, p.y - c.y), 1) * by * unit }
            // Out from the edge at the lower right of the screen, however the ellipse is turned.
            let edge = [(1.0, 1.0), (-1, 1), (-1, -1), (1, -1)].map { screen(e.at($0.0 * 0.7071, $0.1 * 0.7071)) }
                .max { ($0.x + $0.y) < ($1.x + $1.y) } ?? c
            let all: SIMD2<Double> = small ? off(c + c - edge, 26) : c
            var out: [(grip: MaskGrip, at: SIMD2<Double>)] = []
            for (i, p) in sides.enumerated() { out.append((.side(i), small ? off(p, 18) : p)) }
            out.append((.turn, off(edge, 26)))
            out.append((.all, all))
            return out
        }
        guard let g = math.line(l) else { return [] }
        let mid = (g.start + g.end) / 2, m = screen(mid), v = g.end - g.start, dir = v / max(hypot(v.x, v.y), 1), side = SIMD2(-dir.y, dir.x)
        // On the middle line, bent as it is, to the right on the screen.
        let step = screen(mid + side * 100) - m, away = 92 * unit * 100 / max(hypot(step.x, step.y), 1e-3) * (step.x < -1e-3 ? -1 : 1)
        let knob = mid + side * away - dir * Double(Masks.curveOffset(curve: g.bend, s: Float(away), long: Float(math.long)))
        return [(.start, screen(g.start)), (.end, screen(g.end)), (.turn, screen(knob)), (.all, m)]
    }

    /** The handle under a finger at [p]. */
    func grip(_ l: MaskLayer, at p: SIMD2<Double>, unit: Double) -> MaskGrip? {
        let near = handles(l, unit: unit).map { ($0.grip, hypot($0.at.x - p.x, $0.at.y - p.y)) }.min { $0.1 < $1.1 }
        return near.flatMap { $0.1 <= 22 * unit ? $0.0 : nil }
    }

    /** Whether [p] is on the mask or close to it: two fingers there turn and size it, elsewhere they zoom the photo. */
    func isOn(_ l: MaskLayer, _ p: SIMD2<Double>) -> Bool {
        let q = image(p)
        if LayerKind(l) == .whole { return false }
        if let e = math.ellipse(l) {
            let d = MaskMath.turned(q - e.centre, -e.angle)
            return hypot(d.x / max(e.rx, 1), d.y / max(e.ry, 1)) < 1.25
        }
        guard let g = math.line(l) else { return false }
        let v = g.end - g.start, t = ((q - g.start) * v).sum() / max((v * v).sum(), 1)
        return t > -0.5 && t < 1.5
    }

    /** What two fingers that went from [a], [b] to [c], [d] (screen) do to a mask. */
    func move(_ a: SIMD2<Double>, _ b: SIMD2<Double>, to c: SIMD2<Double>, _ d: SIMD2<Double>) -> MaskMove {
        let (a, b, c, d) = (image(a), image(b), image(c), image(d))
        let v = b - a, w = d - c, was = hypot(v.x, v.y), now = hypot(w.x, w.y)
        guard was > 1, now > 1 else { return MaskMove() }
        let cross: Double = v.x * w.y - v.y * w.x, along: Double = v.x * w.x + v.y * w.y
        let from: SIMD2<Double> = (a + b) / 2, to: SIMD2<Double> = (c + d) / 2
        return MaskMove(pivot: from, shift: to - from, scale: now / was, turn: atan2(cross, along))
    }
}
