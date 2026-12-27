package app.rawboy.develop

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Presets' groups (the Film tone mapper in Light, local contrast in Detail, the two denoises in Denoise & sharpening), as RawBoy Web's Presets.ts. */
class PresetsTest {
    @Test
    fun lightGroupCarriesTheFilm() {
        val film = DevelopParams(film = "ektar100", filmAmount = 70f, filmGrain = 150f, halation = 50f)
        val preset = Presets.decode(Presets.encode(listOf(Presets.capture("Ektar", film, setOf(PresetGroup.LIGHT))))).single()
        val applied = Presets.apply(preset, DevelopParams())
        assertEquals("ektar100", applied.film)
        assertEquals(70f, applied.filmAmount, 0f)
        assertEquals(150f, applied.filmGrain, 0f)
        assertEquals(50f, applied.halation, 0f)
        // A Light preset saved without film turns it off.
        assertNull(Presets.apply(Presets.capture("AgX", DevelopParams(), setOf(PresetGroup.LIGHT)), film).film)
    }

    @Test
    fun presetsFromBeforeFilmLeaveItAlone() {
        val old = """{"format":"rawboy-preset","version":1,"name":"Old","groups":["light"],"values":{"toneMapper":"agx","exposure":1}}"""
        val applied = Presets.apply(Presets.decode(old).single(), DevelopParams(film = "portra400"))
        assertEquals("portra400", applied.film)
        assertEquals(1f, applied.exposure, 0f)
    }

    @Test
    fun detailGroupCarriesLocalContrast() {
        val edited = DevelopParams(localContrast = 35f)
        val preset = Presets.decode(Presets.encode(listOf(Presets.capture("T", edited, setOf(PresetGroup.DETAIL))))).single()
        assertEquals(35f, Presets.apply(preset, DevelopParams()).localContrast, 0f)
    }

    @Test
    fun detailGroupCarriesPortraitBlurButNotFocusDepth() {
        val blur = DevelopParams(depthBlur = 60f, depthFalloff = 70f, depthEdge = 10f, depthFocus = 55f)
        val preset = Presets.decode(Presets.encode(listOf(Presets.capture("Blur", blur, setOf(PresetGroup.DETAIL))))).single()
        val applied = Presets.apply(preset, DevelopParams(depthFocus = 33f))
        assertEquals(60f, applied.depthBlur, 0f)
        assertEquals(70f, applied.depthFalloff, 0f)
        assertEquals(10f, applied.depthEdge, 0f)
        assertEquals(33f, applied.depthFocus, 0f) // where the camera focused belongs to the photo
    }

    @Test
    fun detailGroupCarriesAnamorphicFlareAndColor() {
        val flare = DevelopParams(anamorphic = 45f, anamorphicColor = AnamorphicColor.MAGENTA, anamorphicGhosts = true)
        val preset = Presets.decode(Presets.encode(listOf(Presets.capture("Flare", flare, setOf(PresetGroup.DETAIL))))).single()
        val applied = Presets.apply(preset, DevelopParams())
        assertEquals(45f, applied.anamorphic, 0f)
        assertEquals(AnamorphicColor.MAGENTA, applied.anamorphicColor)
        assertEquals(true, applied.anamorphicGhosts)
    }

    @Test
    fun denoiseGroupCarriesBothDenoisesAndSharpening() {
        // The same cases as web's engine.test.ts ("split denoise in presets").
        val split = DevelopParams(denoise = 30f, colorDenoise = 60f, sharpening = 7f)
        val preset = Presets.decode(Presets.encode(listOf(Presets.capture("Split", split, setOf(PresetGroup.DENOISE))))).single()
        val applied = Presets.apply(preset, DevelopParams(colorDenoise = 5f))
        assertEquals(30f, applied.denoise, 0f)
        assertEquals(60f, applied.effectiveColorDenoise, 0f)
        assertEquals(7f, applied.sharpening, 0f)
        // Detail alone leaves them.
        val detail = Presets.decode(Presets.encode(listOf(Presets.capture("Grain", DevelopParams(denoise = 30f, grain = 40f), setOf(PresetGroup.DETAIL))))).single()
        assertEquals(setOf(PresetGroup.DETAIL), detail.groups)
        val kept = Presets.apply(detail, DevelopParams(denoise = 5f))
        assertEquals(5f, kept.denoise, 0f)
        assertEquals(40f, kept.grain, 0f)
    }

    @Test
    fun presetsFromBeforeTheDenoiseGroupKeepDenoiseOnlyWithoutLight() {
        val detail = Presets.decode(
            """{"format":"rawboy-preset","version":1,"name":"D","groups":["detail"],""" +
                """"values":{"denoise":40,"colorDenoise":80,"sharpening":9,"grain":20}}""",
        ).single()
        assertEquals(setOf(PresetGroup.DETAIL, PresetGroup.DENOISE), detail.groups)
        val a = Presets.apply(detail, DevelopParams())
        assertEquals(40f, a.denoise, 0f)
        assertEquals(80f, a.colorDenoise!!, 0f)
        assertEquals(9f, a.sharpening, 0f)
        assertEquals(20f, a.grain, 0f)
        val scene = Presets.decode(
            """{"format":"rawboy-preset","version":1,"name":"S","groups":["light","detail"],""" +
                """"values":{"contrast":10,"denoise":40,"grain":20}}""",
        ).single()
        assertEquals(setOf(PresetGroup.LIGHT, PresetGroup.DETAIL), scene.groups)
        val b = Presets.apply(scene, DevelopParams(denoise = 5f))
        assertEquals(10f, b.contrast, 0f)
        assertEquals(5f, b.denoise, 0f)
        assertEquals(20f, b.grain, 0f)
    }

    @Test
    fun keepingLensTakesTheOwnPresetsLensOnly() {
        val copied = Presets.capture("Copied", DevelopParams(exposure = 1f, caRed = 10f), setOf(PresetGroup.LIGHT, PresetGroup.LENS))
        val own = Presets.capture("Own", DevelopParams(exposure = 2f, caRed = 20f), setOf(PresetGroup.LIGHT, PresetGroup.LENS))
        val kept = Presets.apply(Presets.keepingLens(copied, own)!!, DevelopParams())
        assertEquals(1f, kept.exposure)
        assertEquals(20f, kept.caRed)
        assertEquals(0f, Presets.apply(Presets.keepingLens(copied, null)!!, DevelopParams()).caRed)
        assertEquals(20f, Presets.apply(Presets.keepingLens(null, own)!!, DevelopParams()).caRed)
        assertNull(Presets.keepingLens(null, null))
    }

    @Test
    fun withoutDenoiseDropsOnlyThatGroup() {
        val p = Presets.capture("Night", DevelopParams(denoise = 50f, grain = 30f), setOf(PresetGroup.DETAIL, PresetGroup.DENOISE))
        val stripped = Presets.withoutDenoise(p)!!
        assertEquals(setOf(PresetGroup.DETAIL), stripped.groups)
        assertEquals(p.id, stripped.id)
        assertFalse("denoise" in stripped.values)
        assertEquals(30f, Presets.apply(stripped, DevelopParams(denoise = 5f)).grain, 0f)
        assertEquals(5f, Presets.apply(stripped, DevelopParams(denoise = 5f)).denoise, 0f)
        assertNull(Presets.withoutDenoise(Presets.capture("Only", DevelopParams(), setOf(PresetGroup.DENOISE))))
        val plain = Presets.capture("Grain", DevelopParams(), setOf(PresetGroup.DETAIL))
        assertTrue(Presets.withoutDenoise(plain) === plain)
    }

    @Test
    fun saveDialogLeavesDenoiseUnticked() {
        assertFalse(PresetGroup.DENOISE in PresetGroup.DEFAULT)
        assertEquals("denoise", PresetGroup.DENOISE.key)
    }

    @Test
    fun presetsFromBeforeColorDenoiseSetBothFromTheOneDenoise() {
        val old = """{"format":"rawboy-preset","version":1,"name":"Old","groups":["detail"],"values":{"denoise":40}}"""
        val applied = Presets.apply(Presets.decode(old).single(), DevelopParams(colorDenoise = 10f))
        assertEquals(40f, applied.denoise, 0f)
        assertNull(applied.colorDenoise)
        assertEquals(40f, applied.effectiveColorDenoise, 0f)
    }

    @Test
    fun presetsWithRemovedLooksGetTheClosestKeptOne() {
        val old = """{"format":"rawboy-preset","version":1,"name":"Old","groups":["light","lut"],""" +
            """"values":{"film":"c200","lut":"asset:luts/Kodak UltraMax 400.cube"}}"""
        val applied = Presets.apply(Presets.decode(old).single(), DevelopParams())
        assertEquals("xtra400", applied.film)
        assertEquals("asset:luts/Yellow Portrait 800.cube", applied.lut)
    }

    @Test
    fun lensPresetsRoundTripAndMatchTheirLens() {
        val lens = Presets.captureLens(DevelopParams(lensDistortion = -12f, lensAnamorphic = -45f, lensCrop = -30f, vignetteAmount = 40f), "XF23mmF2 R WR")
        assertTrue(lens.isLensPreset)
        assertEquals("XF23mmF2 R WR", lens.name)
        val decoded = Presets.decode(Presets.encode(listOf(lens))).single()
        assertEquals("XF23mmF2 R WR", decoded.lens)
        assertTrue(decoded.isLensPreset)
        assertEquals(
            setOf("lensProfile", "lensDistortion", "lensAnamorphic", "lensFisheye", "lensFisheyeFov", "lensFisheyeAuto", "lensFisheyeCircle", "lensFisheyeX", "lensFisheyeY", "lensCrop", "caRed", "caBlue", "vignetteAmount", "vignetteMidpoint"),
            decoded.values.keys,
        )
        val applied = Presets.apply(decoded, DevelopParams())
        assertEquals(-45f, applied.lensAnamorphic, 0f)
        assertEquals(-30f, applied.lensCrop, 0f)
        val look = Presets.capture("Look", DevelopParams(), setOf(PresetGroup.LIGHT, PresetGroup.LENS), "XF23mmF2 R WR")
        assertFalse(look.isLensPreset)
        assertEquals(decoded, Presets.lensPresetFor(listOf(look, decoded), " xf23mmf2 r wr"))
        assertNull(Presets.lensPresetFor(listOf(look, decoded), "XF35mmF2 R WR"))
        // A lens-only preset naming no lens (a manual lens, or saved before the lens was recorded) is only picked by hand.
        val manual = Presets.decode("""{"format":"rawboy-preset","version":1,"name":"Helios 44-2","groups":["lens"],"values":{"lensDistortion":5}}""").single()
        assertNull(manual.lens)
        assertNull(Presets.lensPresetFor(listOf(manual), "XF35mmF2 R WR"))
        assertNull(Presets.lensPresetFor(listOf(manual), ""))
        assertEquals(decoded, Presets.lensPresetFor(listOf(manual, decoded), "XF23mmF2 R WR"))
    }

    @Test
    fun lensPresetsArePickedByLensByIdOrNotAtAll() {
        val auto = Presets.captureLens(DevelopParams(lensDistortion = 3f), "XF23mmF2 R WR")
        val manual = Presets.captureLens(DevelopParams(lensDistortion = -8f), "", "Helios 44-2")
        assertEquals("Helios 44-2", manual.name)
        assertNull(manual.lens)
        val list = listOf(auto, manual)
        assertEquals(auto, Presets.chosenLensPreset(list, null, "XF23mmF2 R WR"))
        assertNull(Presets.chosenLensPreset(list, null, ""))
        assertEquals(manual, Presets.chosenLensPreset(list, manual.id, "XF23mmF2 R WR"))
        assertNull(Presets.chosenLensPreset(list, Presets.NO_LENS_PRESET, "XF23mmF2 R WR"))
        assertNull(Presets.chosenLensPreset(listOf(auto), manual.id, ""))
    }

    @Test
    fun savingALensPresetAgainReplacesTheOneForThatLens() {
        val first = Presets.captureLens(DevelopParams(lensDistortion = 5f), "50mm")
        val other = Presets.captureLens(DevelopParams(lensDistortion = 9f), "85mm")
        val again = Presets.captureLens(DevelopParams(lensDistortion = 7f), "50mm")
        val list = Presets.putLensPreset(listOf(first, other), again)
        assertEquals(listOf(first.id, other.id), list.map { it.id })
        assertEquals(7f, list[0].values["lensDistortion"])
    }

    @Test
    fun namedManualLensPresetsLiveSideBySide() {
        val helios = Presets.captureLens(DevelopParams(lensDistortion = 5f), "", "Helios 44-2")
        val jupiter = Presets.captureLens(DevelopParams(lensDistortion = 2f), "", "Jupiter-9")
        val list = listOf(helios, jupiter).fold(emptyList<Preset>(), Presets::putLensPreset)
        assertEquals(2, list.size)
        val again = Presets.captureLens(DevelopParams(lensDistortion = 7f), "", "helios 44-2 ")
        val updated = Presets.putLensPreset(list, again)
        assertEquals(listOf(helios.id, jupiter.id), updated.map { it.id })
        assertEquals(7f, updated[0].values["lensDistortion"])
        // One photo, one recorded lens, two names: two presets.
        val a = Presets.captureLens(DevelopParams(lensDistortion = 1f), "----", "Helios 44-2")
        val b = Presets.captureLens(DevelopParams(lensDistortion = 2f), "----", "Jupiter-9")
        assertEquals(2, Presets.putLensPreset(listOf(a), b).size)
    }

    @Test
    fun presetsAreGroupedByType() {
        fun preset(name: String, vararg groups: PresetGroup) = Presets.capture(name, DevelopParams(), groups.toSet())
        val lens = preset("Lens", PresetGroup.LENS)
        val grain = preset("Grain", PresetGroup.DETAIL)
        val noise = preset("Noise", PresetGroup.DENOISE, PresetGroup.DETAIL)
        val look = preset("Look", PresetGroup.LIGHT, PresetGroup.DETAIL)
        val both = preset("Both", PresetGroup.LENS, PresetGroup.DETAIL)
        assertEquals(
            listOf("Lens" to listOf(lens), "Detail" to listOf(grain, noise), "Mixed" to listOf(look, both)),
            Presets.typeSections(listOf(look, grain, lens, noise, both)),
        )
        assertEquals(listOf("Detail" to listOf(grain)), Presets.typeSections(listOf(grain)))
    }

    @Test
    fun blackAndWhitePresetsHaveTheirOwnSection() {
        val mono = Presets.capture("Mono", DevelopParams(lut = "asset:luts/Yellow Mono 400.cube"), setOf(PresetGroup.LUT))
        val grey = Presets.capture("Grey", DevelopParams(saturation = -100f), setOf(PresetGroup.COLOR))
        val half = Presets.capture("Half", DevelopParams(lut = "asset:luts/Yellow Mono 400.cube", lutAmount = 50f), setOf(PresetGroup.LUT))
        val warm = Presets.capture("Warm", DevelopParams(lut = "asset:luts/Yellow Warm 200.cube"), setOf(PresetGroup.LUT))
        assertTrue(mono.isMonochrome)
        assertTrue(grey.isMonochrome)
        assertFalse(half.isMonochrome)
        assertFalse(warm.isMonochrome)
        // A film stock drops the LUT, so the photo keeps its colour.
        val film = Presets.capture("Film", DevelopParams(lut = "asset:luts/Yellow Mono 400.cube", film = "portra400"), setOf(PresetGroup.LIGHT, PresetGroup.LUT))
        assertFalse(film.isMonochrome)

        assertEquals(listOf("Color" to listOf(warm, half), "Black & white" to listOf(mono, grey)), Presets.sections(listOf(warm, mono, half, grey)))
        assertEquals(listOf(null to listOf(warm)), Presets.sections(listOf(warm)))
        assertEquals(listOf("Black & white" to listOf(mono)), Presets.sections(listOf(mono)))
    }
}
