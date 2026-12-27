package app.rawboy.gl

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.max

class BloomPrepassTest {
    /** The bilinear taps weigh every texel as bloomScatter's own 7 x 7 sum does (develop.glsl). */
    @Test
    fun tapsAreBloomScattersWeights() {
        val taps = BloomPrepass.taps()
        assertEquals(BloomPrepass.TAPS, taps.size / 3)
        val got = HashMap<Pair<Int, Int>, Float>()
        for (t in taps.indices step 3) {
            val x0 = floor(taps[t]).toInt()
            val f = taps[t] - x0
            got.merge(x0 to taps[t + 1].toInt(), taps[t + 2] * (1 - f), Float::plus)
            got.merge(x0 + 1 to taps[t + 1].toInt(), taps[t + 2] * f, Float::plus)
        }
        fun weight(i: Int, j: Int): Float {
            val r2 = (i * i + j * j).toFloat()
            val rim = max(1f - r2 / 12.25f, 0f)
            return exp(-r2 / 2.88f) * rim * rim
        }
        var sum = 0f
        for (j in -3..3) for (i in -3..3) sum += weight(i, j)
        for (j in -3..3) for (i in -3..3) assertEquals("$i $j", weight(i, j) / sum, got[i to j] ?: 0f, 1e-5f)
    }

    /** The tail is kneed at the two whole EVs the shader blends for that exposure. */
    @Test
    fun tailTakesTheBandsEitherSide() {
        assertArrayEquals(floatArrayOf(1f, 2f, 0f), BloomPrepass.tailBands(0.3f), 1e-4f)
        assertArrayEquals(floatArrayOf(2f, 4f, 0.5f), BloomPrepass.tailBands(2.828427f), 1e-4f)
        assertArrayEquals(floatArrayOf(16f, 32f, 1f), BloomPrepass.tailBands(100f), 1e-4f)
    }

    /** The grain kept for a still picture is the develop shader's own, stored as it reads it. */
    @Test
    fun heldGrainIsTheShadersOwn() {
        val develop = Shaders.fragment(forExport = false)
        assertTrue("vec3 grainField(vec2 fullPx) {" in develop)
        assertTrue("(texelFetch(uSkinMask, ivec2(gl_FragCoord.xy), 0).rgb - 0.5) * GRAIN_HELD_RANGE" in develop)
        assertTrue("grainField(uOutOrigin + vUv * uOutSpan) / GRAIN_HELD_RANGE + 0.5" in GrainField.SOURCE)
        assertTrue("vec2 outPx = uOutOrigin + vUv * uOutSpan;" in develop)
    }
}
