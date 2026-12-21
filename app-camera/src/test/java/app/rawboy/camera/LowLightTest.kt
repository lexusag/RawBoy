package app.rawboy.camera

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LowLightTest {
    @Test
    fun productCalculation() {
        // ISO 400, 1/60 s, boost 1.0 -> 400 * (1/60) ≈ 6.667
        val exposureNs = (1_000_000_000L / 60)
        val product = LowLight.product(400f, exposureNs, 1f)
        assertEquals(400f / 60f, product, 0.01f)

        // Boost below 1.0 is coerced to 1.0
        val withLowBoost = LowLight.product(400f, exposureNs, 0.5f)
        assertEquals(product, withLowBoost, 0.001f)

        // Boost above 1.0 multiplies proportionally
        val withHighBoost = LowLight.product(400f, exposureNs, 1.5f)
        assertEquals(product * 1.5f, withHighBoost, 0.01f)
    }

    @Test
    fun daytimeOutdoorsAndBrightIndoorsDoNotMerge() {
        // Sunny day: ISO 50, 1/1000s -> product = 0.05
        assertFalse(LowLight.next(previous = false, iso = 50f, exposureNs = 1_000_000L, postRawBoost = 1f))

        // Bright indoors: ISO 100, 1/30s -> product ≈ 3.33
        val brightIndoorsNs = 1_000_000_000L / 30
        assertFalse(LowLight.next(previous = false, iso = 100f, exposureNs = brightIndoorsNs, postRawBoost = 1f))
    }

    @Test
    fun moderateAndDimIndoorScenesEnterLowLight() {
        // ISO 400 at 1/60s (product ≈ 6.67) enters low light (>= ENTER_PRODUCT of 6.0)
        val shutter60Ns = 1_000_000_000L / 60
        assertTrue(LowLight.next(previous = false, iso = 400f, exposureNs = shutter60Ns, postRawBoost = 1f))

        // ISO 300 at 1/40s (product = 7.5) enters low light
        val shutter40Ns = 1_000_000_000L / 40
        assertTrue(LowLight.next(previous = false, iso = 300f, exposureNs = shutter40Ns, postRawBoost = 1f))
    }

    @Test
    fun hysteresisPreventsFlicker() {
        // Mid-range value (product = 5.0, between EXIT_PRODUCT 4.0 and ENTER_PRODUCT 6.0)
        // ISO 200 at 1/40s -> 5.0
        val midNs = 1_000_000_000L / 40
        val isoMid = 200f

        // Stays false if it was false
        assertFalse(LowLight.next(previous = false, iso = isoMid, exposureNs = midNs, postRawBoost = 1f))

        // Stays true if it was true
        assertTrue(LowLight.next(previous = true, iso = isoMid, exposureNs = midNs, postRawBoost = 1f))

        // Drops back to false only below EXIT_PRODUCT (e.g. product = 3.0: ISO 120 at 1/40s)
        assertFalse(LowLight.next(previous = true, iso = 120f, exposureNs = midNs, postRawBoost = 1f))
    }

    @Test
    fun unknownExposureKeepsPreviousState() {
        assertTrue(LowLight.next(previous = true, iso = 0f, exposureNs = 1_000_000L, postRawBoost = 1f))
        assertFalse(LowLight.next(previous = false, iso = 100f, exposureNs = 0L, postRawBoost = 1f))
        assertEquals(LowLight.Level.MODERATE, LowLight.nextLevel(LowLight.Level.MODERATE, iso = 0f, exposureNs = 1_000_000L, postRawBoost = 1f))
        assertEquals(LowLight.Level.DEEP, LowLight.nextLevel(LowLight.Level.DEEP, iso = 100f, exposureNs = 0L, postRawBoost = 1f))
    }

    @Test
    fun levelSelectsOneFourOrEightFramesByLight() {
        val shutter30 = 1_000_000_000L / 30
        val shutter15 = 1_000_000_000L / 15

        // Bright indoors: ISO 100 at 1/30 s -> product ≈ 3.33 -> NONE (1 frame)
        val bright = LowLight.nextLevel(LowLight.Level.NONE, iso = 100f, exposureNs = shutter30, postRawBoost = 1f)
        assertEquals(LowLight.Level.NONE, bright)
        assertEquals(1, bright.frames)
        assertFalse(bright.isLowLight)

        // Moderate low light: ISO 400 at 1/30 s -> product ≈ 13.33 -> MODERATE (4 frames)
        val moderate = LowLight.nextLevel(LowLight.Level.NONE, iso = 400f, exposureNs = shutter30, postRawBoost = 1f)
        assertEquals(LowLight.Level.MODERATE, moderate)
        assertEquals(4, moderate.frames)
        assertTrue(moderate.isLowLight)

        // Deep low light: ISO 800 at 1/30 s -> product ≈ 26.67 -> DEEP (8 frames)
        val deep = LowLight.nextLevel(LowLight.Level.MODERATE, iso = 800f, exposureNs = shutter30, postRawBoost = 1f)
        assertEquals(LowLight.Level.DEEP, deep)
        assertEquals(8, deep.frames)
        assertTrue(deep.isLowLight)

        // Dark room (e.g. 1/15 s, ISO 1410 -> product = 94) jumps straight from NONE to DEEP
        val dark = LowLight.nextLevel(LowLight.Level.NONE, iso = 1410f, exposureNs = shutter15, postRawBoost = 1f)
        assertEquals(LowLight.Level.DEEP, dark)
    }

    @Test
    fun levelHysteresisPreventsFlickerAtBothBoundaries() {
        val shutter40 = 1_000_000_000L / 40

        // Between EXIT_PRODUCT (4) and ENTER_PRODUCT (6): product = 5.0
        assertEquals(LowLight.Level.NONE, LowLight.nextLevel(LowLight.Level.NONE, iso = 200f, exposureNs = shutter40, postRawBoost = 1f))
        assertEquals(LowLight.Level.MODERATE, LowLight.nextLevel(LowLight.Level.MODERATE, iso = 200f, exposureNs = shutter40, postRawBoost = 1f))

        // Between EXIT_DEEP_PRODUCT (16) and ENTER_DEEP_PRODUCT (24): product = 20.0
        assertEquals(LowLight.Level.MODERATE, LowLight.nextLevel(LowLight.Level.MODERATE, iso = 800f, exposureNs = shutter40, postRawBoost = 1f))
        assertEquals(LowLight.Level.DEEP, LowLight.nextLevel(LowLight.Level.DEEP, iso = 800f, exposureNs = shutter40, postRawBoost = 1f))

        // Drops from DEEP to MODERATE below EXIT_DEEP_PRODUCT (product = 12.0)
        assertEquals(LowLight.Level.MODERATE, LowLight.nextLevel(LowLight.Level.DEEP, iso = 480f, exposureNs = shutter40, postRawBoost = 1f))

        // Drops straight from DEEP to NONE when stepping into bright light (product = 2.0)
        assertEquals(LowLight.Level.NONE, LowLight.nextLevel(LowLight.Level.DEEP, iso = 80f, exposureNs = shutter40, postRawBoost = 1f))
    }
}
