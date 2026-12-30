package app.rawboy.gl

import app.rawboy.develop.DevelopParams
import app.rawboy.develop.Finish
import app.rawboy.develop.LayerAdjust
import app.rawboy.develop.LevelsSetting
import app.rawboy.develop.MaskLayer
import app.rawboy.develop.MaskShape
import app.rawboy.develop.Tone
import app.rawboy.develop.ToneChannel
import app.rawboy.lens.LensInfo
import app.rawboy.lens.LensTransform
import app.rawboy.retouch.PortraitRetouch
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** RawBoy Camera's photo editor: its version of the shader, when it is used, and what the Halation effect starts from. */
class EditorShaderTest {
    @Test
    fun theOtherAppsShaderHasNoneOfIt() {
        for (export in listOf(false, true)) {
            val plain = Shaders.fragment(export)
            for (name in listOf("uToneTable", "uFinishParts", "uHaloMap", "RB_WIDE 1", "lookClipWarning")) assertFalse(name, plain.contains(name))
            val editor = Shaders.fragment(export, editor = true)
            for (name in listOf("uniform highp sampler2D uToneTable;", "uniform highp sampler2D uHaloMap;", "#define RB_WIDE 1", "applyFinish(c);", "applyLayerTones(c, lm);")) {
                assertTrue(name, editor.contains(name))
            }
            // What GLSL ES 3.00 doesn't know, and a declaration that would take a unit of its own.
            assertFalse(editor.contains("texture2D"))
            assertFalse(editor.contains("uniform highp sampler2D uFinishTable"))
            assertEquals(!export, editor.contains("c = lookClipWarning(c)"))
        }
        assertTrue(Shaders.FINISH_ROW == 15)
    }

    private fun params(p: DevelopParams, halo: PreviewImage? = null) = ShaderParams.from(
        p, p, null, LensTransform(LensInfo.none(64, 48), p), base = null, bloomSources = null, skinMask = null, haloSource = halo,
    )

    @Test
    fun onlyWhatNeedsItUsesIt() {
        assertFalse(params(DevelopParams(contrast = 20f)).editor)
        assertFalse("nothing to take its light from", params(DevelopParams(filmHalo = 50f)).editor)
        assertTrue(params(DevelopParams(finish = Finish(warmth = 10f))).editor)
        val tone = Tone.NONE.with(ToneChannel.RGB, LevelsSetting(black = 10f))
        assertTrue(params(DevelopParams(tone = tone)).editor)
        val layer = params(DevelopParams(masks = listOf(MaskLayer("a", "a", shape = MaskShape.Radial(0.5f, 0.5f, 0.2f, 0.2f, 0f, 50f), adjust = LayerAdjust(tone = tone)))))
        assertTrue("a layer that has only a tone is packed", layer.editor)
        assertNotNull(layer.layers.tones[0])
        assertEquals("a live renderer draws with the whole shader", null, LiveShader.of(params(DevelopParams(tone = tone))))
    }

    private fun image(w: Int, h: Int, at: (Int, Int) -> List<Float>): PreviewImage {
        val b = ByteBuffer.allocateDirect(w * h * 6).order(ByteOrder.nativeOrder())
        for (y in 0 until h) for (x in 0 until w) at(x, y).forEach { b.putShort(PortraitRetouch.floatToHalf(it)) }
        return PreviewImage(w, h, b, w, h)
    }

    @Test
    fun aLampIsRaisedAndASkyIsNot() {
        val scene = image(300, 200) { x, y -> if (x > 200 || (x in 60..63 && y in 60..63)) listOf(1f, 1f, 1f) else listOf(0.1f, 0.1f, 0.1f) }
        val s = FilmHalo.source(scene, 1f, display = false)
        fun at(x: Int, y: Int) = PortraitRetouch.halfToFloat(s.pixels.duplicate().order(ByteOrder.nativeOrder()).asShortBuffer().get((y * s.width + x) * 3))
        assertEquals(0.1f, at(20, 20), 1e-3f)
        val lamp = at(61, 61)
        val sky = at(270, 100)
        assertTrue("$lamp $sky", lamp > 3f && sky < lamp / 2)
    }

    @Test
    fun theSpreadLosesNoLight() {
        assertEquals(1f, FilmHalo.SPREAD.sumOf { it.share.toDouble() }.toFloat(), 1e-5f)
        val k = FilmHalo.kernel(36000f / 1024f)
        assertTrue(k.size / 3 <= 32)
        for (g in 0 until 3) {
            var sum = -k[g]
            for (i in 0 until k.size / 3) sum += 2 * k[i * 3 + g]
            assertEquals(1f, sum, 1e-4f)
        }
        val colour = FilmHalo.strength(100f, mono = false)
        assertTrue(colour[0] > 4 * colour[1] && colour[1] > 10 * colour[2])
        assertEquals(0f, FilmHalo.strength(0f, mono = true)[0], 0f)
    }

    @Test
    fun extremeHalationSpreadAndLiveShader() {
        assertEquals(1f, FilmHalo.EXTREME_SPREAD.sumOf { it.share.toDouble() }.toFloat(), 1e-5f)
        assertEquals(512 to 384, FilmHalo.targetSize(1024, 768, extreme = true))
        assertEquals(1024 to 768, FilmHalo.targetSize(1024, 768, extreme = false))
        assertEquals(512 to 384, FilmHalo.targetSize(512, 384, extreme = true))
        assertEquals(256 to 192, FilmHalo.targetSize(512, 384, extreme = true, live = true))
        // The viewfinder's coarser map still holds the whole widest Gaussian, and the narrowest is more than a texel wide.
        assertTrue(FilmHalo.kernel(36000f / 256f, FilmHalo.EXTREME_SPREAD).size / 3 <= 32)
        assertTrue(FilmHalo.EXTREME_SPREAD.minOf { it.um } > 36000f / 256f)
        val k = FilmHalo.kernel(36000f / 512f, FilmHalo.EXTREME_SPREAD)
        assertTrue(k.size / 3 <= 32)
        for (g in 0 until 3) {
            var sum = -k[g]
            for (i in 0 until k.size / 3) sum += 2 * k[i * 3 + g]
            assertEquals(1f, sum, 1e-4f)
        }
        val extreme = FilmHalo.extremeStrength(mono = false)
        val normal = FilmHalo.strength(100f, mono = false)
        assertTrue(extreme[0] > normal[0] * 2f && extreme[0] > 4f * extreme[1] && extreme[1] > 8f * extreme[2])
        val mono = FilmHalo.extremeStrength(mono = true)
        assertEquals(1f, mono[3], 0f)
        assertTrue(mono[0] > FilmHalo.strength(100f, mono = true)[0] * 2f)
        // Raw viewfinder: the still clips at the boost left over once its longer exposure has taken its share.
        assertEquals(1.2f, FilmHalo.liveClip(raw = true, boosted = false, wide = false, scale = 2f, boost = 2.4f), 1e-4f)
        assertEquals(1f, FilmHalo.liveClip(raw = true, boosted = false, wide = false, scale = 1f, boost = 1f), 0f)
        assertEquals(2.4f, FilmHalo.liveClip(raw = true, boosted = true, wide = false, scale = 1f, boost = 2.4f), 1e-4f)
        assertEquals(0.5f, FilmHalo.liveClip(raw = false, boosted = false, wide = false, scale = 0.5f, boost = 1f), 0f)
        val liveHalo = Shaders.fragment(forExport = false, filmHalo = true)
        assertTrue(liveHalo.contains("#define RB_FILM_HALO 1"))
        assertTrue(liveHalo.contains("uniform highp sampler2D uHaloMap;"))
        assertFalse(liveHalo.contains("uniform highp sampler2D uToneTable;"))
        assertFalse(liveHalo.contains("uFinishParts"))
        assertFalse(liveHalo.contains("applyFinish"))
    }
}
