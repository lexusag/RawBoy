package app.rawboy.camera.edit

import app.rawboy.develop.CropAspect
import app.rawboy.develop.CropMath
import app.rawboy.develop.CropRect
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.crop
import app.rawboy.develop.withCrop
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The rulers of the photo editor (mirrors iOS PhotoEditStoreTests / LookFinishCropTests). */
class EditDialTest {
    private val shot = DevelopParams(
        exposure = 0.43f, contrast = 6f, shadows = 75f, temperature = 5231f, tint = 4f, denoise = 17.3f, sharpening = 15f, saturation = 8f,
    )

    @Test
    fun anUntouchedPhotoReadsZeroAndGoesBackExactly() {
        for (d in EditDial.LIGHT + EditDial.TINT + EditDial.SATURATION + EditDial.LOCAL_CONTRAST + EditDial.WARMTH) {
            assertEquals(d.name, 0f, d.value(shot, shot), 0f)
            assertEquals(d.name, "0", d.text(d.value(shot, shot)))
        }
        for (d in EditDial.entries) {
            val r = d.range(shot)
            val moved = d.set((d.home(shot) + 3 * d.step).coerceIn(r), d.set(r.start, shot, shot), shot)
            assertFalse(d.name, d.isHome(moved, shot))
            assertEquals("${d.name}: home is the shot itself", shot, d.set(d.home(shot), moved, shot))
            assertTrue(d.name, d.isHome(shot, shot))
        }
    }

    @Test
    fun aPhotoShotWithExtremeHalationReadsOnAndGetsItBack() {
        val extreme = shot.copy(extremeHalation = true)
        val d = EditDial.HALATION
        assertEquals(100f, d.value(extreme, extreme), 0f)
        assertTrue(d.isHome(extreme, extreme))
        val off = d.set(0f, extreme, extreme)
        assertFalse(off.extremeHalation)
        assertEquals(0f, off.filmHalo, 0f)
        assertEquals(extreme, d.set(d.home(extreme), off, extreme))
        assertEquals(40f, d.set(40f, extreme, extreme).filmHalo, 0f)
        assertEquals("pasting effects that didn't turn it keeps it", extreme, d.turn(0f, extreme, extreme))
        assertFalse(d.set(100f, shot, shot).extremeHalation)
        // Copied from one photo to another, it is the number that was turned to.
        assertEquals(40f, d.turn(d.turned(d.set(40f, extreme, extreme), extreme), shot, shot).filmHalo, 0f)
        val onExtreme = d.turn(d.turned(d.set(40f, shot, shot), shot), extreme, extreme)
        assertEquals(40f, onExtreme.filmHalo, 0f)
        assertFalse(onExtreme.extremeHalation)
    }

    @Test
    fun valuesStayWithinTheSettingsLimits() {
        assertEquals(100f, EditDial.SHADOWS.set(500f, shot, shot).shadows, 0f)
        assertEquals(-100f, EditDial.SHADOWS.set(-500f, shot, shot).shadows, 0f)
        assertEquals(-175f..25f, EditDial.SHADOWS.range(shot))
        // The last whole step before the limit.
        assertEquals(4.98f, EditDial.EXPOSURE.set(20f, shot, shot).exposure, 1e-5f)
        // A shot whose own white lies outside the scale keeps it in reach.
        val candle = shot.copy(temperature = 1700f)
        assertEquals(1700f..12000f, EditDial.TEMPERATURE.range(candle))
    }

    @Test
    fun textHasARealMinusAndNoSpareDecimals() {
        assertEquals("+0.7", EditDial.EXPOSURE.text(0.7f))
        assertEquals("+0.75", EditDial.EXPOSURE.text(0.75f))
        assertEquals("+0.70", EditDial.EXPOSURE.text(0.7f, turning = true))
        assertEquals("0.00", EditDial.EXPOSURE.text(0f, turning = true))
        assertEquals("\u22121.0", EditDial.EXPOSURE.text(-1f))
        assertEquals("\u221240", EditDial.CONTRAST.text(-40f))
        assertEquals("5230K", EditDial.TEMPERATURE.text(5231f))
        assertEquals("15", EditDial.SHARPENING.text(15f))
        assertEquals("\u2007\u20075", EditDial.SHARPENING.text(5f, turning = true))
        assertEquals("+2.5°", CropDial.STRAIGHTEN.text(2.5f, false))
        assertEquals("\u221212", CropDial.VERTICAL.text(-12f, false))
    }

    @Test
    fun theTicksFollowTheFinger() {
        val r = EditDial.EXPOSURE.range(shot)
        assertEquals(1f, EditDial.EXPOSURE.dragged(0f, EditDial.MAJOR_SPACING, r), 1e-5f)
        assertEquals(-20f, EditDial.CONTRAST.dragged(0f, -EditDial.MAJOR_SPACING, EditDial.CONTRAST.range(shot)), 1e-5f)
        val ticks = EditDial.EXPOSURE.ticks(0f, 100f, r)
        assertEquals(listOf("\u22122", "\u22121", "0", "+1", "+2"), ticks.mapNotNull { it.label })
        assertEquals(0f, ticks.first { it.label == "0" }.x, 0f)
        // Nothing beyond the end of the scale.
        assertEquals("+20", EditDial.SHADOWS.ticks(25f, 200f, EditDial.SHADOWS.range(shot)).last().label)
        // To the right is warmer in number, as every other scale; it stops at the end.
        val k = EditDial.TEMPERATURE.range(shot)
        assertTrue(EditDial.TEMPERATURE.dragged(5000f, 30f, k) > 5000f)
        assertEquals(12000f, EditDial.TEMPERATURE.dragged(9000f, 4000f, k), 0f)
        assertTrue(EditDial.TEMPERATURE.ticks(5000f, 120f, k).any { it.label == "5000K" && it.x == 0f })
    }

    @Test
    fun turningTheNoiseLeavesTheColourNoise() {
        val turned = EditDial.NOISE.set(60f, shot, shot)
        assertEquals(60f, turned.denoise, 0f)
        assertEquals(17.3f, turned.colorDenoise!!, 0f)
        assertEquals(shot, EditDial.NOISE.set(17.3f, turned, shot))
    }

    @Test
    fun aJpegsWarmthIsADistance() {
        val warmer = EditDial.WARMTH.set(20f, shot, shot)
        assertTrue(warmer.temperature > shot.temperature)
        assertEquals(20f, EditDial.WARMTH.value(warmer, shot), 0f)
    }

    @Test
    fun rowsFitThePhoto() {
        val film = shot.copy(film = "portra400")
        val grey = shot.copy(monoFx = true)
        assertTrue(EditDial.SATURATION in EditDial.main(true, shot))
        assertFalse(EditDial.SATURATION in EditDial.main(true, grey))
        assertEquals(listOf(EditDial.FILM_GRAIN, EditDial.BLOOM, EditDial.HALATION), EditDial.effects(film))
        assertEquals(listOf(EditDial.GRAIN, EditDial.BLOOM, EditDial.HALATION), EditDial.effects(shot))
        assertEquals(EditDial.TEMPERATURE, EditDial.SATURATION.on(true, grey))
        assertEquals(EditDial.HALATION, EditDial.HALATION.on(true, shot))
        assertTrue(EditDial.GRAIN.isBaked(setOf(BakedEffect.GRAIN)))
    }

    @Test
    fun cropDialsAndTurns() {
        val p = CropDial.STRAIGHTEN.set(2.34f, shot)
        assertEquals(2.3f, p.straighten, 0f)
        assertEquals(45f, CropDial.STRAIGHTEN.set(80f, shot).straighten, 0f)
        val cut = shot.withCrop(CropRect(0.1f, 0.2f, 0.6f, 0.9f)).copy(perspectiveVertical = 30f)
        val round = cut.turned(1).turned(1).turned(1).turned(1)
        assertEquals(cut.crop.left, round.crop.left, 1e-5f)
        assertEquals(cut.crop.bottom, round.crop.bottom, 1e-5f)
        assertEquals(cut.rotation, round.rotation)
        assertEquals(30f, round.perspectiveVertical, 0f)
        assertEquals(3, cut.turned(-1).rotation)
        assertTrue(cut.sameGeometry(shot.withGeometry(cut)))
        assertFalse(cut.sameGeometry(shot))
    }

    @Test
    fun aShapeIsKnownAgainAfterAnUndo() {
        val square = CropMath.withAspect(CropMath.FULL, 1.0, 4000, 3000)
        assertEquals(false, CropDial.standing(square, CropAspect.SQUARE, 4000, 3000))
        val standing = CropMath.withAspect(CropMath.FULL, CropAspect.R4_3.ratio(4000, 3000, true), 4000, 3000)
        assertEquals(true, CropDial.standing(standing, CropAspect.R4_3, 4000, 3000))
        assertNull(CropDial.standing(standing, CropAspect.R16_9, 4000, 3000))
        assertNull(CropDial.standing(standing, CropAspect.FREE, 4000, 3000))
    }
}
