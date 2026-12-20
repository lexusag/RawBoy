package app.rawboy.gl

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test

class HeldBlendTest {
    @Test
    fun applyMatchesFormulas() {
        // Mix: (a + b) / 2
        assertEquals(0f, HeldBlend.MIX.apply(0f, 0f), 1e-6f)
        assertEquals(0.5f, HeldBlend.MIX.apply(0.2f, 0.8f), 1e-6f)
        assertEquals(1f, HeldBlend.MIX.apply(1f, 1f), 1e-6f)

        // Lighten: max(a, b)
        assertEquals(0f, HeldBlend.LIGHTEN.apply(0f, 0f), 1e-6f)
        assertEquals(0.8f, HeldBlend.LIGHTEN.apply(0.2f, 0.8f), 1e-6f)
        assertEquals(0.9f, HeldBlend.LIGHTEN.apply(0.9f, 0.3f), 1e-6f)

        // Screen: 1 - (1 - a)(1 - b) in linear light, inputs capped at 1
        assertEquals(0f, HeldBlend.SCREEN.apply(0f, 0f), 1e-6f)
        assertEquals(0.75f, HeldBlend.SCREEN.apply(0.5f, 0.5f), 1e-6f)
        assertEquals(0.6f, HeldBlend.SCREEN.apply(0.2f, 0.5f), 1e-6f)
        assertEquals(0.7f, HeldBlend.SCREEN.apply(0.25f, 0.6f), 1e-6f)
        assertEquals(1f, HeldBlend.SCREEN.apply(1f, 0.4f), 1e-6f)
        assertEquals(1f, HeldBlend.SCREEN.apply(0.4f, 1f), 1e-6f)
        // Below black stays linear (noise around black averages out instead of lifting the shadows).
        assertEquals(0.4f, HeldBlend.SCREEN.apply(-0.2f, 0.5f), 1e-6f)
        assertEquals(-0.01f, HeldBlend.SCREEN.apply(-0.01f, 0f), 1e-6f)
        assertEquals(1f, HeldBlend.SCREEN.apply(1.5f, 0.3f), 1e-6f)

        // Darken: min(a, b)
        assertEquals(0f, HeldBlend.DARKEN.apply(0f, 0f), 1e-6f)
        assertEquals(0.2f, HeldBlend.DARKEN.apply(0.2f, 0.8f), 1e-6f)
        assertEquals(0.3f, HeldBlend.DARKEN.apply(0.9f, 0.3f), 1e-6f)
        assertEquals(1f, HeldBlend.DARKEN.apply(1f, 1f), 1e-6f)
    }

    @Test
    fun blendRawMatchesFormulasWithBlackAndWhiteLevels() {
        val black = floatArrayOf(100f, 100f, 100f, 100f)
        val white = 1100f // range = 1000 for exact decimal values
        // Normalized pairs: (0.2, 0.6), (0.5, 0.5), (0.0, 0.8), (1.0, 0.3)
        val a = shortArrayOf(300, 600, 100, 1100)
        val b = shortArrayOf(700, 600, 900, 400)

        assertArrayEquals(shortArrayOf(500, 600, 500, 750), HeldBlend.MIX.blendRaw(a, b, 2, 2, black, white))
        assertArrayEquals(shortArrayOf(700, 600, 900, 1100), HeldBlend.LIGHTEN.blendRaw(a, b, 2, 2, black, white))
        assertArrayEquals(shortArrayOf(780, 850, 900, 1100), HeldBlend.SCREEN.blendRaw(a, b, 2, 2, black, white))
        assertArrayEquals(shortArrayOf(300, 600, 100, 400), HeldBlend.DARKEN.blendRaw(a, b, 2, 2, black, white))
    }

    @Test
    fun blendRawHandlesUnsignedSamplesAboveShortMaxAndPerSiteBlack() {
        val black = floatArrayOf(64f, 65f, 63f, 66f)
        val white = 65535f
        val a = shortArrayOf(40000.toShort(), 100, 50000.toShort(), 200)
        val b = shortArrayOf(20000.toShort(), 30000.toShort(), 100, 60000.toShort())

        val darken = HeldBlend.DARKEN.blendRaw(a, b, 2, 2, black, white)
        assertEquals(20000, darken[0].toInt() and 0xFFFF)
        assertEquals(100, darken[1].toInt() and 0xFFFF)
        assertEquals(100, darken[2].toInt() and 0xFFFF)
        assertEquals(200, darken[3].toInt() and 0xFFFF)

        val lighten = HeldBlend.LIGHTEN.blendRaw(a, b, 2, 2, black, white)
        assertEquals(40000, lighten[0].toInt() and 0xFFFF)
        assertEquals(30000, lighten[1].toInt() and 0xFFFF)
        assertEquals(50000, lighten[2].toInt() and 0xFFFF)
        assertEquals(60000, lighten[3].toInt() and 0xFFFF)
    }

    @Test
    fun blendRawPreservesBelowBlackNoiseInScreen() {
        val black = floatArrayOf(100f, 100f, 100f, 100f)
        val white = 1100f
        // a = 90 (below black: -0.01), b = 100 (black: 0.0) -> screen = -0.01 -> 90 (not clamped to 100)
        val a = shortArrayOf(90, 90, 90, 90)
        val b = shortArrayOf(100, 100, 100, 100)
        assertArrayEquals(shortArrayOf(90, 90, 90, 90), HeldBlend.SCREEN.blendRaw(a, b, 2, 2, black, white))
    }
}
