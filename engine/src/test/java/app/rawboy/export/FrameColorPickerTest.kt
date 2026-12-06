package app.rawboy.export

import kotlin.math.abs
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FrameColorPickerTest {
    private fun field(w: Int, h: Int, rgb: (Int, Int) -> Triple<Float, Float, Float>): FloatArray {
        val a = FloatArray(w * h * 3)
        for (y in 0 until h) for (x in 0 until w) {
            val (r, g, b) = rgb(x, y)
            val i = (y * w + x) * 3
            a[i] = r; a[i + 1] = g; a[i + 2] = b
        }
        return a
    }

    private fun pick(c: Triple<Float, Float, Float>) = FrameColorPicker.pick(field(64, 48) { _, _ -> c }, 64, 48)

    @Test fun blueGivesWarm() {
        val led = pick(Triple(0.15f, 0.35f, 0.9f)).also { assertNotNull(it) }!!
        assertTrue("complement of blue should lean red/orange: $led", led.first > led.third)
    }

    @Test fun greenGivesMagentaRed() {
        val led = pick(Triple(0.2f, 0.7f, 0.2f)).also { assertNotNull(it) }!!
        assertTrue("complement of green should lean red/magenta: $led", led.first > led.second)
    }

    @Test fun orangeGivesCool() {
        val led = pick(Triple(0.95f, 0.5f, 0.1f)).also { assertNotNull(it) }!!
        assertTrue("complement of orange should lean blue/cyan: $led", led.third > led.first)
    }

    private fun match(c: Triple<Float, Float, Float>) =
        FrameColorPicker.pick(field(64, 48) { _, _ -> c }, 64, 48, match = true)

    @Test fun matchingBlueStaysBlue() {
        val led = match(Triple(0.15f, 0.35f, 0.9f)).also { assertNotNull(it) }!!
        assertTrue("matching blue should lean blue: $led", led.third > led.first)
    }

    @Test fun matchingGreenStaysGreen() {
        val led = match(Triple(0.2f, 0.7f, 0.2f)).also { assertNotNull(it) }!!
        assertTrue("matching green should lean green: $led", led.second > led.first)
    }

    @Test fun matchingOrangeStaysWarm() {
        val led = match(Triple(0.95f, 0.5f, 0.1f)).also { assertNotNull(it) }!!
        assertTrue("matching orange should lean red/orange: $led", led.first > led.third)
    }

    @Test fun matchingGreyFallsBack() {
        assertNull(match(Triple(0.5f, 0.5f, 0.5f)))
    }

    @Test fun greyBlackWhiteFallBack() {
        assertNull(pick(Triple(0.5f, 0.5f, 0.5f)))
        assertNull(pick(Triple(0.02f, 0.02f, 0.02f)))
        assertNull(pick(Triple(0.99f, 0.99f, 0.99f)))
        assertNull(pick(Triple(0.52f, 0.5f, 0.5f)))
    }

    @Test fun largerAreaWins() {
        val a = field(64, 48) { x, _ -> if (x < 48) Triple(0.15f, 0.35f, 0.9f) else Triple(0.2f, 0.7f, 0.2f) }
        val led = FrameColorPicker.pick(a, 64, 48).also { assertNotNull(it) }!!
        assertTrue("blue (75%) should win: $led", led.first > led.third)
    }

    @Test fun ledColourIsNormalisedAndValid() {
        for (h in 0 until 360 step 15) {
            val (r, g, b) = FrameColorPicker.ledColor(h.toFloat())
            assertTrue("hue $h", maxOf(r, g, b) in 0.999f..1.001f)
            assertTrue("hue $h", minOf(r, g, b) >= 0f)
        }
    }

    @Test fun hueWrapsAtZero() {
        val a = FrameColorPicker.ledColor(0f); val b = FrameColorPicker.ledColor(360f)
        assertTrue(abs(a.first - b.first) < 1e-4f && abs(a.second - b.second) < 1e-4f && abs(a.third - b.third) < 1e-4f)
    }
}
