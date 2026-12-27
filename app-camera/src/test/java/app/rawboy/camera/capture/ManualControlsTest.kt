package app.rawboy.camera.capture

import app.rawboy.color.WhiteBalance
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The manual dial ([DialMath]), the readout and lock chip ([InfoReadout]) and the WB scale ([ManualWhite]). */
class ManualControlsTest {
    @Test
    fun dialClamps() {
        assertEquals(-9f, DialMath.clamp(-20f, -9..9), 0f)
        assertEquals(9f, DialMath.clamp(20f, -9..9), 0f)
        assertEquals(1.4f, DialMath.clamp(1.4f, -9..9), 0f)
    }

    @Test
    fun tickUnderThePointerStandsAtZeroAndHigherValuesLieBeyondIt() {
        assertEquals(0f, DialMath.offset(6, 6f, 22f), 0f)
        assertEquals(22f, DialMath.offset(7, 6f, 22f), 0f)
        assertEquals(-11f, DialMath.offset(6, 6.5f, 22f), 0f)
    }

    @Test
    fun ticksFollowTheFingerAndStopAtTheEnds() {
        val to = DialMath.position(6f, 22f, 22f, 0..30)
        assertEquals(7f, to, 0f)
        assertEquals(-22f, DialMath.offset(6, to, 22f), 0f)
        assertEquals(4.5f, DialMath.position(6f, -33f, 22f, 0..30), 0f)
        assertEquals(0f, DialMath.position(1f, -500f, 22f, 0..30), 0f)
        assertEquals(30f, DialMath.position(29f, 500f, 22f, 0..30), 0f)
    }

    @Test
    fun snapsToTheNearestStep() {
        assertEquals(4, DialMath.snap(4.4f, 0..30))
        assertEquals(5, DialMath.snap(4.6f, 0..30))
        assertEquals(-3, DialMath.snap(-2.6f, -9..9))
        assertEquals(30, DialMath.snap(31f, 0..30))
    }

    @Test
    fun onlyTheTicksWithinReachAreDrawn() {
        assertEquals(5..15, DialMath.visible(10f, 20f, 100f, 0..30))
        assertEquals(0..6, DialMath.visible(1.5f, 20f, 100f, 0..30))
        assertNull(DialMath.visible(100f, 20f, 100f, 0..30))
    }

    @Test
    fun presetsAreThoseTheCameraReachesAndValuesOfTheirScale() {
        val iso = ManualExposure.ISO_STOPS
        val range = ManualExposure.isoIndices(25, 1000)
        val steps = DialMath.presets(DialMath.ISO_PRESETS, range) { v -> iso.indexOf(v).takeIf { it >= 0 } }
        assertEquals(listOf(100, 200, 400, 800), steps.map { iso[it] })
        for (v in DialMath.ISO_PRESETS) assertTrue("ISO $v", v in iso)
        for (d in DialMath.SHUTTER_PRESETS) {
            val ns = Math.round(1e9 / d)
            assertTrue("1/$d", ns in ManualExposure.SHUTTER_STOPS_NS)
        }
        for (k in DialMath.KELVIN_PRESETS) assertEquals(k.toFloat(), ManualWhite.snap(k.toFloat()), 0f)
    }

    @Test
    fun manualPanelTaps() {
        assertEquals(listOf(ManualControl.WB, ManualControl.EV, ManualControl.FRAME), ManualControl.offered(video = true))
        assertEquals(ManualControl.FRAME, ManualControl.offered(video = false).last())
        assertEquals(ManualControl.EV, ManualControl.current(ManualControl.ISO, video = true))
        assertTrue(ManualControl.tapReturnsToAuto(ManualControl.ISO, ManualControl.ISO, video = false))
        assertFalse(ManualControl.tapReturnsToAuto(ManualControl.WB, ManualControl.ISO, video = false))
        assertTrue(ManualControl.tapReturnsToAuto(ManualControl.EV, ManualControl.SHUTTER, video = true))
    }

    @Test
    fun nothingHeldHasNoCrossAndNoChip() {
        val s = InfoReadout()
        assertFalse(s.held)
        assertNull(s.chip)
    }

    @Test
    fun heldValuesGetACrossAndNoChip() {
        for (s in listOf(InfoReadout(aeLocked = true), InfoReadout(manualExposure = true), InfoReadout(whiteBalanceHeld = true))) {
            assertTrue(s.held)
            assertNull("the yellow values say it, no chip", s.chip)
        }
        val ev = InfoReadout(exposureEv = 2f / 3)
        assertTrue(ev.held)
        assertFalse("shutter and ISO stay white", ev.exposureHeld)
    }

    @Test
    fun focusChips() {
        assertEquals(InfoReadout.Chip.AF_LOCK, InfoReadout(focusLocked = true).chip)
        assertEquals(InfoReadout.Chip.AE_AF_LOCK, InfoReadout(focusLocked = true, aeLocked = true).chip)
        assertEquals(InfoReadout.Chip.TRACKING, InfoReadout(focusLocked = true, tracking = true, aeLocked = true).chip)
        // ISO and shutter by hand are not AE LOCK: the chip clears focus alone.
        assertEquals(InfoReadout.Chip.AF_LOCK, InfoReadout(focusLocked = true, manualExposure = true).chip)
    }

    @Test
    fun readoutTexts() {
        assertEquals(
            listOf("1/8000", "1/125", "1/13", "1/4", "0.3\"", "0.5\"", "1\"", "2\""),
            listOf(125_000L, 8_000_000L, 76_923_077L, 250_000_000L, 300_000_000L, 500_000_000L, 1_000_000_000L, 2_000_000_000L)
                .map(InfoReadout::shutterText),
        )
        assertEquals("5200K", InfoReadout.kelvinText(5224f))
        assertEquals("5250K", InfoReadout.kelvinText(5226f))
        assertEquals(
            listOf("0", "+⅓", "+⅔", "+1", "−⅓", "−1⅓", "−1⅔", "+3", "−3"),
            listOf(0, 1, 2, 3, -1, -4, -5, 9, -9).map(InfoReadout::evText),
        )
    }

    @Test
    fun kelvinSnapsToTheScale() {
        assertEquals(5200f, ManualWhite(5249f, 0f).kelvin, 0f)
        assertEquals(ManualWhite.MIN_KELVIN, ManualWhite(100f, 0f).kelvin, 0f)
        assertEquals(ManualWhite.MAX_KELVIN, ManualWhite(50_000f, 0f).kelvin, 0f)
        assertEquals(5000f, ManualWhite.snap(Float.NaN), 0f)
    }

    @Test
    fun theReadoutShowsTheSetKelvin() {
        // The develop's white goes through WhiteBalance's own kelvin, as the readout reads it back.
        for (kelvin in listOf(2000.0, 3200.0, 5200.0, 6500.0, 10_000.0)) {
            for (tint in listOf(-40.0, 0.0, 25.0)) {
                val xy = WhiteBalance.xyFromTempTint(kelvin, tint)
                val back = WhiteBalance.tempTintFromXY(xy[0], xy[1])
                assertEquals("$kelvin K tint $tint", kelvin, back[0], kelvin * 0.005)
                assertEquals("$kelvin K tint $tint", tint, back[1], 1.0)
            }
        }
    }
}
