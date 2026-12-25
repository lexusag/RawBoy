package app.rawboy.gl

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.max

class HalationPrepassTest {
    /** The bilinear taps weigh every texel as filmOptics' own 9 x 9 sum does (film_form.glsl). */
    @Test
    fun tapsAreFilmOpticsWeights() {
        for (sigma in floatArrayOf(0.6f, 1f, 1.6f, 2.5f)) {
            val s2 = sigma * sigma + 1f / 6f
            val rim2 = minOf(6.25f * s2, 12.25f)
            val taps = HalationPrepass.taps(s2, rim2)
            assertTrue(taps.size / 3 <= 28)
            val got = HashMap<Pair<Int, Int>, Float>()
            for (t in taps.indices step 3) {
                val x0 = floor(taps[t]).toInt()
                val f = taps[t] - x0
                got.merge(x0 to taps[t + 1].toInt(), taps[t + 2] * (1 - f), Float::plus)
                got.merge(x0 + 1 to taps[t + 1].toInt(), taps[t + 2] * f, Float::plus)
            }
            fun weight(i: Int, j: Int): Float {
                val r2 = (i - 0.25f) * (i - 0.25f) + (j - 0.25f) * (j - 0.25f)
                val rim = max(1f - r2 / rim2, 0f)
                return exp(-0.5f * r2 / s2) * rim * rim
            }
            var sum = 0f
            for (j in -4..4) for (i in -4..4) sum += weight(i, j)
            for (j in -4..4) for (i in -4..4) assertEquals("$sigma $i $j", weight(i, j) / sum, got[i to j] ?: 0f, 1e-5f)
        }
    }
}
