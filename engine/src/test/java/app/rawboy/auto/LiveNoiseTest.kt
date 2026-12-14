package app.rawboy.auto

import app.rawboy.auto.analysis.LiveNoise
import app.rawboy.auto.analysis.LiveNoiseGate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LiveNoiseTest {
    @Test
    fun noProfileAsksForNothing() {
        assertEquals(0f, LiveNoise.colorDenoise(0f, 0f, 1f, 0f), 0f)
    }

    @Test
    fun moreNoiseOrGainOrExposureAsksForMore() {
        val base = LiveNoise.colorDenoise(1e-5f, 1e-8f, 1f, 0f)
        assertTrue(LiveNoise.colorDenoise(4e-5f, 1e-8f, 1f, 0f) > base)
        assertTrue(LiveNoise.colorDenoise(1e-5f, 1e-7f, 1f, 0f) > base)
        assertTrue(LiveNoise.colorDenoise(1e-5f, 1e-8f, 4f, 0f) > base)
        assertTrue(LiveNoise.colorDenoise(1e-5f, 1e-8f, 1f, 1f) > base)
    }

    @Test
    fun shotNoiseAloneScalesWithSqrtOfS() {
        // Pure shot noise: the sqrt-domain std is sqrt(S)/2 at any level, so 4x S doubles the reading.
        val a = LiveNoise.colorDenoise(1e-6f, 0f, 1f, 0f)
        val b = LiveNoise.colorDenoise(4e-6f, 0f, 1f, 0f)
        assertEquals(2f, b / a, 1e-3f)
    }

    @Test
    fun capsAt100() {
        assertEquals(100f, LiveNoise.colorDenoise(1f, 1f, 8f, 3f), 0f)
    }

    @Test
    fun gateStaysOffBelowItsThreshold() {
        val g = LiveNoiseGate()
        for (t in 0L..3000L step 100L) assertEquals(0f, g.update(LiveNoiseGate.ON_AT - 1f, t), 0f)
        assertFalse(g.active)
    }

    @Test
    fun gateRampsUpAndHoldsWithHysteresis() {
        val g = LiveNoiseGate()
        g.update(60f, 0L)
        assertTrue(g.active)
        assertEquals(0f, g.strength, 0f)
        g.update(60f, 1000L)
        assertEquals(LiveNoiseGate.RAMP_PER_SECOND, g.strength, 1e-3f)
        for (t in 1100L..6000L step 100L) g.update(60f, t)
        assertEquals(60f, g.strength, 1e-3f)
        // Just under the on threshold but over the off one: stays on.
        for (t in 6100L..8000L step 100L) g.update(LiveNoiseGate.ON_AT - 2f, t)
        assertTrue(g.active)
        // Under the off threshold: goes off and ramps down.
        for (t in 8100L..20000L step 100L) g.update(LiveNoiseGate.OFF_AT - 1f, t)
        assertFalse(g.active)
        assertEquals(0f, g.strength, 0f)
    }

    @Test
    fun aShortSpikeDoesNotSwitchItOn() {
        val g = LiveNoiseGate()
        for (t in 0L..900L step 100L) g.update(5f, t)
        g.update(90f, 1000L)
        g.update(90f, 1100L)
        assertFalse(g.active)
    }

    @Test
    fun settleJumpsToTheWindowsAsk() {
        val g = LiveNoiseGate()
        g.update(60f, 0L)
        g.update(60f, 500L)
        assertTrue(g.strength < 60f)
        g.settle()
        assertEquals(60f, g.strength, 0f)
    }
}
