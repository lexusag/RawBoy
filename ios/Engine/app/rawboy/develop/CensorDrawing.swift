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
    /** What a drag on a shape does: draws a new one, or pulls one of the handles. */
    public enum Handle: CaseIterable, Sendable { case new, move, rx, ry, turn }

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

    /** The outline as a closed polygon, image pixels. */
    public func outline(_ width: CGFloat, _ height: CGFloat) -> [CGPoint] {
        switch kind {
        case .ellipse:
            return (0..<72).map { i in
                let t = CGFloat(i) / 36 * .pi
                return point(cos(t), sin(t), width, height)
            }
        case .rect:
            let c = Self.corner * CGFloat(min(rx, ry))
            return (0..<40).map { i in
                let quarter = i / 10
                let t = (CGFloat(quarter) + CGFloat(i % 10) / 9) / 2 * .pi
                let sx: CGFloat = quarter == 0 || quarter == 3 ? 1 : -1
                let sy: CGFloat = quarter < 2 ? 1 : -1
                let u = sx + c * (cos(t) - sx) / CGFloat(rx)
                let v = sy + c * (sin(t) - sy) / CGFloat(ry)
                return point(u, v, width, height)
            }
        }
    }

    /**
     * This shape, as it was when the drag began at [from], with [handle] dragged to [to]. [even] (Shift): a new shape is a
     * circle or a square, a turn goes in steps of 15 degrees. A new ellipse grows from its middle, a rectangle from the
     * corner pressed.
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
        case .rx: s.rx = radius(abs(u))
        case .ry: s.ry = radius(abs(v))
        case .turn:
            let degrees = atan2(dy, dx) * 180 / .pi
            s.angle = Float(even ? (degrees / 15).rounded() * 15 : degrees)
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
}
