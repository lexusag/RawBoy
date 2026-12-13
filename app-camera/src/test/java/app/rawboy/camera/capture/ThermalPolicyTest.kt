package app.rawboy.camera.capture

import app.rawboy.camera.capture.ThermalLevel.CRITICAL
import app.rawboy.camera.capture.ThermalLevel.FAIR
import app.rawboy.camera.capture.ThermalLevel.NOMINAL
import app.rawboy.camera.capture.ThermalLevel.SERIOUS
import app.rawboy.camera.capture.ThermalLevel.SHUTDOWN
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The cases of iOS's `ThermalPolicyTests` that don't involve recording (Android's [ThermalLadder] has those). */
class ThermalPolicyTest {
    private fun ThermalPolicy.run(status: ThermalLevel = NOMINAL, forecast: ThermalLevel = NOMINAL, at: Long): List<ThermalEvent> {
        set(status, forecast)
        return evaluate(at)
    }

    @Test
    fun fairChangesNothing() {
        val p = ThermalPolicy()
        assertEquals(listOf(ThermalEvent.Raised(FAIR)), p.run(forecast = FAIR, at = 0))
        val a = p.actions
        assertFalse(a.previewFps24 || a.lightPreview || a.indicator || a.pauseDevelop)
    }

    @Test
    fun seriousChangesNothingVisible() {
        val p = ThermalPolicy()
        assertEquals(listOf(ThermalEvent.Raised(SERIOUS)), p.run(status = SERIOUS, at = 0))
        val a = p.actions
        assertFalse(a.previewFps24 || a.lightPreview || a.indicator || a.pauseDevelop)
    }

    @Test
    fun criticalPausesTheDevelop() {
        val p = ThermalPolicy()
        p.run(status = CRITICAL, at = 0)
        val a = p.actions
        assertTrue(a.pauseDevelop && a.previewFps24 && a.lightPreview && a.indicator)
        p.run(status = SHUTDOWN, at = 1)
        assertTrue(p.actions.pauseDevelop)
    }

    @Test
    fun theHotterReadingWins() {
        val p = ThermalPolicy()
        p.run(status = FAIR, forecast = SERIOUS, at = 0)
        assertEquals(SERIOUS, p.level)
        p.run(status = CRITICAL, forecast = NOMINAL, at = 1)
        assertEquals(CRITICAL, p.level)
    }

    @Test
    fun levelComesDownOnlyAfterTheCooldown() {
        val p = ThermalPolicy()
        p.run(status = SERIOUS, at = 0)
        assertTrue(p.run(at = 1_000).isEmpty())
        assertEquals(SERIOUS, p.level)
        assertTrue(p.run(at = 10_900).isEmpty())
        assertEquals(listOf(ThermalEvent.Cooled(NOMINAL)), p.run(at = 11_100))
        assertFalse(p.actions.indicator)
    }

    @Test
    fun aReadingBackAtTheLevelRestartsTheCooldown() {
        val p = ThermalPolicy()
        p.run(status = SERIOUS, at = 0)
        p.run(status = FAIR, at = 1_000)
        p.run(status = SERIOUS, at = 5_000)
        // The cool-down timed from t=1 s would be over; the reading went back up, so it starts again.
        p.run(status = FAIR, at = 12_000)
        assertEquals(SERIOUS, p.level)
        assertEquals(listOf(ThermalEvent.Cooled(FAIR)), p.run(status = FAIR, at = 22_500))
    }

    @Test
    fun risingIsImmediateEvenDuringACooldown() {
        val p = ThermalPolicy()
        p.run(status = SERIOUS, at = 0)
        p.run(status = FAIR, at = 1_000)
        assertEquals(listOf(ThermalEvent.Raised(CRITICAL)), p.run(status = CRITICAL, at = 2_000))
    }

    @Test
    fun ticksAreNeededWhileWarmAndNotWhenCool() {
        val p = ThermalPolicy()
        assertFalse(p.needsTicks)
        p.run(forecast = FAIR, at = 0)
        assertTrue(p.needsTicks)
        p.run(at = 1_000)
        assertTrue(p.needsTicks)
        p.run(at = 12_000)
        assertEquals(NOMINAL, p.level)
        assertFalse(p.needsTicks)
    }

    @Test
    fun androidStatusesMapOntoTheScale() {
        // PowerManager.THERMAL_STATUS_NONE .. SHUTDOWN = 0 .. 6.
        assertEquals(listOf(NOMINAL, FAIR, FAIR, SERIOUS, CRITICAL, SHUTDOWN, SHUTDOWN), (0..6).map(ThermalPolicy::fromStatus))
    }

    @Test
    fun theHeadroomForecastLightensTheViewfinderButNeverPausesTheDevelop() {
        assertEquals(NOMINAL, ThermalPolicy.fromHeadroom(Float.NaN))
        assertEquals(NOMINAL, ThermalPolicy.fromHeadroom(0.5f))
        assertEquals(FAIR, ThermalPolicy.fromHeadroom(0.85f))
        assertEquals(SERIOUS, ThermalPolicy.fromHeadroom(0.95f))
        assertEquals(SERIOUS, ThermalPolicy.fromHeadroom(3f))
    }
}
