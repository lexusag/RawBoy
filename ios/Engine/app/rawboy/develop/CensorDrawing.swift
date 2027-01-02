import Foundation

/**
 * Drawing a Censor cover on the photo, without the view: the brush's stabiliser and what dragging a shape's handles does
 * (the same as the web's CensorOverlay.tsx). Points are image pixels.
 */
public struct CensorStabiliser: Sendable {
    /** The drawn line's end, trailing the pointer, and the last point it put into the stroke. */
    private var line: CGPoint
    private var last: CGPoint
    private var pointer: CGPoint
    /** Pull towards the pointer per sample: 1 = no smoothing, 0.12 at Smoothing 100 (a long, steady trail). */
    private let pull: CGFloat
    /** A new point once the line moved this far: the spline fills between. */
    private let step: CGFloat

    /** A stroke of [radius] (fraction of the long side, [long] pixels) starting at [start]; [smoothing] 0..100. */
    public init(at start: CGPoint, radius: Float, smoothing: Float, long: CGFloat) {
        (line, last, pointer) = (start, start, start)
        pull = 1 - 0.88 * CGFloat(smoothing) / 100
        step = max(0.75, CGFloat(radius) * long * 0.15)
    }

    /** The pointer moved to [p]; the point to add to the stroke, if it is time for one. */
    public mutating func move(to p: CGPoint) -> CGPoint? {
        pointer = p
        line = CGPoint(x: line.x + (p.x - line.x) * pull, y: line.y + (p.y - line.y) * pull)
        if hypot(line.x - last.x, line.y - last.y) < step { return nil }
        last = line
        return line
    }

    /** The pointer lifted: the line catches up with it, unless it is there. */
    public func end() -> CGPoint? { hypot(pointer.x - last.x, pointer.y - last.y) > 0.5 ? pointer : nil }
}

extension CensorShape {
    /** What a drag on a shape does: draws a new one, or pulls one of the handles ([bend]: a stripe's, halfway to its end). */
    public enum Handle: CaseIterable, Sendable { case new, move, rx, ry, turn, bend }

    /** The smallest radius, and what a click without a drag makes (fractions of the long side). */
    public static let minRadius: Float = 0.003
    public static let clickRadius: Float = 0.05
    /** A rectangle's corner radius over its short half side (censor.frag's shapeCover). */
    private static let corner: CGFloat = 0.35

    /** The point at (u, v) in the shape's own frame (its outline at 1), image pixels of a [width] x [height] photo. */
    public func point(_ u: CGFloat, _ v: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGPoint {
        let long = max(width, height)
        let a = CGFloat(angle) * .pi / 180
        let x = u * CGFloat(rx) * long
        let y = v * CGFloat(ry) * long
        return CGPoint(x: CGFloat(cx) * width + cos(a) * x - sin(a) * y, y: CGFloat(cy) * height + sin(a) * x + cos(a) * y)
    }

    /** The point of the middle line [u] half lengths from the middle, image pixels: where a bent stripe's handles lie. */
    public func along(_ u: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGPoint {
        let p = at(u * CGFloat(rx))
        return point(p.x / CGFloat(rx), p.y / CGFloat(ry), width, height)
    }

    /** The point of its own, unturned frame [along] from the middle on its middle line and [across] from it (fractions of the long side). */
    private func at(_ along: CGFloat, _ across: CGFloat = 0) -> CGPoint {
        let k = CGFloat(curve)
        if k == 0 { return CGPoint(x: along, y: across) }
        // From the arc's centre; what lies past it on the inside is the centre.
        let r = max(0, 1 - k * across) / k
        return CGPoint(x: sin(k * along) * r, y: 1 / k - cos(k * along) * r)
    }

    /**
     * The outline in the shape's own, unturned frame (fractions of the long side), [grow] wider on every side: a stripe's
     * where its soft edge ends. The same shape as censor.frag's shapeCover (`square`: as the looks with a hard edge draw it).
     */
    func outline(grow: CGFloat = 0, square: Bool = false) -> [CGPoint] {
        let (rx, ry) = (CGFloat(rx), CGFloat(ry))
        if kind == .ellipse {
            return (0..<72).map { i in
                let t = CGFloat(i) / 36 * .pi
                return CGPoint(x: (rx + grow) * cos(t), y: (ry + grow) * sin(t))
            }
        }
        let c = square ? 0 : Self.corner * min(rx, ry)
        var out: [CGPoint] = []
        func add(_ along: CGFloat, _ across: CGFloat) { out.append(at(along, across)) }
        for quarter in 0..<4 {
            let sx: CGFloat = quarter == 0 || quarter == 3 ? 1 : -1
            let sy: CGFloat = quarter < 2 ? 1 : -1
            for i in 0..<10 {
                let t = (CGFloat(quarter) + CGFloat(i) / 9) / 2 * .pi
                add(sx * (rx - c) + (c + grow) * cos(t), sy * (ry - c) + (c + grow) * sin(t))
            }
            // A bent stripe's long sides are curves.
            if curve != 0, quarter % 2 == 0 {
                for i in 1..<24 { add(sx * (rx - c) * (1 - CGFloat(i) / 12), sy * (ry + grow)) }
            }
        }
        return out
    }

    /** The outline as a closed polygon, image pixels, [grow] (fraction of the long side) wider on every side. */
    public func outline(_ width: CGFloat, _ height: CGFloat, grow: CGFloat = 0, square: Bool = false) -> [CGPoint] {
        outline(grow: grow, square: square).map { point($0.x / CGFloat(rx), $0.y / CGFloat(ry), width, height) }
    }

    /**
     * This shape, as it was when the drag began at [from], with [handle] dragged to [to]. [even] (Shift): a new shape is a
     * circle or a square, a turn (and a new stripe) goes in steps of 15 degrees. A new ellipse grows from its middle, a
     * rectangle from the corner pressed, a stripe from end to end.
     */
    public func dragged(_ handle: Handle, from: CGPoint, to: CGPoint, even: Bool, _ width: CGFloat, _ height: CGFloat) -> CensorShape {
        let long = max(width, height)
        let a = CGFloat(angle) * .pi / 180
        let c = CGPoint(x: CGFloat(cx) * width, y: CGFloat(cy) * height)
        // The pointer in the shape's own (unturned) frame.
        let (dx, dy) = (to.x - c.x, to.y - c.y)
        var u = cos(a) * dx + sin(a) * dy
        var v = cos(a) * dy - sin(a) * dx
        func radius(_ pixels: CGFloat) -> Float { max(Self.minRadius, Float(pixels / long)) }
        var s = self
        switch handle {
        case .move:
            s.cx += Float((to.x - from.x) / width)
            s.cy += Float((to.y - from.y) / height)
        case .rx:
            // A bent stripe grows with its bend kept: its end moves straight out from its middle.
            let end = at(CGFloat(rx))
            s.rx = radius(CGFloat(rx) * abs(u * end.x + v * end.y) / (end.x * end.x + end.y * end.y))
        case .ry: s.ry = radius(abs(v))
        case .bend: s.bend = bend(towards: Float(u / long), Float(v / long)) ?? bend
        case .turn:
            var turn = atan2(dy, dx)
            // The knob of a bent stripe doesn't lie straight ahead of its middle.
            if curve != 0 { turn -= atan2(from.y - c.y, from.x - c.x) - a }
            s.angle = Self.degrees(turn, even: even)
        case .new where kind == .stripe:
            let l = hypot(dx, dy)
            if l > 2 * CGFloat(Self.minRadius) * long { s.angle = Self.degrees(atan2(dy, dx), even: even) }
            let t = CGFloat(s.angle) * .pi / 180
            s.cx = Float((c.x + cos(t) * l / 2) / width)
            s.cy = Float((c.y + sin(t) * l / 2) / height)
            s.rx = radius(l / 2)
        case .new:
            if even {
                let m = max(abs(u), abs(v))
                (u, v) = (u < 0 ? -m : m, v < 0 ? -m : m)
            }
            if kind == .rect {
                let (mx, my) = (u / 2, v / 2)
                s.cx = Float((c.x + cos(a) * mx - sin(a) * my) / width)
                s.cy = Float((c.y + sin(a) * mx + cos(a) * my) / height)
                (u, v) = (mx, my)
            }
            s.rx = radius(abs(u))
            s.ry = radius(abs(v))
        }
        return s
    }

    /** [radians] as an angle (-180...180), in steps of 15 degrees when [even]. */
    private static func degrees(_ radians: CGFloat, even: Bool) -> Float {
        let d = (radians * 180 / .pi).remainder(dividingBy: 360)
        return Float(even ? (d / 15).rounded() * 15 : d)
    }
}
