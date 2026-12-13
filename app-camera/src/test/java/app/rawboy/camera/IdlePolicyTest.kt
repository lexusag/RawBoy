package app.rawboy.camera

import app.rawboy.camera.IdlePolicy.Inputs
import app.rawboy.camera.IdlePolicy.Stage
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class IdlePolicyTest {
    @Test
    fun stagesFollowIdleTime() {
        assertEquals(Stage.ACTIVE, IdlePolicy.stage(0))
        assertEquals(Stage.ACTIVE, IdlePolicy.stage(IdlePolicy.RING_IDLE_MS - 1))
        assertEquals(Stage.RING_IDLE, IdlePolicy.stage(IdlePolicy.RING_IDLE_MS))
        assertEquals(Stage.DIM, IdlePolicy.stage(IdlePolicy.DIM_MS))
        assertEquals(Stage.SLEEP, IdlePolicy.stage(IdlePolicy.SLEEP_MS))
        assertEquals(Stage.SLEEP, IdlePolicy.stage(60 * 60_000L))
    }

    @Test
    fun hurriedHalvesTheTimes() {
        assertEquals(Stage.RING_IDLE, IdlePolicy.stage(5_000, hurried = true))
        assertEquals(Stage.DIM, IdlePolicy.stage(30_000, hurried = true))
        assertEquals(Stage.SLEEP, IdlePolicy.stage(45_000, hurried = true))
        assertTrue(Inputs(warm = true).hurried)
        assertTrue(Inputs(powerSave = true).hurried)
        assertFalse(Inputs().hurried)
    }

    @Test
    fun clockWindsDownAndActivityWakes() {
        val c = IdleClock(0)
        assertEquals(Stage.ACTIVE, c.evaluate(9_999, Inputs()).stage)
        assertEquals(Stage.RING_IDLE, c.evaluate(10_000, Inputs()).stage)
        assertEquals(Stage.DIM, c.evaluate(60_000, Inputs()).stage)
        assertEquals(Stage.SLEEP, c.evaluate(90_000, Inputs()).stage)
        c.activity(100_000)
        assertEquals(Stage.ACTIVE, c.evaluate(100_001, Inputs()).stage)
    }

    @Test
    fun busyStartsTheClockOver() {
        val c = IdleClock(0)
        assertEquals(Stage.ACTIVE, c.evaluate(120_000, Inputs(busy = true)).stage)
        assertEquals(Stage.ACTIVE, c.evaluate(125_000, Inputs()).stage)
        assertEquals(Stage.RING_IDLE, c.evaluate(130_000, Inputs()).stage)
    }

    @Test
    fun tripodKeepsItAwake() {
        val c = IdleClock(0)
        assertEquals(Stage.ACTIVE, c.evaluate(10 * 60_000L, Inputs(tripod = true)).stage)
    }

    @Test
    fun warmOrBatterySaverIsSooner() {
        assertEquals(Stage.DIM, IdleClock(0).evaluate(30_000, Inputs(warm = true)).stage)
        assertEquals(Stage.SLEEP, IdleClock(0).evaluate(45_000, Inputs(powerSave = true)).stage)
    }

    @Test
    fun aStageHoldsWhenThePhoneCools() {
        val c = IdleClock(0)
        assertEquals(Stage.DIM, c.evaluate(30_000, Inputs(warm = true)).stage)
        assertEquals(Stage.DIM, c.evaluate(31_000, Inputs()).stage)
    }

    @Test
    fun noStagesOnTheCharger() {
        val c = IdleClock(0)
        assertEquals(Stage.ACTIVE, c.evaluate(10 * 60_000L, Inputs(charging = true)).stage)
        // With the setting off the charger changes nothing.
        assertEquals(Stage.SLEEP, IdleClock(0).evaluate(90_000, Inputs(charging = true, noSavingOnCharger = false)).stage)
    }

    @Test
    fun heatOnTheChargerCountsFromThen() {
        val c = IdleClock(0)
        val warm = Inputs(charging = true, warm = true)
        // Hot but just used: the first (halved) step must pass first.
        assertEquals(Stage.ACTIVE, c.evaluate(4_000, warm).stage)
        assertEquals(Stage.ACTIVE, c.evaluate(5_000, warm).stage)
        assertEquals(Stage.RING_IDLE, c.evaluate(10_000, warm).stage)
        assertEquals(Stage.DIM, c.evaluate(35_000, warm).stage)
        // A touch starts the wait over.
        c.activity(40_000)
        assertEquals(Stage.ACTIVE, c.evaluate(44_000, warm).stage)
        assertEquals(Stage.ACTIVE, c.evaluate(45_000, warm).stage)
        assertEquals(Stage.RING_IDLE, c.evaluate(50_000, warm).stage)
        // Cooled down: back to no stages, and a new hot spell counts again.
        c.activity(51_000)
        assertEquals(Stage.ACTIVE, c.evaluate(51_500, Inputs(charging = true)).stage)
        assertEquals(Stage.ACTIVE, c.evaluate(60_000, Inputs(charging = true)).stage)
        assertEquals(Stage.ACTIVE, c.evaluate(65_000, warm).stage)
        assertEquals(Stage.RING_IDLE, c.evaluate(70_000, warm).stage)
    }

    @Test
    fun motionWrapsAroundNorth() {
        assertFalse(IdlePolicy.moved(10, 12))
        assertTrue(IdlePolicy.moved(10, 13))
        assertTrue(IdlePolicy.moved(10, 7))
        assertFalse(IdlePolicy.moved(359, 1))
        assertTrue(IdlePolicy.moved(358, 2))
    }
}
