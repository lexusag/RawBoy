package app.rawboy.gl

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The viewfinder's GPU governor ([ViewfinderQuality]), fed frames at 30 fps with set GPU times. */
class ViewfinderQualityTest {
    private fun run(q: ViewfinderQuality, gpuMs: Double, seconds: Double, from: Double): Double {
        var t = from
        repeat((seconds * 30).toInt()) {
            t += 1.0 / 30.0
            q.frame(gpuMs = gpuMs, now = t)
        }
        return t
    }

    @Test
    fun aFastPhoneStaysAtFull() {
        val q = ViewfinderQuality()
        run(q, gpuMs = 8.0, seconds = 60.0, from = 0.0)
        assertEquals(ViewfinderQuality.Level.FULL, q.level)
        assertEquals(8.0, q.meanGpuMs, 0.01)
    }

    @Test
    fun aSlowPhoneStepsDownOneLevelAtATime() {
        val q = ViewfinderQuality()
        run(q, gpuMs = 40.0, seconds = 2.1, from = 0.0)
        assertEquals(ViewfinderQuality.Level.NO_COLOR_DENOISE, q.level)
        assertTrue(q.level.dropsColorDenoise)
        assertEquals(1f, q.level.renderScale, 1e-6f)
        // Still too slow: the target shrinks, never below half.
        run(q, gpuMs = 40.0, seconds = 30.0, from = 2.1)
        assertEquals(ViewfinderQuality.Level.SCALE_50, q.level)
        assertEquals(0.5f, q.level.renderScale, 1e-6f)
    }

    @Test
    fun itStepsBackUpOnlyWhenTheDearerLevelFits() {
        val q = ViewfinderQuality()
        var t = run(q, gpuMs = 40.0, seconds = 2.1, from = 0.0)
        assertEquals(ViewfinderQuality.Level.NO_COLOR_DENOISE, q.level)
        // 12 ms x 2 (colour denoise back) = 24 ms: over 55% of the budget, stays.
        t = run(q, gpuMs = 12.0, seconds = 30.0, from = t)
        assertEquals(ViewfinderQuality.Level.NO_COLOR_DENOISE, q.level)
        // 8 ms x 2 = 16 ms: fits, back to full after the dwell.
        run(q, gpuMs = 8.0, seconds = 15.0, from = t)
        assertEquals(ViewfinderQuality.Level.FULL, q.level)
    }

    @Test
    fun aStepUpUndoneSoonPinsTheFloor() {
        val q = ViewfinderQuality()
        var t = run(q, gpuMs = 40.0, seconds = 2.1, from = 0.0)
        t = run(q, gpuMs = 8.0, seconds = 12.0, from = t)
        assertEquals(ViewfinderQuality.Level.FULL, q.level)
        // The full develop turns out too slow again: one step down (which brings it to 14 ms), and it stays down.
        for (i in 0 until 300) {
            if (q.level != ViewfinderQuality.Level.FULL) break
            t += 1.0 / 30.0
            q.frame(gpuMs = 30.0, now = t)
        }
        t = run(q, gpuMs = 14.0, seconds = 4.0, from = t)
        assertEquals(ViewfinderQuality.Level.NO_COLOR_DENOISE, q.level)
        assertEquals(ViewfinderQuality.Level.NO_COLOR_DENOISE, q.floor)
        run(q, gpuMs = 5.0, seconds = 60.0, from = t)
        assertEquals(ViewfinderQuality.Level.NO_COLOR_DENOISE, q.level)
    }

    @Test
    fun onlyTheScalablePartCountsWhenSteppingUp() {
        val q = ViewfinderQuality()
        var t = run(q, gpuMs = 40.0, seconds = 30.0, from = 0.0)
        assertEquals(ViewfinderQuality.Level.SCALE_50, q.level)
        // 12 ms total, of which the develop (scalable part) is 4 ms. All scalable, 12 x 2.25 = 27 ms wouldn't fit;
        // 8 + 4 x 2.25 = 17 ms does.
        repeat(8 * 30) {
            t += 1.0 / 30.0
            q.frame(gpuMs = 12.0, scalableMs = 4.0, now = t)
        }
        assertEquals(ViewfinderQuality.Level.SCALE_75, q.level)
        assertEquals(4.0, q.meanScalableMs, 0.01)
    }

    @Test
    fun skippedFramesDontStepDown() {
        val q = ViewfinderQuality()
        var t = 0.0
        // A shot develops for 3 s: the viewfinder's frames wait for it and are skipped.
        repeat(3 * 30) {
            t += 1.0 / 30.0
            q.frame(gpuMs = 60.0, now = t)
            q.skip()
        }
        assertEquals(ViewfinderQuality.Level.FULL, q.level)
        run(q, gpuMs = 15.0, seconds = 10.0, from = t)
        assertEquals(ViewfinderQuality.Level.FULL, q.level)
    }

    @Test
    fun badTimesAreIgnored() {
        val q = ViewfinderQuality()
        assertFalse(q.frame(gpuMs = Double.NaN, now = 0.0))
        assertFalse(q.frame(gpuMs = -1.0, now = 3.0))
        assertEquals(ViewfinderQuality.Level.FULL, q.level)
    }
}
