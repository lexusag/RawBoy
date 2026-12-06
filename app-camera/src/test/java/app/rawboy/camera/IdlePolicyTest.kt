package app.rawboy.camera

import app.rawboy.camera.IdlePolicy.Stage
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class IdlePolicyTest {
    @Test
    fun stagesFollowIdleTime() {
        assertEquals(Stage.ACTIVE, IdlePolicy.stage(0, busy = false))
        assertEquals(Stage.ACTIVE, IdlePolicy.stage(IdlePolicy.RING_IDLE_MS - 1, busy = false))
        assertEquals(Stage.RING_IDLE, IdlePolicy.stage(IdlePolicy.RING_IDLE_MS, busy = false))
        assertEquals(Stage.DIM, IdlePolicy.stage(IdlePolicy.DIM_MS, busy = false))
        assertEquals(Stage.SLEEP, IdlePolicy.stage(IdlePolicy.SLEEP_MS, busy = false))
        assertEquals(Stage.SLEEP, IdlePolicy.stage(60 * 60_000L, busy = false))
    }

    @Test
    fun neverIdleWhileBusy() {
        assertEquals(Stage.ACTIVE, IdlePolicy.stage(60 * 60_000L, busy = true))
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
