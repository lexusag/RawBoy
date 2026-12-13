package app.rawboy.gl

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class FramePacerTest {
    private fun admitted(p: FramePacer, fps: Double, seconds: Int, jitterMs: Double = 0.0): Int {
        var n = 0
        val frames = (fps * seconds).toInt()
        for (i in 0 until frames) {
            val jitter = if (i % 2 == 0) jitterMs else -jitterMs
            if (p.admit(i * 1000.0 / fps + jitter)) n++
        }
        return n
    }

    @Test
    fun uncappedLetsEveryFrameThrough() {
        assertEquals(300, admitted(FramePacer(), 30.0, 10))
    }

    @Test
    fun thirtyCappedAtTwentyFourGivesTwentyFour() {
        val p = FramePacer().apply { fps = 24 }
        assertEquals(240.0, admitted(p, 30.0, 10).toDouble(), 2.0)
    }

    @Test
    fun jitterDoesNotHalveTheRate() {
        val p = FramePacer().apply { fps = 24 }
        assertEquals(240.0, admitted(p, 30.0, 10, jitterMs = 1.5).toDouble(), 3.0)
    }

    @Test
    fun aSlowerStreamIsUntouched() {
        val p = FramePacer().apply { fps = 24 }
        assertEquals(150, admitted(p, 15.0, 10))
    }

    @Test
    fun aPauseDoesNotLetABurstThrough() {
        val p = FramePacer().apply { fps = 24 }
        assertTrue(p.admit(0.0))
        // Nothing for a second, then frames 33 ms apart: the second of them is too soon.
        assertTrue(p.admit(1000.0))
        assertEquals(false, p.admit(1033.3))
        assertTrue(p.admit(1066.7))
    }
}
