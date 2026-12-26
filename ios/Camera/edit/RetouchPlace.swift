import CoreGraphics
import RawBoyEngine

/** Where a place of the photo is in the editor's view, and the other way round. In points of the view; the photo's side in fractions of the decoded image, as edits keep it. */
struct RetouchPlace {
    private let lens: LensTransform
    private let left: CGFloat, top: CGFloat
    /** Points of one pixel of the finished photo. */
    private let scale: CGFloat

    /** [view]: in pixels, [density] of them to a point; [center] and [zoom] are the zoomed view's, nil: the whole photo. */
    init?(lens: LensTransform, view: (width: Int, height: Int), density: CGFloat, center: (Float, Float)?, zoom: Float) {
        guard view.width > 0, view.height > 0, lens.outputWidth > 0, density > 0 else { return nil }
        self.lens = lens
        let w = lens.outputWidth, h = lens.outputHeight
        let r = center.map { ZoomMath.zoomedRect(cx: $0.0, cy: $0.1, viewW: view.width, viewH: view.height, imgW: w, imgH: h, scale: zoom) }
            ?? ZoomMath.fitRect(viewW: view.width, viewH: view.height, imgW: w, imgH: h, frame: 0)
        left = CGFloat(r[0]) / density
        top = CGFloat(r[1]) / density
        scale = CGFloat(r[2]) / CGFloat(w) / density
    }

    /** nil: beside the photo. */
    func image(_ p: CGPoint) -> SIMD2<Float>? {
        let x = Double((p.x - left) / scale), y = Double((p.y - top) / scale)
        guard x >= 0, y >= 0, x <= Double(lens.outputWidth), y <= Double(lens.outputHeight) else { return nil }
        let s = lens.source(x, y)
        return SIMD2(min(max(Float(s[0] / Double(lens.width)), 0), 1), min(max(Float(s[1] / Double(lens.height)), 0), 1))
    }

    func screen(_ p: SIMD2<Float>) -> CGPoint {
        let o = lens.output(Double(p.x) * Double(lens.width), Double(p.y) * Double(lens.height))
        return CGPoint(x: left + CGFloat(o[0]) * scale, y: top + CGFloat(o[1]) * scale)
    }

    /** The upright rectangle around [r] as it lies on the screen. */
    func screen(_ r: CGRect) -> CGRect {
        let c = [(r.minX, r.minY), (r.maxX, r.minY), (r.maxX, r.maxY), (r.minX, r.maxY)].map { screen(SIMD2(Float($0.0), Float($0.1))) }
        let x = c.map(\.x), y = c.map(\.y)
        return CGRect(x: x.min()!, y: y.min()!, width: x.max()! - x.min()!, height: y.max()! - y.min()!)
    }

    /** A brush's [radius] (fractions of the image's long side) at [p], in points. */
    func radius(_ radius: Float, at p: SIMD2<Float>) -> CGFloat {
        let step = Double(radius) * Double(max(lens.width, lens.height)) / Double(lens.width)
        let a = screen(p), b = screen(SIMD2(p.x < 0.5 ? p.x + Float(step) : p.x - Float(step), p.y))
        return hypot(b.x - a.x, b.y - a.y)
    }
}
