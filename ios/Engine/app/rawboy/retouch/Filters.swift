import Foundation

/** Small image filters shared by skin detection and brush masks. */
enum Filters {
    /** Mean over a (2r+1)^2 window via an integral image, clamped at the borders. */
    static func box(_ src: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
        var sat = [Double](repeating: 0, count: (w + 1) * (h + 1))
        for y in 0..<h {
            var row = 0.0
            for x in 0..<w {
                row += Double(src[y * w + x])
                sat[(y + 1) * (w + 1) + x + 1] = sat[y * (w + 1) + x + 1] + row
            }
        }
        var out = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let y0 = max(0, y - r)
            let y1 = min(h, y + r + 1)
            for x in 0..<w {
                let x0 = max(0, x - r)
                let x1 = min(w, x + r + 1)
                let sum = sat[y1 * (w + 1) + x1] - sat[y0 * (w + 1) + x1] - sat[y1 * (w + 1) + x0] + sat[y0 * (w + 1) + x0]
                out[y * w + x] = Float(sum / Double((y1 - y0) * (x1 - x0)))
            }
        }
        return out
    }

    /**
     * 3-channel RGB colour guided filter (He et al. 2013): refines mask [p] using interleaved 0..1 RGB guide [rgb].
     * Solves the 3x3 symmetric positive-definite covariance system (Sigma + eps*I) a = cov(I, p) per pixel so
     * isoluminant colour boundaries (hairlines, red clothing, glasses rims, beards) stay razor-sharp.
     */
    static func guidedFilterColor(_ rgb: [Float], _ p: [Float], _ w: Int, _ h: Int, radius: Int, eps: Float) -> [Float] {
        let n = w * h
        guard n > 0, rgb.count >= n * 3, p.count >= n else { return p }
        var r = [Float](repeating: 0, count: n)
        var g = [Float](repeating: 0, count: n)
        var b = [Float](repeating: 0, count: n)
        var rp = [Float](repeating: 0, count: n)
        var gp = [Float](repeating: 0, count: n)
        var bp = [Float](repeating: 0, count: n)
        var rr = [Float](repeating: 0, count: n)
        var rg = [Float](repeating: 0, count: n)
        var rb = [Float](repeating: 0, count: n)
        var gg = [Float](repeating: 0, count: n)
        var gb = [Float](repeating: 0, count: n)
        var bb = [Float](repeating: 0, count: n)

        for i in 0..<n {
            let rv = rgb[i * 3], gv = rgb[i * 3 + 1], bv = rgb[i * 3 + 2], pv = p[i]
            r[i] = rv; g[i] = gv; b[i] = bv
            rp[i] = rv * pv; gp[i] = gv * pv; bp[i] = bv * pv
            rr[i] = rv * rv; rg[i] = rv * gv; rb[i] = rv * bv
            gg[i] = gv * gv; gb[i] = gv * bv; bb[i] = bv * bv
        }

        let mR = box(r, w, h, radius), mG = box(g, w, h, radius), mB = box(b, w, h, radius), mP = box(p, w, h, radius)
        let mRP = box(rp, w, h, radius), mGP = box(gp, w, h, radius), mBP = box(bp, w, h, radius)
        let mRR = box(rr, w, h, radius), mRG = box(rg, w, h, radius), mRB = box(rb, w, h, radius)
        let mGG = box(gg, w, h, radius), mGB = box(gb, w, h, radius), mBB = box(bb, w, h, radius)

        var aR = [Float](repeating: 0, count: n)
        var aG = [Float](repeating: 0, count: n)
        var aB = [Float](repeating: 0, count: n)
        var bias = [Float](repeating: 0, count: n)

        for i in 0..<n {
            let mr = mR[i], mg = mG[i], mb = mB[i], mp = mP[i]
            let sRR = mRR[i] - mr * mr + eps
            let sRG = mRG[i] - mr * mg
            let sRB = mRB[i] - mr * mb
            let sGG = mGG[i] - mg * mg + eps
            let sGB = mGB[i] - mg * mb
            let sBB = mBB[i] - mb * mb + eps

            let c00 = sGG * sBB - sGB * sGB
            let c01 = sRB * sGB - sRG * sBB
            let c02 = sRG * sGB - sRB * sGG
            let c11 = sRR * sBB - sRB * sRB
            let c12 = sRG * sRB - sRR * sGB
            let c22 = sRR * sGG - sRG * sRG
            let det = sRR * c00 + sRG * c01 + sRB * c02
            let invDet: Float = det > 1e-12 ? 1 / det : 0

            let covR = mRP[i] - mr * mp
            let covG = mGP[i] - mg * mp
            let covB = mBP[i] - mb * mp

            let ar = (c00 * covR + c01 * covG + c02 * covB) * invDet
            let ag = (c01 * covR + c11 * covG + c12 * covB) * invDet
            let ab = (c02 * covR + c12 * covG + c22 * covB) * invDet
            aR[i] = ar; aG[i] = ag; aB[i] = ab
            bias[i] = mp - ar * mr - ag * mg - ab * mb
        }

        let maR = box(aR, w, h, radius), maG = box(aG, w, h, radius), maB = box(aB, w, h, radius), mBias = box(bias, w, h, radius)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            out[i] = min(1, max(0, maR[i] * r[i] + maG[i] * g[i] + maB[i] * b[i] + mBias[i]))
        }
        return out
    }
}
