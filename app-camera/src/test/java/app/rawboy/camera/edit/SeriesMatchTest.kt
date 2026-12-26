package app.rawboy.camera.edit

import app.rawboy.develop.DevelopParams
import kotlin.math.pow
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The match of a series: which way it goes, how far, and when it stays out of it (iOS `SeriesMatchTests`). */
class SeriesMatchTest {
    private val w = 96
    private val h = 64

    /** A made-up scene: sky, a grey wall, dark ground, some colour; [ev] and [warm] (log2 of R/B) change the light in the raw. */
    private fun picture(ev: Float = 0f, warm: Float = 0f, night: Boolean = false, panned: Int = 0): FloatArray {
        val px = FloatArray(w * h * 3)
        var seed = 7uL
        fun noise(): Float {
            seed = seed * 6364136223846793005uL + 1442695040888963407uL
            return (seed shr 40).toFloat() / (1 shl 24)
        }
        val gain = 2f.pow(ev)
        for (y in 0 until h) for (x in 0 until w) {
            val c = when {
                night -> if (noise() > 0.97f) floatArrayOf(0.6f, 0.4f, 0.1f) else floatArrayOf(0.0006f, 0.0006f, 0.0008f)
                y < 24 -> floatArrayOf(0.20f, 0.26f, 0.34f)
                (x + panned) % 96 < 50 -> floatArrayOf(0.09f, 0.09f, 0.09f)
                else -> floatArrayOf(0.03f, 0.028f, 0.015f)
            }
            val t = gain * 2f.pow((noise() - 0.5f) * 1.2f)
            val i = (y * w + x) * 3
            px[i] = c[0] * t * 2f.pow(warm / 2)
            px[i + 1] = c[1] * t
            px[i + 2] = c[2] * t * 2f.pow(-warm / 2)
        }
        return px
    }

    private fun shot(ev: Float = 0f, kelvin: Float = 5200f) = DevelopParams(exposure = ev, temperature = kelvin)

    private fun scene(px: FloatArray, shot: DevelopParams, iso: Float = 100f, raw: Boolean = true) =
        SeriesMatch.scene(w, h, { px[it] }, shot, shot, iso, raw)

    private fun source(edited: DevelopParams = shot()) = SeriesMatch.Source(scene(picture(), shot()), edited)

    private fun change(s: SeriesMatch.Scene, pasted: DevelopParams, to: SeriesMatch.Source = source(), exposure: Boolean = true, white: Boolean = true) =
        SeriesMatch.change(s, to, pasted, exposure, white)

    @Test
    fun aFrameMeteredDarkerGetsLighter() {
        for (ev in listOf(-0.9f, -0.4f, 0f, 0.35f, 1f)) {
            // Panned a little too: never the same frame twice.
            val c = change(scene(picture(ev = ev, panned = 9), shot()), shot())!!
            assertEquals("$ev", -ev, c.ev, 0.11f)
        }
        // What the camera's own develop put on top counts too.
        assertEquals(0f, change(scene(picture(ev = -0.5f), shot(0.5f)), shot(1.2f))!!.ev, 0.06f)
    }

    @Test
    fun onlyWhatWasCopied() {
        val other = scene(picture(ev = -0.6f), shot(0f, 6000f))
        val light = change(other, shot(0f, 6000f), white = false)!!
        assertNull(light.temperature)
        assertTrue(light.ev > 0.4f)
        assertEquals(0f, change(other, shot(0f, 6000f), exposure = false)!!.ev, 0f)
    }

    /** One light, and the camera's guess wandered: the raw's colours moved the other way, and one white puts them right. */
    @Test
    fun oneLightGetsOneWhite() {
        val apart = 1e6f / 4600 - 1e6f / 5200
        val wandered = scene(picture(warm = -0.0111f * apart), shot(0f, 4600f))
        // The source's white was changed: pasted as it is, that is right already.
        val edited = shot(0f, 6000f)
        assertNull(change(wandered, edited, source(edited))!!.temperature)
        // It wasn't: each photo has its own shot's, and gets the source's.
        assertEquals(5200f, change(wandered, shot(0f, 4600f))!!.temperature!!, 60f)
    }

    /** The light turned warmer, and the camera followed: so does the copied white. */
    @Test
    fun changedLightMovesTheWhite() {
        val edited = shot(0f, 6000f)
        val to = change(scene(picture(), shot(0f, 4600f)), edited, source(edited))!!.temperature!!
        assertTrue(to < 6000f)
        assertEquals(1e6f / 4600 - 1e6f / 5200, 1e6f / to - 1e6f / 6000, 2f)
    }

    @Test
    fun anotherSceneStaysAsPastedAndAJpegKeepsItsWhite() {
        assertNull(change(scene(picture(night = true), shot()), shot()))
        assertNull("lamp light", change(scene(picture(), shot(0f, 2900f)), shot()))
        assertNull(change(scene(picture(), shot(), iso = 3200f), shot()))
        val jpeg = change(scene(picture(ev = -0.5f), shot(0f, 6504f), raw = false), shot(0f, 6504f))
        assertNotNull(jpeg)
        assertNull(jpeg!!.temperature)
        assertEquals(0.5f, jpeg.ev, 0.11f)
    }

    @Test
    fun itStaysOnTheRuler() {
        assertEquals(0.2f, change(scene(picture(ev = -1f), shot()), shot(4.8f))!!.ev, 0.001f)
        assertNull("nothing to see", change(SeriesMatch.scene(1, 1, { 0f }, shot(), shot(), 100f, true), shot()))
    }

    @Test
    fun aChangeLiesOnThePastedValues() {
        val p = shot(0.7f, 6000f)
        assertEquals(p, SeriesMatch.Change().applied(p))
        val out = SeriesMatch.Change(0.4f, 5750f, 3f).applied(p)
        assertEquals(1.1f, out.exposure, 0.001f)
        assertEquals(5750f, out.temperature, 0f)
        assertEquals(3f, out.tint, 0f)
    }
}
