import Foundation

/**
 One shot's Bayer raw as `CfaFit` needs it: 16-bit samples in sensor orientation, row by row, and what turns them into
 light. Used to lay a double exposure's second shot, taken with another lens, onto the first shot's raw.
 */
struct CfaRaw {
    let width: Int
    let height: Int
    /** `width * height` samples. */
    let samples: [UInt16]
    /** Colour of each 2x2 site, row-major: 0 = R, 1 = G, 2 = B. */
    let cfa: [Int]
    /** Black level of each 2x2 site, row-major. */
    let black: [Float]
    let white: Float
    /** The camera's as-shot neutral (camera RGB of a grey under the scene's light). */
    let neutral: [Float]
    /** The photo's EXIF orientation (1-8): how this raw is turned and mirrored for viewing. */
    let orientation: Int
}

/**
 Lays a raw from one lens onto another lens's raw grid, so two shots of different lenses can be stacked as one double
 exposure. Each output photosite samples the same colour of the source bilinearly at the matching point of the picture
 as composed: both raws are turned upright by their orientation, the source's view is centred over the target's and
 scaled so it covers it (cropping the rest), then taken back into the source's sensor coordinates. Levels go from the
 source's black/white to the target's and the source's white balance is moved onto the target camera's (grey stays grey
 under the same light). Clipped highlights stay clipped. A port of Android's `CfaFit.kt` (which also swaps the lens
 shading map; the iPhone's DNGs carry none here); keep the two in step.
 */
enum CfaFit {
    /** Fraction of white above which a source sample counts as clipped and lands on the target's white. */
    static let clip: Float = 0.98

    /** Whether [b] can be stacked on [a] as it is: same size, colours, white level and orientation. */
    static func same(_ a: CfaRaw, _ b: CfaRaw) -> Bool {
        a.width == b.width && a.height == b.height && a.cfa == b.cfa && a.white == b.white && a.orientation == b.orientation
    }

    /**
     * Whether [b] stacks on [a] without resampling: [same], blacks within 1 DN and as-shot neutrals within 2%. The
     * white balance drifts a little between two frames of one lens; resampling for that cost time and softened green.
     */
    static func closeEnough(_ a: CfaRaw, _ b: CfaRaw) -> Bool {
        guard same(a, b), a.black.count == b.black.count, a.neutral.count == b.neutral.count else { return false }
        for i in a.black.indices where abs(a.black[i] - b.black[i]) > 1 { return false }
        for i in a.neutral.indices {
            let x = a.neutral[i], y = b.neutral[i]
            if x <= 0 || y <= 0 || abs(x / y - 1) > 0.02 { return false }
        }
        return true
    }

    /** Whether EXIF orientation [o] swaps width and height for viewing. */
    static func swapsAxes(_ o: Int) -> Bool { (5...8).contains(o) }

    /** EXIF orientation [o]: a point of the stored image (fractions) to where it shows upright. */
    static func toUpright(_ o: Int, _ u: Float, _ v: Float) -> (Float, Float) {
        switch o {
        case 2: return (1 - u, v)
        case 3: return (1 - u, 1 - v)
        case 4: return (u, 1 - v)
        case 5: return (v, u)
        case 6: return (1 - v, u)
        case 7: return (1 - v, 1 - u)
        case 8: return (v, 1 - u)
        default: return (u, v)
        }
    }

    /** The inverse of `toUpright`: an upright point back to the stored image. */
    static func fromUpright(_ o: Int, _ x: Float, _ y: Float) -> (Float, Float) {
        toUpright(o == 6 ? 8 : o == 8 ? 6 : o, x, y)
    }

    /** Per-colour gains taking [from]'s white balance onto [to]'s, green 1. */
    static func gains(from: [Float], to: [Float]) -> [Float] {
        let r = (0..<3).map { c in from[c] > 0 ? to[c] / from[c] : 1 }
        let g = r[1] > 0 ? r[1] : 1
        return r.map { $0 / g }
    }

    /** [src] on [dst]'s grid: `dst.width * dst.height` samples in [dst]'s levels, ready to stack with it. */
    static func fit(_ src: CfaRaw, onto dst: CfaRaw) -> [UInt16] {
        let gain = gains(from: src.neutral, to: dst.neutral)
        let swapD = swapsAxes(dst.orientation), swapS = swapsAxes(src.orientation)
        let dw = Float(swapD ? dst.height : dst.width), dh = Float(swapD ? dst.width : dst.height)
        let sw = Float(swapS ? src.height : src.width), sh = Float(swapS ? src.width : src.height)
        let scale = min(sw / dw, sh / dh)
        let srcBlack: [Float] = (0..<3).map { c in
            let v = (0..<4).filter { src.cfa[$0] == c }.map { src.black[$0] }
            return v.isEmpty ? 0 : v.reduce(0, +) / Float(v.count)
        }
        // Turning, scaling and cropping are affine: worked out from three points rather than per pixel.
        func srcPoint(_ x: Float, _ y: Float) -> (Float, Float) {
            let (ux, uy) = toUpright(dst.orientation, x / Float(dst.width), y / Float(dst.height))
            let px = (ux * dw - dw / 2) * scale + sw / 2
            let py = (uy * dh - dh / 2) * scale + sh / 2
            let (su, sv) = fromUpright(src.orientation, px / sw, py / sh)
            return (su * Float(src.width), sv * Float(src.height))
        }
        let (ox, oy) = srcPoint(0.5, 0.5)
        let (x1, y1) = srcPoint(1.5, 0.5)
        let (x2, y2) = srcPoint(0.5, 1.5)
        let xx = x1 - ox, xy = y1 - oy, yx = x2 - ox, yy = y2 - oy
        let sites: [[Int]] = (0..<3).map { c in (0..<4).filter { src.cfa[$0] == c } }
        var out = [UInt16](repeating: 0, count: dst.width * dst.height)
        let width = dst.width, height = dst.height
        let bands = max(1, min(64, height / 16))
        src.samples.withUnsafeBufferPointer { samples in
            out.withUnsafeMutableBufferPointer { outBuf in
                let o = outBuf.baseAddress!
                // Rows are independent: spread over the cores.
                DispatchQueue.concurrentPerform(iterations: bands) { band in
                    let y0 = band * height / bands, y1 = (band + 1) * height / bands
                    for y in y0..<y1 {
                        for x in 0..<width {
                            let site = (y & 1) * 2 + (x & 1)
                            let colour = dst.cfa[site]
                            let sx = ox + Float(x) * xx + Float(y) * yx - 0.5
                            let sy = oy + Float(x) * xy + Float(y) * yy - 0.5
                            var raw: Float = 0
                            for s in sites[colour] {
                                raw += lattice(samples, src.width, src.height, s & 1, s >> 1, sx, sy)
                            }
                            raw /= Float(max(1, sites[colour].count))
                            let range = src.white - srcBlack[colour]
                            var n: Float = range > 0 ? (raw - srcBlack[colour]) / range : 0
                            n = n >= clip ? 1 : min(1, max(0, n * gain[colour]))
                            let b = dst.black[site]
                            let value = b + n * (dst.white - b)
                            o[y * width + x] = UInt16(min(65535, max(0, value + 0.5)))
                        }
                    }
                }
            }
        }
        return out
    }

    /** Bilinear over the samples at (ox + 2i, oy + 2j); points past the edge take the nearest site. */
    private static func lattice(_ s: UnsafeBufferPointer<UInt16>, _ width: Int, _ height: Int, _ ox: Int, _ oy: Int,
                                _ x: Float, _ y: Float) -> Float {
        let cols = (width - ox + 1) / 2, rows = (height - oy + 1) / 2
        let fx = min(max((x - Float(ox)) * 0.5, 0), Float(cols - 1))
        let fy = min(max((y - Float(oy)) * 0.5, 0), Float(rows - 1))
        let i0 = Int(fx), j0 = Int(fy)
        let i1 = min(i0 + 1, cols - 1), j1 = min(j0 + 1, rows - 1)
        let ax = fx - Float(i0), ay = fy - Float(j0)
        let r0 = (oy + 2 * j0) * width + ox, r1 = (oy + 2 * j1) * width + ox
        let a = Float(s[r0 + 2 * i0]), b = Float(s[r0 + 2 * i1])
        let c = Float(s[r1 + 2 * i0]), d = Float(s[r1 + 2 * i1])
        let top = a + (b - a) * ax, bottom = c + (d - c) * ax
        return top + (bottom - top) * ay
    }
}
