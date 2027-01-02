package app.rawboy.color

import app.rawboy.develop.DevelopParams
import app.rawboy.develop.Edits
import app.rawboy.develop.PresetGroup
import app.rawboy.develop.Presets
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The same cases as web's channelorder.test.ts. */
class ChannelOrderTest {
    /** What [m] (on linear Rec.2020) does to a linear sRGB colour. */
    private fun inSrgb(m: DoubleArray, rgb: DoubleArray): DoubleArray {
        val toSrgb = PrimariesTrack.REC2020_TO_SRGB
        return Mat3.apply(toSrgb, Mat3.apply(m, Mat3.apply(Mat3.inverse(toSrgb), rgb)))
    }

    @Test
    fun showsTheChannelsItsNameLists() {
        for (o in ChannelOrder.entries) {
            val named = DoubleArray(3) { "rgb".indexOf(o.key[it]) + 1.0 }
            assertArrayEquals(o.key, named, inSrgb(o.matrix(), doubleArrayOf(1.0, 2.0, 3.0)), 1e-5)
            assertArrayEquals(o.key, DoubleArray(3) { 0.18 }, Mat3.apply(o.matrix(), DoubleArray(3) { 0.18 }), 1e-6)
        }
    }

    @Test
    fun lightAddedBeforeItKeepsItsColour() {
        for (o in ChannelOrder.entries) {
            val v = o.before(floatArrayOf(1f, 2f, 4f, 7f))
            val (r, g, b) = Mat3.apply(o.matrix(), DoubleArray(3) { v[it].toDouble() })
            assertTrue(o.key, r < g && g < b)
            assertEquals(7f, v[3], 0f)
        }
    }

    @Test
    fun isKeptInEditsAndColorPresets() {
        val p = DevelopParams(channelOrder = ChannelOrder.GBR)
        assertEquals(p, Edits.decode(Edits.encode(p, DevelopParams())!!, DevelopParams()))
        val preset = Presets.decode(Presets.encode(listOf(Presets.capture("IR", p, setOf(PresetGroup.COLOR))))).single()
        assertEquals(ChannelOrder.GBR, Presets.apply(preset, DevelopParams()).channelOrder)
        assertEquals(ChannelOrder.GBR, Presets.apply(preset.copy(values = mapOf("channelOrder" to "rrr")), p).channelOrder)
    }
}
