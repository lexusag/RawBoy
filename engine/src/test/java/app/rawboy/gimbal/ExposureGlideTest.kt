package app.rawboy.gimbal

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

class ExposureGlideTest {
    private val tick = 0.033f

    private fun ExposureGlide.run(seconds: Float): List<Float> = List((seconds / tick).toInt()) { advance(tick) }

    /** No frame is visibly brighter than the one before, and the change itself doesn't jump. */
    private fun assertFluid(values: List<Float>) {
        val steps = values.zipWithNext { a, b -> b - a }
        assertTrue("step ${steps.maxOf { abs(it) }}", steps.all { abs(it) < 0.045f })
        assertTrue(steps.zipWithNext { a, b -> abs(b - a) }.all { it < 0.01f })
    }

    @Test
    fun aHoldRampsUpAndRunsOutSoftlyOnAThird() {
        val g = ExposureGlide(0f, -3f..3f, 1f / 3f)
        g.hold(1)
        val up = g.run(1.5f)
        val released = up.last()
        g.hold(0)
        val all = up + g.run(2f)
        assertFluid(listOf(0f) + all)
        assertTrue(released > 0.6f)
        assertTrue(g.done)
        assertEquals(0f, g.value * 3 - Math.round(g.value * 3), 1e-4f)
        assertTrue("ran on ${g.value - released}", abs(g.value - released) < 0.6f)
    }

    @Test
    fun videoStopsAnywhere() {
        val g = ExposureGlide(0.1f, -3f..3f, 0f)
        g.hold(-1)
        g.run(1f)
        g.hold(0)
        g.run(2f)
        assertTrue(g.done)
        assertTrue(g.value < 0f)
    }

    @Test
    fun pushesAddUpToThirds() {
        val g = ExposureGlide(0f, -3f..3f, 1f / 3f)
        g.push(1)
        val first = g.run(0.2f)
        g.push(1)
        assertFluid(listOf(0f) + first + g.run(2f))
        assertTrue(g.done)
        assertEquals(2f / 3f, g.value, 1e-4f)
    }

    @Test
    fun theRangeEndsSoftly() {
        val g = ExposureGlide(2.5f, -3f..3f, 0f)
        g.hold(1)
        val v = listOf(2.5f) + g.run(4f)
        assertFluid(v)
        assertTrue(v.all { it <= 3f })
        assertEquals(3f, v.last(), 0.02f)
        g.hold(0)
        g.run(1f)
        assertTrue(g.done)
    }

    @Test
    fun anUnevenRangeHoldsAtBothEnds() {
        // ISO by hand near its lower end: little room down, a lot up.
        val g = ExposureGlide(0f, -0.5f..4f, 0f)
        g.hold(-1)
        assertTrue(g.run(4f).all { it >= -0.5f })
        assertEquals(-0.5f, g.value, 0.02f)
        g.hold(1)
        assertTrue(g.run(6f).all { it <= 4f })
        assertEquals(4f, g.value, 0.02f)
    }
}
