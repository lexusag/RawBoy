package app.rawboy.auto

import app.rawboy.auto.looks.Adjustments
import app.rawboy.auto.looks.LookApplier
import app.rawboy.auto.looks.Looks
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.PresetGroup
import app.rawboy.develop.Presets
import org.junit.Assert.assertEquals
import org.junit.Test

/** Auto's rotation (the same case as web's engine.test.ts) and RawBoy presets in place of a look. */
class LookApplierTest {
    @Test
    fun rotationAddsQuarterTurnsWrappingAtFour() {
        fun rotation(base: Int, adjust: Int, strength: Float = 100f) =
            LookApplier.apply(DevelopParams(rotation = base), Looks.NATURAL, strength, Adjustments(rotation = adjust), hasFace = false).rotation
        assertEquals(1, rotation(1, 0))
        assertEquals(0, rotation(1, 3))
        assertEquals(3, rotation(0, 3, strength = 0f))
    }

    @Test
    fun cleanLookIsGrainFreeAndSmoothsSurfaces() {
        val raw = DevelopParams(contrast = 15f, saturation = 30f, grain = 5f, denoise = 10f, colorDenoise = 25f, sharpening = 15f)
        val full = LookApplier.apply(raw, Looks.CLEAN, 100f, Adjustments.NONE, hasFace = true)
        assertEquals("asset:luts/Clean.cube", full.lut)
        assertEquals(0f, full.grain, 0f)
        assertEquals(24f, full.contrast, 1e-4f)
        assertEquals(52f, full.saturation, 1e-4f)
        assertEquals(14f, full.lumaContrast, 1e-4f)
        assertEquals(15f, full.shadows, 1e-4f)
        assertEquals(-14f, full.localContrast, 1e-4f)
        assertEquals(23f, full.sharpening, 1e-4f)
        assertEquals(19.6f, full.denoise, 1e-3f)
        assertEquals(89f, full.colorDenoise!!, 1e-3f)

        val display = LookApplier.apply(DevelopParams(displaySource = true, grain = 5f), Looks.CLEAN, 100f, Adjustments.NONE, hasFace = false)
        assertEquals(0f, display.grain, 0f)
        assertEquals(0f, display.denoise, 0f)
        assertEquals(0f, display.sharpening, 0f)

        val none = LookApplier.apply(raw, Looks.CLEAN, 0f, Adjustments.NONE, hasFace = true)
        assertEquals(5f, none.grain, 0f)
        assertEquals(10f, none.denoise, 0f)
        assertEquals(0f, none.localContrast, 0f)
    }

    @Test
    fun presetOverridesItsGroupsAndAdjustmentsStillApply() {
        val edited = DevelopParams(
            exposure = 0.7f, contrast = 20f, lut = "asset:luts/x.cube", lutAmount = 60f, lensProfile = false,
            lensDistortion = 25f, vignetteAmount = 30f, sharpening = 40f, temperature = 4000f,
        )
        val preset = Presets.capture("Street", edited, setOf(PresetGroup.LIGHT, PresetGroup.LUT, PresetGroup.LENS, PresetGroup.DETAIL))
        val base = DevelopParams(exposure = 1.2f, temperature = 5600f, denoise = 20f)
        val p = LookApplier.applyPreset(base, preset, Adjustments.NONE)
        assertEquals(0.7f, p.exposure, 1e-6f)
        assertEquals("asset:luts/x.cube", p.lut)
        assertEquals(false, p.lensProfile)
        assertEquals(25f, p.lensDistortion, 1e-6f)
        assertEquals(30f, p.vignetteAmount, 1e-6f)
        assertEquals(5600f, p.temperature, 1e-6f) // white balance wasn't in the preset
        val brighter = LookApplier.applyPreset(base, preset, Adjustments(brightness = 100f, grain = 10f))
        assertEquals(3.7f, brighter.exposure, 1e-5f)
        assertEquals(edited.grain + 10f, brighter.grain, 1e-6f)
    }

    @Test
    fun noiseSettingsComeFromTheAutoDevelopNotThePreset() {
        // The preset was made on a clean ISO 100 shot; this photo is ISO 6400, so Auto measured far more noise.
        val edited = DevelopParams(denoise = 5f, colorDenoise = 8f, sharpening = 40f, localContrast = 30f)
        val preset = Presets.capture("Night", edited, setOf(PresetGroup.DETAIL))
        val base = DevelopParams(denoise = 60f, colorDenoise = 75f, sharpening = 6f)
        val p = LookApplier.applyPreset(base, preset, Adjustments.NONE)
        assertEquals(60f, p.denoise, 1e-6f)
        assertEquals(75f, p.colorDenoise!!, 1e-6f)
        assertEquals(6f, p.sharpening, 1e-6f)
        assertEquals(30f, p.localContrast, 1e-6f) // the rest of Detail still comes from the preset
        val less = LookApplier.applyPreset(base, preset, Adjustments(denoise = -20f))
        assertEquals(24f, less.denoise, 1e-4f) // luma goes first when lowering Denoise
        assertEquals(71f, less.colorDenoise!!, 1e-4f)
    }

    @Test
    fun aPresetWithTheDenoiseGroupSetsTheNoiseSettings() {
        val edited = DevelopParams(denoise = 5f, colorDenoise = 8f, sharpening = 40f)
        val preset = Presets.capture("Clean", edited, setOf(PresetGroup.DENOISE))
        val base = DevelopParams(denoise = 60f, colorDenoise = 75f, sharpening = 6f)
        val p = LookApplier.applyPreset(base, preset, Adjustments.NONE)
        assertEquals(5f, p.denoise, 1e-6f)
        assertEquals(8f, p.colorDenoise!!, 1e-6f)
        assertEquals(40f, p.sharpening, 1e-6f)
    }

    @Test
    fun denoiseMovesColourFirstAndLumaLaterAndGently() {
        // The same cases as web's engine.test.ts.
        val base = DevelopParams(denoise = 20f, colorDenoise = 30f)
        fun check(denoise: Float, luma: Float, color: Float) {
            val p = LookApplier.apply(base, Looks.NATURAL, 100f, Adjustments(denoise = denoise), hasFace = false)
            assertEquals(luma, p.denoise, 1e-4f)
            assertEquals(color, p.colorDenoise!!, 1e-4f)
        }
        check(0f, 20f, 30f)
        check(25f, 23.75f, 73.75f)
        check(50f, 35f, 100f)
        check(100f, 80f, 100f)
        check(-20f, 0f, 26f)
        check(-100f, 0f, 0f)
        // A colour denoise that follows luma gets its own value once Denoise moves.
        val iso = DevelopParams(denoise = 20f, colorDenoise = null)
        val p = LookApplier.apply(iso, Looks.NATURAL, 100f, Adjustments(denoise = 50f), hasFace = false)
        assertEquals(35f, p.denoise, 1e-4f)
        assertEquals(95f, p.colorDenoise!!, 1e-4f)
        assertEquals(null, LookApplier.apply(iso, Looks.NATURAL, 100f, Adjustments.NONE, hasFace = false).colorDenoise)
    }

    @Test
    fun lensPresetChangesOnlyTheLensSettingsOnTopOfTheLook() {
        val lens = Presets.captureLens(
            DevelopParams(lensProfile = false, lensDistortion = -15f, lensAnamorphic = -45f, lensCrop = -30f, caRed = 30f, caBlue = -10f, vignetteAmount = 20f, vignetteMidpoint = 30f),
            "24mm",
        )
        val base = DevelopParams(exposure = 1.2f, temperature = 5600f)
        val look = Looks.NATURAL
        val plain = LookApplier.develop(base, look, 100f, Adjustments.NONE, hasFace = false, preset = null, lensPreset = null)
        val p = LookApplier.develop(base, look, 100f, Adjustments.NONE, hasFace = false, preset = null, lensPreset = lens)
        assertEquals(
            plain.copy(lensProfile = false, lensDistortion = -15f, lensAnamorphic = -45f, lensCrop = -30f, caRed = 30f, caBlue = -10f, vignetteAmount = p.vignetteAmount, vignetteMidpoint = 30f),
            p,
        )
        // The look's own vignette stays on top of the lens preset's.
        assertEquals((20f + plain.vignetteAmount - base.vignetteAmount).coerceIn(-100f, 100f), p.vignetteAmount, 1e-5f)
        // A RawBoy preset's Lens group gives way to the lens preset; its other groups stay.
        val street = Presets.capture("Street", DevelopParams(exposure = 0.3f, lensDistortion = 40f, lensAnamorphic = 25f, lensCrop = 15f, vignetteAmount = -50f), setOf(PresetGroup.LIGHT, PresetGroup.LENS))
        val q = LookApplier.develop(base, look, 100f, Adjustments.NONE, hasFace = false, preset = street, lensPreset = lens)
        assertEquals(0.3f, q.exposure, 1e-6f)
        assertEquals(-15f, q.lensDistortion, 1e-6f)
        assertEquals(-45f, q.lensAnamorphic, 1e-6f)
        assertEquals(-30f, q.lensCrop, 1e-6f)
        assertEquals(20f, q.vignetteAmount, 1e-6f)
    }

    @Test
    fun rawBoyEditsDevelopAsTheyAreWithTheAdjustmentsOnTop() {
        val edits = DevelopParams(exposure = 0.5f, denoise = 40f, sharpening = 20f, cropLeft = 0.1f, rotation = 1)
        assertEquals(edits, LookApplier.applyEdits(edits, Adjustments.NONE))
        val p = LookApplier.applyEdits(edits, Adjustments(brightness = 50f, denoise = -10f, rotation = 1))
        assertEquals(2f, p.exposure, 1e-6f) // Brightness 50 = +1.5 EV
        assertEquals(21f, p.denoise, 1e-4f) // RawBoy's own denoise, not re-measured (Denoise -10 takes luma first)
        assertEquals(20f, p.sharpening, 1e-6f)
        assertEquals(0.1f, p.cropLeft, 0f)
        assertEquals(2, p.rotation)
    }

    @Test
    fun cropAndStraightenArePartOfTheAdjustments() {
        val crop = app.rawboy.develop.CropRect(0.1f, 0.2f, 0.6f, 0.9f)
        val adjust = Adjustments(straighten = 2.5f, crop = crop)
        // On a look, and over RawBoy edits (where the crop replaces the edits' own and the angle adds to theirs).
        val p = LookApplier.apply(DevelopParams(), Looks.NATURAL, 100f, adjust, hasFace = false)
        assertEquals(crop, app.rawboy.develop.CropRect(p.cropLeft, p.cropTop, p.cropRight, p.cropBottom))
        assertEquals(2.5f, p.straighten, 0f)
        val e = LookApplier.applyEdits(DevelopParams(cropLeft = 0.3f, straighten = 1f), adjust)
        assertEquals(0.1f, e.cropLeft, 0f)
        assertEquals(3.5f, e.straighten, 1e-6f)
        // Nothing set: the develop's own crop stays.
        assertEquals(0.3f, LookApplier.applyEdits(DevelopParams(cropLeft = 0.3f), Adjustments.NONE).cropLeft, 0f)
    }

    @Test
    fun whiteBalanceAdjustSolvesForWarmthAndTint() {
        val base = DevelopParams(temperature = 5000f, tint = 0f)
        val unadjusted = LookApplier.develop(base, Looks.NATURAL, 100f, Adjustments.NONE, hasFace = false, preset = null, lensPreset = null)

        val (w0, t0) = LookApplier.whiteBalanceAdjust(unadjusted, 5000f, 0f)
        assertEquals(0f, w0, 1e-6f)
        assertEquals(0f, t0, 1e-6f)

        val (wWarmer, tWarmer) = LookApplier.whiteBalanceAdjust(unadjusted, 7071f, 15f)
        assertEquals(50f, wWarmer, 1e-6f)
        val developed = LookApplier.develop(base, Looks.NATURAL, 100f, Adjustments(warmth = wWarmer, tint = tWarmer), hasFace = false, preset = null, lensPreset = null)
        assertEquals(7071f, developed.temperature, 10f)
        assertEquals(15f, developed.tint, 1f)

        val (wMax, tMax) = LookApplier.whiteBalanceAdjust(unadjusted, 50000f, 100f)
        assertEquals(100f, wMax, 1e-6f)
        assertEquals(50f, tMax, 1e-6f)
    }

    @Test
    fun lookApplierAdaptsDenoiseToBrightnessAndPresetExposureAndShadows() {
        val noise = app.rawboy.auto.analysis.NoiseLevel(0.008f, 0.010f)
        val base = DevelopParams(exposure = 0f, shadows = 0f)
        val neutral = LookApplier.apply(base, Looks.NATURAL, 100f, Adjustments.NONE, hasFace = false, noise = noise, iso = 800f)
        val brighter = LookApplier.apply(base, Looks.NATURAL, 100f, Adjustments(brightness = 50f), hasFace = false, noise = noise, iso = 800f)
        val darker = LookApplier.apply(base, Looks.NATURAL, 100f, Adjustments(brightness = -50f), hasFace = false, noise = noise, iso = 800f)
        assert(brighter.colorDenoise!! > neutral.colorDenoise!!)
        assert(darker.colorDenoise!! < neutral.colorDenoise!!)
        // Preset without Denoise group adapts to the preset's exposure & shadows.
        val liftedShadows = Presets.capture("Shadow lift", DevelopParams(exposure = 0.5f, shadows = 80f), setOf(PresetGroup.LIGHT))
        val pAuto = LookApplier.applyPreset(base, liftedShadows, Adjustments.NONE, noise = noise, iso = 800f)
        assert(pAuto.colorDenoise!! > neutral.colorDenoise!!)
        // Preset with explicit Denoise group keeps its own denoise values.
        val fixedDenoise = Presets.capture("Fixed denoise", DevelopParams(exposure = 1f, denoise = 12f, colorDenoise = 34f), setOf(PresetGroup.LIGHT, PresetGroup.DENOISE))
        val pFixed = LookApplier.applyPreset(base, fixedDenoise, Adjustments.NONE, noise = noise, iso = 800f)
        assertEquals(12f, pFixed.denoise, 1e-4f)
        assertEquals(34f, pFixed.colorDenoise!!, 1e-4f)
    }
}
