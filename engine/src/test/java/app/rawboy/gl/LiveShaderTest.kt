package app.rawboy.gl

import app.rawboy.develop.CurvePoint
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.FilmLeak
import app.rawboy.develop.LightEffects
import app.rawboy.develop.LightLeaks
import app.rawboy.develop.Masks
import app.rawboy.develop.ToneCurves
import app.rawboy.develop.ToneMapper
import app.rawboy.film.FilmData
import app.rawboy.film.FilmStock
import app.rawboy.lens.LensInfo
import app.rawboy.lens.LensTransform
import app.rawboy.lut.LutData
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.FloatBuffer

/** Which version of the develop shader a live picture gets, and what that version leaves out. */
class LiveShaderTest {
    private val cube = LutData("look", 2, FloatBuffer.allocate(24))
    private val film = File("../luts/spektrafilm").let { dir ->
        val stock = JSONObject(dir.resolve("stocks.json").readText()).getJSONArray("stocks").getJSONObject(0)
        FilmData(FilmStock.parse(stock, JSONObject(dir.resolve("formation.json").readText())), cube, cube)
    }

    private fun params(p: DevelopParams, asShot: DevelopParams = DevelopParams(), liveChroma: Float = 0f, still: Boolean = false) = ShaderParams.from(
        p, asShot, cube, LensTransform(LensInfo.none(4000, 3000), p), null, null, null, film = film, liveChroma = liveChroma, stillGrain = still,
    )

    private fun shader(p: DevelopParams, liveChroma: Float = 0f) = LiveShader.of(params(p, liveChroma = liveChroma))

    private val plain = LiveShader(
        film = LiveShader.Film.OFF, lut = false, bloom = false, grain = false, colorDenoise = false, liveChroma = false,
        clarity = false, haloSum = false,
    )

    @Test
    fun aPictureGetsWhatItUses() {
        assertEquals(plain, shader(DevelopParams()))
        // The tones, colour and vignette are in every version.
        assertEquals(
            plain,
            shader(DevelopParams(exposure = 1f, contrast = 10f, lumaContrast = 5f, shadows = 20f, whites = 5f, saturation = 9f, vignetteAmount = -20f, monoFx = true)),
        )
        assertEquals(plain.copy(lut = true, colorDenoise = true), shader(DevelopParams(lut = "look", colorDenoise = 70f)))
        assertEquals(plain, shader(DevelopParams(lut = "look", lutAmount = 0f)))
        assertEquals(plain.copy(grain = true, bloom = true, clarity = true), shader(DevelopParams(grain = 20f, bloom = 30f, highpassContrast = -10f)))
        assertEquals(plain.copy(liveChroma = true), shader(DevelopParams(), liveChroma = 1f))
    }

    @Test
    fun aFilmAloneHasNoToneMapper() {
        val stock = film.stock.id
        val only = plain.copy(film = LiveShader.Film.ONLY)
        assertEquals(only, shader(DevelopParams(film = stock, grain = 20f)))
        assertEquals(plain.copy(film = LiveShader.Film.MIXED, grain = true), shader(DevelopParams(film = stock, filmAmount = 80f, grain = 20f)))
        assertEquals(plain, shader(DevelopParams(film = stock, filmAmount = 0f)))
        // Bloom and halation are both gathered ahead (BloomPrepass, HalationPrepass).
        assertEquals(only.copy(bloom = true), shader(DevelopParams(film = stock, bloom = 20f)))
        assertEquals(only.copy(bloom = true), shader(DevelopParams(film = stock, bloom = 20f, halation = 0f)))
        // Extreme halation gets a lean live shader with film_halo.glsl alone (no tone/finish).
        val extreme = shader(DevelopParams(film = stock, extremeHalation = true))!!
        assertEquals(only.copy(filmHalo = true), extreme)
        val src = extreme.source()
        assertTrue("#define RB_FILM_HALO 1" in src)
        assertTrue("uniform highp sampler2D uHaloMap;" in src)
        assertFalse("uniform highp sampler2D uToneTable;" in src)
    }

    @Test
    fun aStillGrainIsDrawnOnce() {
        val grain = DevelopParams(grain = 20f)
        fun held(p: DevelopParams, still: Boolean = true, holds: Boolean = true) = LiveShader.of(params(p, still = still), holds)?.grainHeld
        assertEquals(true, held(grain))
        assertEquals("video's grain moves", false, held(grain, still = false))
        assertEquals("a renderer without a GrainField", false, held(grain, holds = false))
        assertEquals("no grain", false, held(DevelopParams()))
        assertEquals("the film has its own grain", false, held(grain.copy(film = film.stock.id)))
        assertTrue("const float uGrainHeld = 1.0;" in LiveShader.of(params(grain, still = true), holdsGrain = true)!!.source())
        assertTrue("const float uGrainHeld = 0.0;" in shader(grain)!!.source())
    }

    @Test
    fun anythingElseNeedsTheWholeShader() {
        val d = DevelopParams()
        val others = mapOf(
            "tone mapper" to d.copy(toneMapper = ToneMapper.entries.first { it.shaderId != 0 }),
            "denoise" to d.copy(denoise = 10f),
            "sharpening" to d.copy(sharpening = 10f),
            "local contrast" to d.copy(localContrast = -10f),
            "skin retouch" to d.copy(skinRetouch = 10f),
            "anamorphic" to d.copy(anamorphic = 10f),
            "curves" to d.copy(curves = ToneCurves(rgb = listOf(CurvePoint(0f, 0.1f), CurvePoint(1f, 0.9f)))),
            "fisheye" to d.copy(lensFisheye = 50f),
            "lens crop" to d.copy(lensCrop = -20f),
            "extended crop" to d.copy(cropLeft = -0.1f),
            "red/cyan" to d.copy(caRed = 20f),
            "blue/yellow" to d.copy(caBlue = 20f),
            "leaks" to d.copy(leaks = listOf(LightLeaks.newLeak())),
            "film leaks" to d.copy(filmLeaks = listOf(FilmLeak())),
            "effects" to d.copy(fx = listOf(LightEffects.newEffect())),
            "masks" to d.copy(masks = listOf(Masks.newRadial().let { it.copy(adjust = it.adjust.copy(exposure = 1f)) })),
        )
        for ((name, p) in others) assertNull(name, shader(p))
        assertNull(LiveShader.of(params(d, asShot = d.copy(displaySource = true))))
    }

    @Test
    fun whatIsOffIsAConstant() {
        val whole = Shaders.fragment(forExport = false)
        for (s in listOf(plain, plain.copy(film = LiveShader.Film.ONLY), plain.copy(film = LiveShader.Film.MIXED, lut = true, grain = true))) {
            val source = s.source() // throws when a uniform isn't in the shader any more
            for ((name, value) in s.constants) {
                assertTrue(name, Regex("""(?m)^const \w+ $name(\[\w+])? = """).containsMatchIn(source))
                assertTrue(name, " = $value;" in source)
                assertFalse(name, Regex("""(?m)^uniform .*\b$name\b.*;""").containsMatchIn(source))
            }
            // Nothing but those declarations differs.
            val a = whole.lines()
            val b = source.lines()
            assertEquals(a.size, b.size)
            assertEquals(s.constants.size, a.indices.count { a[it] != b[it] })
        }
    }

    @Test
    fun aRenamedUniformIsNoticed() {
        assertThrows(IllegalStateException::class.java) { LiveShader.withConstants("uniform float uA;\n", mapOf("uB" to "0.0")) }
        assertEquals("const float uA = 0.0; // a", LiveShader.withConstants("uniform float uA; // a", mapOf("uA" to "0.0")))
        assertNotNull(LiveShader.withConstants("uniform highp vec4 uC[MAX];", mapOf("uC" to "x")))
    }
}
