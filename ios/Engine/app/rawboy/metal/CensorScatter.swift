import Foundation

/**
 * Bloom's wide tail and the anamorphic flare's source without the light under the censor layers. Both are made from the
 * whole photo on the CPU, so a covered lamp would still throw its glow and its streak out from under the cover. Made
 * again only when the cover, or the photo, changes. Port of web's CensorScatter.ts. Not thread-safe (one per renderer).
 */
final class CensorScatter {
    private struct Made {
        var source: [UInt16]
        var values: CensorUniforms.Values
        var rasters: [(CensorRaster, Int)?]
        var image: PreviewImage
    }

    private var tailMade: Made?
    private var flareMade: Made?

    /** `tail` scattered again from `halo` (the boosted 512 px copy) without the light under the cover. */
    func tail(_ c: CensorUniforms, halo: PreviewImage?, tail: PreviewImage) -> PreviewImage {
        guard c.values.count > 0, let halo else { return tail }
        return Self.cached(&tailMade, c, tail) {
            BloomTail.scatter(Self.uncoveredTail(halo, c, tail.width, tail.height / BloomTail.bands))
        }
    }

    func flare(_ c: CensorUniforms, _ flare: PreviewImage) -> PreviewImage {
        guard c.values.count > 0 else { return flare }
        return Self.cached(&flareMade, c, flare) { FlareSource.masked(flare) { Self.cover(c, $0, $1) } }
    }

    /** The layers' looks; the rest of `kind` (the variation's seed...) doesn't move a cover's edge. */
    private static func effects(_ v: CensorUniforms.Values) -> [Float] { stride(from: 0, to: v.kind.count, by: 4).map { v.kind[$0] } }

    private static func cached(_ slot: inout Made?, _ c: CensorUniforms, _ img: PreviewImage, _ make: () -> PreviewImage) -> PreviewImage {
        if let m = slot, m.source.withUnsafeBufferPointer({ $0.baseAddress }) == img.pixels.withUnsafeBufferPointer({ $0.baseAddress }),
           m.values.count == c.values.count, effects(m.values) == effects(c.values), m.values.shape == c.values.shape, m.values.turn == c.values.turn, m.values.param == c.values.param,
           m.values.edge == c.values.edge,
           m.rasters.count == c.rasters.count,
           zip(m.rasters, c.rasters).allSatisfy({ $0?.0 === $1 && ($0 == nil || $0?.1 == $1?.version) }) {
            return m.image
        }
        let versions = c.rasters.map { r in r.map { ($0, $0.version) } }
        let image = make()
        slot = Made(source: img.pixels, values: c.values, rasters: versions, image: image)
        return image
    }

    /** The looks with a hard edge of their own, as the shader numbers them. */
    private static let inkIds = Set(CensorEffect.allCases.filter(\.isInk).map(\.shaderId))

    /**
     * How much of an image of `w` x `h` cells the censor layers cover (0..1 per cell, row 0 = top), the CPU's twin of
     * censor.frag's coverage(), or of its hard edges for stripes and tape.
     */
    static func cover(_ c: CensorUniforms, _ w: Int, _ h: Int) -> [Float] {
        var out = [Float](repeating: 0, count: w * h)
        let v = c.values
        let sx = Float(c.source.fullWidth) / Float(w), sy = Float(c.source.fullHeight) / Float(h)
        func step(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
            let t = min(1, max(0, (x - e0) / (e1 - e0)))
            return t * t * (3 - 2 * t)
        }
        for i in 0..<v.count {
            let strength = v.param[i * 4 + 1]
            let first = Int(v.param[i * 4 + 2]), last = first + Int(v.param[i * 4 + 3])
            let fade = v.edge[i]
            let hard = inkIds.contains(v.kind[i * 4])
            // The painted coverage and what was erased, per cell.
            var painted = [Float](repeating: 0, count: w * h)
            var erased = painted
            if i < c.rasters.count, let r = c.rasters[i] {
                r.read { m in
                    for y in 0..<h {
                        let ry = min(r.height - 1, (2 * y + 1) * r.height / (2 * h))
                        for x in 0..<w {
                            let rx = min(r.width - 1, (2 * x + 1) * r.width / (2 * w))
                            let from = (ry * r.width + rx) * 4
                            let (p, e) = (Float(m[from]) / 255, Float(m[from + 1]) / 255)
                            // hardPaint for the hard edges.
                            painted[y * w + x] = hard ? step(0.2, 0.26, p) : p
                            erased[y * w + x] = hard ? step(0.45, 0.55, e) : e
                        }
                    }
                }
            }
            for y in 0..<h {
                for x in 0..<w {
                    let at = y * w + x
                    let px = (Float(x) + 0.5) * sx, py = (Float(y) + 0.5) * sy
                    var cov = painted[at]
                    for o in stride(from: first * 4, to: last * 4, by: 4) {
                        let dx = px - v.shape[o], dy = py - v.shape[o + 1]
                        var a = v.turn[o] * dx + v.turn[o + 1] * dy
                        var b = v.turn[o] * dy - v.turn[o + 1] * dx
                        let hx = v.shape[o + 2], hy = v.shape[o + 3]
                        var soft = v.turn[o + 2]
                        if v.turn[o + 3] > 1.5 {
                            let k = soft
                            if k != 0 {
                                // film_leak.glsl's alongArc.
                                let (ax, ay) = (k * a, 1 - k * b)
                                b = (2 * b - k * (a * a + b * b)) / (1 + hypot(ax, ay))
                                a = atan2(ax, ay) / k
                            }
                            soft = min(0.9, max(0.15, 2 / min(hx, hy)))
                        }
                        var s: Float
                        if hard {
                            let inside = v.turn[o + 3] < 0.5 ? hypot(a / hx, b / hy) <= 1 : abs(a) <= hx && abs(b) <= hy
                            s = inside ? 1 : 0
                        } else if v.turn[o + 3] < 0.5 {
                            s = 1 - step(1 - soft, 1 + fade, hypot(a / hx, b / hy))
                        } else {
                            let m = min(hx, hy)
                            let bx = abs(a) - hx + 0.35 * m, by = abs(b) - hy + 0.35 * m
                            s = 1 - step(-soft * m, fade * m, hypot(max(bx, 0), max(by, 0)) + min(max(bx, by), 0) - 0.35 * m)
                        }
                        s *= 1 - erased[at]
                        cov = max(cov, s)
                    }
                    out[at] = 1 - (1 - out[at]) * (1 - cov * strength)
                }
            }
        }
        return out
    }

    /** `halo` averaged down to `w` x `h` without the light under the cover: the bloom tail's input. */
    private static func uncoveredTail(_ halo: PreviewImage, _ c: CensorUniforms, _ w: Int, _ h: Int) -> PreviewImage {
        let cover = Self.cover(c, halo.width, halo.height)
        var sum = [Float](repeating: 0, count: w * h * 3)
        var n = [Float](repeating: 0, count: w * h)
        for y in 0..<halo.height {
            let ty = min(h - 1, y * h / halo.height)
            for x in 0..<halo.width {
                let t = ty * w + min(w - 1, x * w / halo.width)
                let i = y * halo.width + x
                n[t] += 1
                let k = 1 - cover[i]
                if k <= 0 { continue }
                for ch in 0..<3 { sum[t * 3 + ch] += k * Float(Float16(bitPattern: halo.pixels[i * 3 + ch])) }
            }
        }
        let pixels = sum.indices.map { Float16(sum[$0] / max(1, n[$0 / 3])).bitPattern }
        return PreviewImage(width: w, height: h, pixels: pixels, fullWidth: halo.fullWidth, fullHeight: halo.fullHeight)
    }
}
