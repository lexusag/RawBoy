package app.rawboy.retouch

/** Small image filters shared by skin detection and brush masks (plain Kotlin, so JVM tests can use them). */
internal object Filters {
    /** Mean over a (2r+1)^2 window via an integral image, clamped at the borders. */
    fun box(src: FloatArray, w: Int, h: Int, r: Int): FloatArray {
        val sat = DoubleArray((w + 1) * (h + 1))
        for (y in 0 until h) {
            var row = 0.0
            for (x in 0 until w) {
                row += src[y * w + x]
                sat[(y + 1) * (w + 1) + x + 1] = sat[y * (w + 1) + x + 1] + row
            }
        }
        val out = FloatArray(w * h)
        for (y in 0 until h) {
            val y0 = maxOf(0, y - r)
            val y1 = minOf(h, y + r + 1)
            for (x in 0 until w) {
                val x0 = maxOf(0, x - r)
                val x1 = minOf(w, x + r + 1)
                val sum = sat[y1 * (w + 1) + x1] - sat[y0 * (w + 1) + x1] - sat[y1 * (w + 1) + x0] + sat[y0 * (w + 1) + x0]
                out[y * w + x] = (sum / ((y1 - y0) * (x1 - x0))).toFloat()
            }
        }
        return out
    }

    /**
     * 3-channel RGB colour guided filter (He et al. 2013): refines mask [p] using interleaved 0..1 RGB guide [rgb].
     * Solves the 3x3 symmetric positive-definite covariance system (Sigma + eps*I) a = cov(I, p) per pixel so
     * isoluminant colour boundaries (hairlines, red clothing, glasses rims, beards) stay razor-sharp.
     */
    fun guidedFilterColor(rgb: FloatArray, p: FloatArray, w: Int, h: Int, radius: Int, eps: Float): FloatArray {
        val n = w * h
        if (n <= 0 || rgb.size < n * 3 || p.size < n) return p
        val r = FloatArray(n)
        val g = FloatArray(n)
        val b = FloatArray(n)
        val rp = FloatArray(n)
        val gp = FloatArray(n)
        val bp = FloatArray(n)
        val rr = FloatArray(n)
        val rg = FloatArray(n)
        val rb = FloatArray(n)
        val gg = FloatArray(n)
        val gb = FloatArray(n)
        val bb = FloatArray(n)

        for (i in 0 until n) {
            val rv = rgb[i * 3]
            val gv = rgb[i * 3 + 1]
            val bv = rgb[i * 3 + 2]
            val pv = p[i]
            r[i] = rv; g[i] = gv; b[i] = bv
            rp[i] = rv * pv; gp[i] = gv * pv; bp[i] = bv * pv
            rr[i] = rv * rv; rg[i] = rv * gv; rb[i] = rv * bv
            gg[i] = gv * gv; gb[i] = gv * bv; bb[i] = bv * bv
        }

        val mR = box(r, w, h, radius); val mG = box(g, w, h, radius); val mB = box(b, w, h, radius); val mP = box(p, w, h, radius)
        val mRP = box(rp, w, h, radius); val mGP = box(gp, w, h, radius); val mBP = box(bp, w, h, radius)
        val mRR = box(rr, w, h, radius); val mRG = box(rg, w, h, radius); val mRB = box(rb, w, h, radius)
        val mGG = box(gg, w, h, radius); val mGB = box(gb, w, h, radius); val mBB = box(bb, w, h, radius)

        val aR = FloatArray(n)
        val aG = FloatArray(n)
        val aB = FloatArray(n)
        val bias = FloatArray(n)

        for (i in 0 until n) {
            val mr = mR[i]; val mg = mG[i]; val mb = mB[i]; val mp = mP[i]
            val sRR = mRR[i] - mr * mr + eps
            val sRG = mRG[i] - mr * mg
            val sRB = mRB[i] - mr * mb
            val sGG = mGG[i] - mg * mg + eps
            val sGB = mGB[i] - mg * mb
            val sBB = mBB[i] - mb * mb + eps

            val c00 = sGG * sBB - sGB * sGB
            val c01 = sRB * sGB - sRG * sBB
            val c02 = sRG * sGB - sRB * sGG
            val c11 = sRR * sBB - sRB * sRB
            val c12 = sRG * sRB - sRR * sGB
            val c22 = sRR * sGG - sRG * sRG
            val det = sRR * c00 + sRG * c01 + sRB * c02
            val invDet = if (det > 1e-12f) 1f / det else 0f

            val covR = mRP[i] - mr * mp
            val covG = mGP[i] - mg * mp
            val covB = mBP[i] - mb * mp

            val ar = (c00 * covR + c01 * covG + c02 * covB) * invDet
            val ag = (c01 * covR + c11 * covG + c12 * covB) * invDet
            val ab = (c02 * covR + c12 * covG + c22 * covB) * invDet
            aR[i] = ar; aG[i] = ag; aB[i] = ab
            bias[i] = mp - ar * mr - ag * mg - ab * mb
        }

        val maR = box(aR, w, h, radius)
        val maG = box(aG, w, h, radius)
        val maB = box(aB, w, h, radius)
        val mBias = box(bias, w, h, radius)
        return FloatArray(n) { i ->
            (maR[i] * r[i] + maG[i] * g[i] + maB[i] * b[i] + mBias[i]).coerceIn(0f, 1f)
        }
    }
}
