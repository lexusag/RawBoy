package app.rawboy.camera.edit

import app.rawboy.auto.analysis.NoiseLevel
import app.rawboy.camera.CameraSettings
import app.rawboy.camera.Edition
import app.rawboy.camera.ShotDevelop
import app.rawboy.camera.capture.ManualWhite
import app.rawboy.camera.platform.ActivePlatform
import app.rawboy.camera.platform.ChipVendor
import app.rawboy.camera.platform.PhoneDescription
import app.rawboy.color.BwFilter
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.Edits
import app.rawboy.lens.FrameAspect
import app.rawboy.raw.BlackFix
import app.rawboy.session.RenderContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Another look on a photo that is already shot (mirrors iOS LookFinishCropTests), and the record it comes from. */
class LookBasesTest {
    private val pixel = ActivePlatform.resolve(PhoneDescription(ChipVendor.TENSOR, manufacturer = "Google"), null).profile
    private val defaults = DevelopParams(temperature = 4870f, tint = 3f, clipLevel = 0.93f)
    private val auto = defaults.copy(exposure = 0.61f, contrast = 11f, shadows = 12f, denoise = 14f, sharpening = 12f, grain = 6f)
    private val floors = ShotDevelop.Floors(denoise = 33f, shadows = 41f, noise = NoiseLevel(0.004f, 0.006f))

    private fun recipe(s: CameraSettings, free: DevelopParams = auto): CaptureRecipe {
        val shot = CaptureRecipe.develop(s, auto, true, floors, pixel).copy(cropLeft = 0.1f, cropRight = 0.9f)
        return CaptureRecipe(CaptureRecipe.Pick.of(s), scene = CaptureRecipe.sceneOf(shot, auto, free, true, floors))
    }

    /** As the editor makes them: from what was written and read again. */
    private fun bases(r: CaptureRecipe): LookBases {
        val read = CaptureRecipe.parse(r.toJson().toString())!!
        return LookBases(Edits.decodeFull(read.scene!!.shot, defaults)!!, defaults, read, pixel)
    }

    private val film = CameraSettings(film = true, filmLookId = "portra400", exposureEv = 2f / 3f, warmth = -10f)

    @Test
    fun cleansOwnSlidersComeAndGoWithTheLook() {
        val plain = auto.copy(lumaContrast = 0f, localContrast = 0f)
        val clean = plain.copy(lumaContrast = 14f, localContrast = -14f, sharpening = plain.sharpening + 8f)
        val there = LookBase.with(plain, old = plain, new = clean, hasSkin = false)
        assertEquals(14f, there.lumaContrast, 0f)
        assertEquals(-14f, there.localContrast, 0f)
        assertEquals(20f, there.sharpening, 0f)
        val back = LookBase.carry(there, old = clean, new = plain)
        assertEquals(0f, back.lumaContrast, 0f)
        assertEquals(0f, back.localContrast, 0f)
        assertEquals(12f, back.sharpening, 0f)
    }

    @Test
    fun aLookPickIsKeptAsText() {
        val pick = LookPick(LookPick.Kind.FILM, "portra400", 72f)
        assertEquals(pick, LookPick.parse(pick.text))
        for (bad in listOf(null, "", "film", "film:@80", "tape:x@80", "film:x@", "film:x@NaN")) assertNull(bad, LookPick.parse(bad))
        assertEquals(100f, LookPick.parse("lut:gold@500")!!.strength, 0f)
        assertFalse("a LUT look may have a film's id", LookPick(LookPick.Kind.LUT, "portra400").same(pick))
    }

    @Test
    fun theCamerasSettingsComeBackFromThePick() {
        val all = Edition.filmLooks.map { CameraSettings(film = true, filmLookId = it.id) } +
            Edition.looks.map { CameraSettings(film = false, lookId = it.id, strength = 60f) } +
            Edition.monoLooks.flatMap { m ->
                listOf(true, false).map { CameraSettings(film = it, mono = true, monoLookId = m.id, filter = BwFilter.RED, grain = false) }
            }
        for (s in all) {
            val back = CaptureRecipe.parse(CaptureRecipe(CaptureRecipe.Pick.of(s)).toJson().toString())!!.pick.settings()
            assertEquals(s.look.id, s.develop(auto, true, pixel.noise), back.develop(auto, true, pixel.noise))
        }
    }

    @Test
    fun theOwnLookIsTheShotToTheLastDigit() {
        val b = bases(recipe(film))
        val own = b.shotLook!!
        assertNull(b.text(own))
        assertEquals(b.shot, b.base(null))
        assertEquals("the same look worked out", b.shot, b.base(own.text))
    }

    @Test
    fun everyLookAndBackIsTheSameEdit() {
        val b = bases(recipe(film))
        var edited = b.shot
        edited = EditDial.EXPOSURE.set(0.7f, edited, b.shot)
        edited = EditDial.SHADOWS.set(-15f, edited, b.shot)
        edited = EditDial.FILM_GRAIN.set(120f, edited, b.shot)
        edited = edited.copy(temperature = 4100f, rotation = 1)
        val from = EditState(edited)
        for (card in LookCard.ALL.mapNotNull { it.pick }) {
            val there = b.carry(from, b.text(card))
            assertEquals(card.text, 4100f, there.params.temperature, 0f)
            assertEquals(card.text, 1, there.params.rotation)
            val base = b.base(there.look)
            if (abs(base.exposure) < 4f) assertEquals(card.text, base.exposure + 0.7f, there.params.exposure, 1e-4f)
            assertEquals(card.text, 0.1f, there.params.cropLeft, 0f)
            val untouched = b.carry(b.carry(EditState(b.shot), b.text(card)), null)
            assertEquals("untouched, ${card.text}", EditState(b.shot), untouched)
        }
    }

    private fun abs(v: Float) = kotlin.math.abs(v)

    @Test
    fun blackAndWhiteHidesTheSaturationAndGivesItBack() {
        val b = bases(recipe(film))
        val edited = EditDial.SATURATION.set(25f, b.shot, b.shot)
        val mono = b.carry(EditState(edited), LookPick(LookPick.Kind.MONO, Edition.monoLooks[0].id).text)
        assertTrue(LookBase.isGrey(mono.params))
        assertEquals(b.base(mono.look).saturation, mono.params.saturation, 0f)
        assertEquals(edited.saturation, b.carry(mono, null, saturation = 25f).params.saturation, 1e-4f)
    }

    @Test
    fun aFilmsGrainAndGlowGoAlong() {
        val b = bases(recipe(film))
        val other = LookPick(LookPick.Kind.FILM, Edition.filmLooks.first { it.film != null && it.id != "portra400" }.id)
        var p = EditDial.HALATION.set(40f, b.shot, b.shot)
        p = EditDial.FILM_GRAIN.set(b.shot.filmGrain + 40f, p, b.shot)
        val there = b.carry(EditState(p), other.text).params
        assertEquals(b.base(other.text).halation, there.halation, 0f)
        assertEquals(40f, there.filmHalo, 0f)
        // On a look without a film the same turn is on the other grain, half as many units of it.
        val lut = LookPick(LookPick.Kind.LUT, "gold200").takeIf { Edition.look("gold200").lutFile != null } ?: LookPick(LookPick.Kind.LUT, Edition.defaultLookId)
        val onLut = b.carry(EditState(p), lut.text).params
        assertEquals(b.base(lut.text).grain + 20f, onLut.grain, 1.01f)
    }

    @Test
    fun strengthZeroIsStillThatFilm() {
        val b = bases(recipe(film))
        val none = b.shotLook!!.copy(strength = 0f)
        val p = b.base(none.text)
        assertNull(p.film)
        assertEquals("portra400", b.look(none.text)!!.id)
    }

    @Test
    fun autoTakesOffWhatWasSetByHand() {
        // AE lock held the exposure 1.2 EV up, Exposure +2/3, Warmth -10.
        val b = bases(recipe(film, free = auto.copy(exposure = auto.exposure - 1.2f)))
        val lit = b.auto(EditState(EditDial.CONTRAST.set(30f, b.shot, b.shot)))!!.params
        assertEquals(b.shot.exposure - 1.2f - 2f / 3f, lit.exposure, 1e-4f)
        assertEquals(b.shot.contrast, lit.contrast, 0f)
        assertTrue("warmer again", lit.temperature > b.shot.temperature)
        // Nothing by hand: Auto is the shot.
        val plain = bases(recipe(CameraSettings(film = true, filmLookId = "portra400")))
        assertEquals(EditState(plain.shot), plain.auto(EditState(EditDial.BLACKS.set(9f, plain.shot, plain.shot))))
    }

    @Test
    fun aJpegGetsNoEffectTwice() {
        val r = CaptureRecipe(CaptureRecipe.Pick.of(film), baked = setOf(BakedEffect.FILM, BakedEffect.GRAIN, BakedEffect.HALATION))
        val read = CaptureRecipe.parse(r.toJson().toString())!!
        assertEquals(r.baked, read.baked)
        val b = LookBases(defaults, defaults, read, pixel)
        assertNull(b.shotLook)
        assertNull(b.auto(EditState(defaults)))
        val p = b.base(LookPick(LookPick.Kind.FILM, "portra400").text)
        assertEquals("portra400", Edition.filmLook("portra400").id)
        assertNotEquals(null, p.film)
        assertEquals(0f, p.filmGrain, 0f)
        assertEquals(0f, p.halation, 0f)
        assertEquals("none of the camera's denoise for raws", 0f, p.denoise, 0f)
        assertEquals(1f, b.grain(null, small = false).second, 0f)
    }

    @Test
    fun theRecordIsReadAsItWasWritten() {
        val r = CaptureRecipe(
            CaptureRecipe.Pick.of(film),
            RenderContext(1.46e-3f, BlackFix(exact = true, pedestal = 4f, offset = floatArrayOf(0.1f, 0f, -0.2f), clipPlateau = true)),
            undeveloped = CaptureRecipe.Undeveloped(1.3f, -0.4f, 0.9f, true, ManualWhite(3200f, 5f), 812f, 0.02f, 1.7f, FrameAspect.XPAN, 1.5f),
        )
        assertEquals(r, CaptureRecipe.parse(r.toJson().toString()))
        for (bad in listOf(null, "", "{}", "[1]", """{"format":"rawboy-capture","version":2,"pick":{"look":"film:x@1"}}""")) assertNull(bad, CaptureRecipe.parse(bad))
    }

    @Test
    fun anOlderPhotoSaysItsLookInItsDescription() {
        val now = CameraSettings(film = false, lookId = "natural", exposureEv = 1f)
        val r = CaptureRecipe.unrecorded("mode=auto light=none cameraMode=film lut=portra400 frames=8", true, now, RenderContext.DEFAULT)
        assertEquals(LookPick(LookPick.Kind.FILM, "portra400"), r.pick.look)
        assertNull(r.baked)
        val none = CaptureRecipe.unrecorded(null, true, now, RenderContext.DEFAULT)
        assertEquals(LookPick(LookPick.Kind.LUT, "natural"), none.pick.look)
        assertEquals(0f, none.pick.exposureEv, 0f)
        assertEquals(emptySet<BakedEffect>(), CaptureRecipe.unrecorded("holiday", false, now, RenderContext.DEFAULT).baked)
        assertEquals(setOf(BakedEffect.FILM), CaptureRecipe.unrecorded("cameraMode=bw lut=${Edition.monoLooks[0].id}", false, now, RenderContext.DEFAULT).baked)
    }

    @Test
    fun cardsHaveTheirOwnNames() {
        assertEquals("shot", LookCard.ALL.first().id)
        assertEquals(LookCard.ALL.size, LookCard.ALL.map { it.id }.toSet().size)
        assertEquals(4, LookCard.ALL.count { it.starts })
    }
}
