package app.rawboy.camera.capture

import kotlin.math.sin
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ShakeMeterTest {
    private fun run(m: ShakeMeter, fromMs: Int, toMs: Int, gyro: (Double) -> Float) {
        var t = fromMs
        while (t < toMs) {
            m.gyro(t * 1_000_000L, gyro(t / 1000.0), 0f, 0f)
            t += 10
        }
    }

    @Test
    fun steadyHandIsZero() {
        val m = ShakeMeter()
        run(m, 0, 1000) { 0.01f }
        assertEquals(0f, m.level, 0f)
    }

    @Test
    fun steadyPanIsNotShake() {
        val m = ShakeMeter()
        run(m, 0, 1000) { 0.8f }
        assertEquals(0f, m.level, 0f)
    }

    @Test
    fun shakeRaisesTheLevelAndItSettlesBack() {
        val m = ShakeMeter()
        run(m, 0, 1000) { (0.5 * sin(it * 40)).toFloat() }
        assertEquals(1f, m.level, 0f)
        run(m, 1000, 1600) { 0f }
        assertEquals(0f, m.level, 0f)
    }

    @Test
    fun levelsAreEighths() {
        val m = ShakeMeter()
        run(m, 0, 1000) { (0.1 * sin(it * 40)).toFloat() }
        assertEquals(m.level * 8, Math.round(m.level * 8).toFloat(), 1e-4f)
        assertTrue(m.level > 0f && m.level < 1f)
    }

    @Test
    fun steadyRingIsClosed() {
        assertEquals(0f to 0f, ShakeMeter.offset(0f, 3.0, 1))
        assertEquals(0f, ShakeMeter.gapDegrees(0f), 0f)
        assertTrue(ShakeMeter.gapDegrees(1f) > ShakeMeter.gapDegrees(0.25f))
    }
}
