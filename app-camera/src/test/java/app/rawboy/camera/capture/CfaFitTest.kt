package app.rawboy.camera.capture

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CfaFitTest {
    private val rggb = intArrayOf(0, 1, 1, 2)

    /** A raw whose sample at each site is [f] of the site's colour and its upright point (fractions). */
    private fun raw(
        w: Int,
        h: Int,
        cfa: IntArray = rggb,
        black: Float = 64f,
        white: Float = 1023f,
        neutral: FloatArray = floatArrayOf(1f, 1f, 1f),
        orientation: Int = 1,
        f: (colour: Int, x: Float, y: Float) -> Float,
    ): CfaRaw {
        val samples = ShortArray(w * h) { i ->
            val x = i % w
            val y = i / w
            val (ux, uy) = CfaFit.toUpright(orientation, (x + 0.5f) / w, (y + 0.5f) / h)
            val n = f(cfa[(y and 1) * 2 + (x and 1)], ux, uy)
            (black + n * (white - black) + 0.5f).toInt().toShort()
        }
        return CfaRaw(w, h, samples, cfa, FloatArray(4) { black }, white, neutral, orientation)
    }

    /** [r]'s sample at a site as a fraction of its range. */
    private fun level(r: CfaRaw, out: ShortArray, x: Int, y: Int): Float {
        val b = r.black[(y and 1) * 2 + (x and 1)]
        return ((out[y * r.width + x].toInt() and 0xFFFF) - b) / (r.white - b)
    }

    @Test
    fun orientationsGoUprightAndBack() {
        for (o in 1..8) {
            val (x, y) = CfaFit.toUpright(o, 0.2f, 0.7f)
            val (u, v) = CfaFit.fromUpright(o, x, y)
            assertEquals(0.2f, u, 1e-6f)
            assertEquals(0.7f, v, 1e-6f)
        }
        // 6: the stored top-left shows at the top right.
        assertEquals(1f to 0f, CfaFit.toUpright(6, 0f, 0f))
        assertEquals(0f to 1f, CfaFit.toUpright(8, 0f, 0f))
    }

    @Test
    fun arrangementsAreCamera2s() {
        assertTrue(CfaFit.pattern(0)!!.contentEquals(intArrayOf(0, 1, 1, 2)))
        assertTrue(CfaFit.pattern(3)!!.contentEquals(intArrayOf(2, 1, 1, 0)))
        assertEquals(null, CfaFit.pattern(4))
    }

    @Test
    fun aRawOnItselfStaysAsItIs() {
        // Bilinear is exact on a smooth picture away from the edges (green mixes its two sets of sites).
        val a = raw(64, 48) { c, x, y -> 0.1f + 0.2f * c + 0.3f * x + 0.2f * y }
        val out = CfaFit.fit(a, a)
        for (y in 2 until 46) for (x in 2 until 62) {
            val i = y * 64 + x
            assertEquals((a.samples[i].toInt() and 0xFFFF).toFloat(), (out[i].toInt() and 0xFFFF).toFloat(), 1f)
        }
        assertTrue(CfaFit.same(a, a))
    }

    @Test
    fun levelsMoveFromOneCameraToTheOther() {
        val src = raw(32, 24, black = 64f, white = 1023f) { _, _, _ -> 0.5f }
        val dst = raw(32, 24, black = 256f, white = 16383f) { _, _, _ -> 0f }
        val out = CfaFit.fit(src, dst)
        assertEquals(0.5f, level(dst, out, 10, 10), 0.002f)
        assertEquals(0.5f, level(dst, out, 11, 11), 0.002f)
    }

    @Test
    fun greyUnderOneCameraIsGreyUnderTheOther() {
        // The same grey: camera RGB = neutral x light.
        val nSrc = floatArrayOf(0.5f, 1f, 0.6f)
        val nDst = floatArrayOf(0.4f, 1f, 0.7f)
        val src = raw(32, 24, neutral = nSrc) { c, _, _ -> 0.4f * nSrc[c] }
        val dst = raw(32, 24, neutral = nDst) { _, _, _ -> 0f }
        val out = CfaFit.fit(src, dst)
        assertEquals(0.4f * nDst[0], level(dst, out, 10, 10), 0.002f) // R
        assertEquals(0.4f * nDst[1], level(dst, out, 11, 10), 0.002f) // G
        assertEquals(0.4f * nDst[2], level(dst, out, 11, 11), 0.002f) // B
    }

    @Test
    fun clippedHighlightsStayClipped() {
        val src = raw(32, 24, neutral = floatArrayOf(1f, 1f, 1f)) { _, _, _ -> 1f }
        val dst = raw(32, 24, neutral = floatArrayOf(0.5f, 1f, 0.5f)) { _, _, _ -> 0f }
        val out = CfaFit.fit(src, dst)
        assertEquals(1f, level(dst, out, 10, 10), 0.001f)
        assertEquals(1f, level(dst, out, 11, 11), 0.001f)
    }

    @Test
    fun anotherColourLayoutReadsEachColourFromItsOwnSites() {
        val src = raw(32, 24, cfa = rggb) { c, _, _ -> floatArrayOf(0.2f, 0.5f, 0.8f)[c] }
        val bggr = intArrayOf(2, 1, 1, 0)
        val dst = raw(32, 24, cfa = bggr) { _, _, _ -> 0f }
        val out = CfaFit.fit(src, dst)
        assertEquals(0.8f, level(dst, out, 10, 10), 0.002f) // B site
        assertEquals(0.5f, level(dst, out, 11, 10), 0.002f) // G
        assertEquals(0.2f, level(dst, out, 11, 11), 0.002f) // R
    }

    @Test
    fun aTurnedLargerRawLandsWhereItShowedUpright() {
        // The picture: brightness rises left to right and a little top to bottom, upright.
        val picture = { _: Int, x: Float, y: Float -> 0.1f + 0.6f * x + 0.2f * y }
        // Source: twice the size, stored landscape and shown turned (6); target: stored as shown (1), same upright aspect.
        val src = raw(128, 96, orientation = 6, f = picture)
        val dst = raw(48, 64, orientation = 1) { _, _, _ -> 0f }
        val out = CfaFit.fit(src, dst)
        for ((x, y) in listOf(4 to 4, 24 to 32, 43 to 59)) {
            val want = picture(0, (x + 0.5f) / 48, (y + 0.5f) / 64)
            assertEquals("at $x,$y", want, level(dst, out, x, y), 0.03f)
        }
        assertFalse(CfaFit.same(src, dst))
    }

    @Test
    fun anotherAspectIsCroppedToCoverTheTarget() {
        // A 4:3 target from a 16:9 source with the same height: only the middle of the source's width is used.
        val picture = { _: Int, x: Float, _: Float -> x }
        val src = raw(160, 90, f = picture)
        val dst = raw(120, 90) { _, _, _ -> 0f }
        val out = CfaFit.fit(src, dst)
        val left = level(dst, out, 0, 44)
        val right = level(dst, out, 119, 44)
        assertEquals((160 - 120) / 2f / 160, left, 0.02f)
        assertEquals(1f - (160 - 120) / 2f / 160, right, 0.02f)
    }

    @Test
    fun whiteBalanceGainsKeepGreen() {
        val g = CfaFit.gains(floatArrayOf(0.5f, 1f, 0.6f), floatArrayOf(0.4f, 1f, 0.7f))
        assertEquals(0.8f, g[0], 1e-6f)
        assertEquals(1f, g[1], 1e-6f)
        assertEquals(0.7f / 0.6f, g[2], 1e-6f)
    }
}
