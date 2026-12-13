package app.rawboy.camera.ui

import app.rawboy.camera.ui.ViewfinderSwipe.Axis
import app.rawboy.camera.ui.ViewfinderSwipe.Tick
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ViewfinderSwipeTest {
    @Test
    fun directionLocksAfterTheLockDistance() {
        assertNull(ViewfinderSwipe.axis(5f, 10f))
        assertEquals(Axis.VERTICAL, ViewfinderSwipe.axis(3f, -20f))
        assertEquals(Axis.HORIZONTAL, ViewfinderSwipe.axis(-20f, 3f))
        // A diagonal is sideways.
        assertEquals(Axis.HORIZONTAL, ViewfinderSwipe.axis(12f, 12f))
    }

    @Test
    fun screenTranslationFollowsTheTurn() {
        assertEquals(1f to 2f, ViewfinderSwipe.screenTranslation(1f, 2f, 0))
        assertEquals(-2f to 1f, ViewfinderSwipe.screenTranslation(1f, 2f, 1))
        assertEquals(-1f to -2f, ViewfinderSwipe.screenTranslation(1f, 2f, 2))
        assertEquals(2f to -1f, ViewfinderSwipe.screenTranslation(1f, 2f, 3))
        assertEquals(2f to -1f, ViewfinderSwipe.screenTranslation(1f, 2f, -1))
    }

    @Test
    fun upIsBrighterAndHeldInRange() {
        val range = -9..9
        // One step up.
        assertEquals(1f, ViewfinderSwipe.position(0f, -28f, 28f, range), 1e-6f)
        assertEquals(-2f, ViewfinderSwipe.position(0f, 56f, 28f, range), 1e-6f)
        assertEquals(9f, ViewfinderSwipe.position(8f, -1000f, 28f, range), 1e-6f)
        assertEquals(1, ViewfinderSwipe.snap(0.6f, range))
        assertEquals(0, ViewfinderSwipe.snap(0.4f, range))
        assertEquals(-9, ViewfinderSwipe.snap(-12f, range))
    }

    @Test
    fun strongTickOnReachingOrPassingZero() {
        assertEquals(Tick.NONE, ViewfinderSwipe.tick(2, 2, 0))
        assertEquals(Tick.LIGHT, ViewfinderSwipe.tick(2, 3, 0))
        assertEquals(Tick.STRONG, ViewfinderSwipe.tick(1, 0, 0))
        assertEquals(Tick.STRONG, ViewfinderSwipe.tick(1, -1, 0))
        assertEquals(Tick.LIGHT, ViewfinderSwipe.tick(0, 1, 0))
        assertEquals(Tick.LIGHT, ViewfinderSwipe.tick(1, 0, null))
    }

    @Test
    fun rulerShowsTheTicksWithinReach() {
        assertEquals(-2..2, ViewfinderSwipe.visible(0f, 28f, 60f, -9..9))
        assertEquals(7..9, ViewfinderSwipe.visible(9f, 28f, 60f, -9..9))
        assertEquals(56f, ViewfinderSwipe.offset(2, 0f, 28f), 1e-6f)
    }
}
