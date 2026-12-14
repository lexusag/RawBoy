package app.rawboy.rawvideo

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

class VideoDenoiseTest {
    private val identity = floatArrayOf(1f, 0f, 0f, 0f, 1f, 0f, 0f, 0f, 1f)

    // A Pixel-like white-balanced camera → Rec.2020 matrix and daylight white balance (as web's denoise.test.ts).
    private val m = floatArrayOf(1.62f, -0.48f, -0.14f, -0.2f, 1.42f, -0.22f, 0.02f, -0.45f, 1.43f)
    private val wb = floatArrayOf(1f, 0.52f, 0.71f)

    @Test
    fun identityDevelopGivesTheProfile() {
        val model = VideoDenoise.model(1e-4f, 2e-6f, floatArrayOf(1f, 1f, 1f), identity, 1f, binned = false)
        for (c in 0 until 3) {
            assertEquals(1e-4f, model.a[c], 1e-9f)
            assertEquals(2e-6f, model.b[c], 1e-12f)
        }
    }

    @Test
    fun binningHalvesGreen() {
        val full = VideoDenoise.model(1e-4f, 2e-6f, floatArrayOf(1f, 1f, 1f), identity, 1f, binned = false)
        val bin = VideoDenoise.model(1e-4f, 2e-6f, floatArrayOf(1f, 1f, 1f), identity, 1f, binned = true)
        assertEquals(full.a[1] / 2f, bin.a[1], 1e-9f)
        assertEquals(full.a[0], bin.a[0], 1e-9f)
    }

    /** The same numbers as web/src/video/__tests__/denoise.test.ts. */
    @Test
    fun sharedReferenceNumbers() {
        val model = VideoDenoise.model(3.55e-4f, 1.74e-6f, wb, m, 1.6245f, binned = true)
        val a = floatArrayOf(1.55606e-3f, 3.45227e-4f, 8.67889e-4f)
        val b = floatArrayOf(1.22393e-5f, 1.54753e-6f, 4.86100e-6f)
        for (c in 0 until 3) {
            assertTrue("a$c ${model.a[c]}", abs(model.a[c] / a[c] - 1f) < 1e-4f)
            assertTrue("b$c ${model.b[c]}", abs(model.b[c] / b[c] - 1f) < 1e-4f)
        }
    }

    @Test
    fun profileFallsBackToTheIsoFit() {
        assertArrayEquals(floatArrayOf(2e-4f, 1e-6f), VideoDenoise.profileOf(floatArrayOf(2e-4f, 1e-6f), 800), 0f)
        assertArrayEquals(VideoDenoise.fallbackProfile(1410), VideoDenoise.profileOf(floatArrayOf(0f, 0f), 1410), 0f)
        assertArrayEquals(VideoDenoise.fallbackProfile(483), VideoDenoise.profileOf(null, 483), 0f)
        // NoiseProfile of three Pixel 9 Pro DNGs (main camera): ISO, S, O.
        for ((iso, s, o) in listOf(Triple(22, 2.27e-5f, 8.0e-7f), Triple(483, 3.57e-4f, 1.75e-6f), Triple(1410, 1.024e-3f, 4.08e-6f))) {
            val f = VideoDenoise.fallbackProfile(iso)
            assertTrue(abs(f[0] / s - 1f) < 0.3f)
            assertTrue(abs(f[1] / o - 1f) < 0.25f)
        }
    }

    @Test
    fun levels() {
        assertNull(VideoDenoise.strengthOf(VideoDenoise.Level.OFF))
        val auto = VideoDenoise.strengthOf(VideoDenoise.Level.AUTO)!!
        val strong = VideoDenoise.strengthOf(VideoDenoise.Level.STRONG)!!
        assertTrue(auto.temporal < strong.temporal && auto.spatial < strong.spatial)
    }
}
