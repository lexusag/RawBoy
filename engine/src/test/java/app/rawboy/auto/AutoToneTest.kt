package app.rawboy.auto

import app.rawboy.auto.analysis.AutoTone
import app.rawboy.auto.analysis.NoiseLevel
import app.rawboy.auto.analysis.SceneStats
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.ToneMapper
import org.junit.Assert.assertEquals
import org.junit.Test

/** RawBoy Pro's Auto button (the same case as web's engine.test.ts). */
class AutoToneTest {
    @Test
    fun applyToTakesLightAndColourAndKeepsTheRest() {
        val current = DevelopParams(
            toneMapper = ToneMapper.FILMIC, exposure = 1f, lut = "portra", lutAmount = 60f, grain = 30f, rotation = 1, skinRetouch = 40f,
        )
        val auto = DevelopParams(exposure = -0.35f, contrast = 20f, saturation = 30f, temperature = 4800f, denoise = 20f, sharpening = 15f, grain = 5f)
        val p = AutoTone.applyTo(current, auto)
        assertEquals(listOf<Any>(ToneMapper.AGX, -0.35f, 20f, 30f, 4800f, 20f), listOf<Any>(p.toneMapper, p.exposure, p.contrast, p.saturation, p.temperature, p.denoise))
        assertEquals(listOf<Any?>("portra", 60f, 30f, 1, 40f), listOf<Any?>(p.lut, p.lutAmount, p.grain, p.rotation, p.skinRetouch))
    }

    @Test
    fun measuredNoiseSetsBothDenoisesAndEasesSharpening() {
        // Canon G9 at ISO 400, lifted 2 EV: heavy noise; colour more than luma.
        assertEquals(Triple(17f, 93f, 8f), AutoTone.measuredNoiseSettings(NoiseLevel(0.0107f, 0.0141f), 2f))
        // A clean Pixel shot at the phone's own exposure: a touch of denoise, full sharpening.
        assertEquals(Triple(0f, 6f, 15f), AutoTone.measuredNoiseSettings(NoiseLevel(0.0023f, 0.0019f), 0f))
        // Very noisy: capped at 100.
        assertEquals(100f, AutoTone.measuredNoiseSettings(NoiseLevel(0.05f, 0.05f), 0f).second)
    }

    @Test
    fun phoneAeIsKeptUnlessItWentDark() {
        fun stats(key: Float, p98: Float) = SceneStats(
            key, -8f, -7f, -4f, p98, p98 + 0.2f, 0f, 0.1f, 0f, 0f, 0f, 0f, 100f, IntArray(1),
        )
        // A normal or bright scene (a white wardrobe): the phone's exposure, even with highlights near clip.
        assertEquals(0f, AutoTone.exposure(stats(0.06f, -1f), phoneAe = true), 1e-6f)
        assertEquals(0f, AutoTone.exposure(stats(0.15f, -0.2f), phoneAe = true), 1e-6f)
        // The AE took the scene down for a white bird or a window: lifted back to the phone's normal key, highlights
        // near clip don't hold it down.
        assertEquals(1.5f, AutoTone.exposure(stats(0.06f / 2.8284271f, -0.1f), phoneAe = true), 1e-4f)
        // Capped at +2 EV.
        assertEquals(2f, AutoTone.exposure(stats(0.001f, -3f), phoneAe = true), 1e-6f)
    }

    @Test
    fun aCameraMeteredRawKeepsItsExposureWhateverTheSkinSays() {
        // A face 3.2% of the frame with dark skin: a metered raw stays at 0 EV; any other raw is steered by the skin.
        val stats = SceneStats(0.0286f, -8f, -7f, -5f, -1.5f, -1.3f, 0f, 0.1f, 0f, 0f, 0.032f, 0.0173f, 183f, IntArray(1))
        assertEquals(0f, AutoTone.exposure(stats, cameraMetered = true), 1e-6f)
        assert(AutoTone.exposure(stats, cameraMetered = false) != 0f)
        // RawBoy Camera's phone exposure still follows the skin.
        assert(AutoTone.exposure(stats, cameraMetered = true, phoneAe = true) > 0.5f)
    }

    @Test
    fun isoTableLumaIsHalfOfColourAtEveryIso() {
        assertEquals(Triple(0f, 0f, 15f), AutoTone.noiseSettings(400f))
        assertEquals(Triple(10f, 20f, 15f), AutoTone.noiseSettings(1600f))
        assertEquals(Triple(23f, 45f, 10f), AutoTone.noiseSettings(6400f))
        assertEquals(Triple(33f, 65f, 5f), AutoTone.noiseSettings(25600f))
        // Camera's luma stays as it was.
        assertEquals(Triple(45f, null, 10f), AutoTone.noiseSettings(6400f, splitLuma = false))
    }

    @Test
    fun autoDenoiseFollowsExposureAndPositiveShadows() {
        val noise = NoiseLevel(0.008f, 0.010f)
        val atZero = AutoTone.measuredNoiseSettings(noise, exposure = 0f, shadows = 0f)
        val atShadows100 = AutoTone.measuredNoiseSettings(noise, exposure = 0f, shadows = 100f)
        val atPlus1Ev = AutoTone.measuredNoiseSettings(noise, exposure = 1f, shadows = 0f)
        // Shadows +100 adds +1 EV to effective noise exposure; negative Shadows does not reduce midtone denoise.
        assertEquals(atPlus1Ev, atShadows100)
        assertEquals(atZero, AutoTone.measuredNoiseSettings(noise, exposure = 0f, shadows = -80f))
        assert(atShadows100.second > atZero.second)
        // ISO fallback shifts effective ISO by exposure + positive shadows.
        assertEquals(AutoTone.noiseSettings(1600f).let { it.first to it.second }, AutoTone.autoDenoise(NoiseLevel.NONE, 400f, exposure = 2f, shadows = 0f))
        assertEquals(AutoTone.noiseSettings(1600f).let { it.first to it.second }, AutoTone.autoDenoise(NoiseLevel.NONE, 400f, exposure = 1f, shadows = 100f))
        // Display sources (JPEG/HEIC) stay at 0.
        assertEquals(0f to null, AutoTone.autoDenoise(noise, 3200f, exposure = 2f, shadows = 100f, displaySource = true))
        // Pro's toggle also keeps sharpening: the measured path's, else the shifted ISO table's.
        assertEquals(AutoTone.measuredNoiseSettings(noise, 0.5f, 30f), AutoTone.autoNoiseSettings(noise, 800f, 0.5f, 30f))
        assertEquals(AutoTone.noiseSettings(1600f), AutoTone.autoNoiseSettings(NoiseLevel.NONE, 400f, exposure = 2f))
    }
}
