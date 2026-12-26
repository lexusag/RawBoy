package app.rawboy.camera.capture

import app.rawboy.develop.DevelopParams
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class VideoPolicyTest {
    @Test
    fun hlgInverseOetfMatchesBt2100AndIosParity() {
        assertEquals(0.0, VideoTransferMath.hlgInverseOetf(0.0), 1e-9)
        assertEquals(1.0 / 12.0, VideoTransferMath.hlgInverseOetf(0.5), 1e-6)
        assertEquals(0.26496256, VideoTransferMath.hlgInverseOetf(0.75), 1e-5)
        assertEquals(1.0, VideoTransferMath.hlgInverseOetf(1.0), 1e-5)
        // HLG diffuse white (E=0.75) maps to 1.0 after RawBoy's +0.7 EV base lift (~2.323242, matching iOS).
        assertEquals(2.323242f, VideoTransferMath.HLG_RAW_SCALE, 1e-4f)
    }

    @Test
    fun developPolicyMatchesPhotoExposureAndToneWithoutPumping() {
        val asShot = DevelopParams(temperature = 5200f, tint = 4f)

        val hlgLut = VideoDevelopPolicy.baseParams(
            tier = VideoTier.HLG10,
            asShot = asShot,
            isFilmLook = false,
            appliedHardwareBiasEv = 1.0f,
        )
        assertEquals(5200f, hlgLut.temperature, 0f)
        assertEquals(4f, hlgLut.tint, 0f)
        assertEquals(-1.0f + VideoDevelopPolicy.HLG_EXPOSURE_OFFSET_EV, hlgLut.exposure, 1e-6f)
        assertEquals(VideoDevelopPolicy.AGX_BASE_CONTRAST, hlgLut.contrast, 0f)
        assertEquals(VideoDevelopPolicy.AGX_BASE_SATURATION, hlgLut.saturation, 0f)
        assertEquals(VideoDevelopPolicy.BASE_GRAIN, hlgLut.grain, 0f)
        assertEquals(0f, hlgLut.denoise, 0f)
        assertEquals(0f, hlgLut.colorDenoise ?: 0f, 0f)

        // HLG10 Film: fixed grey-placement offset, no extra contrast/saturation on top of the HLG10 ISP curve.
        val hlgFilm = VideoDevelopPolicy.baseParams(
            tier = VideoTier.HLG10,
            asShot = asShot,
            isFilmLook = true,
            appliedHardwareBiasEv = -0.33f,
        )
        assertEquals(0f, hlgFilm.contrast, 0f)
        assertEquals(0f, hlgFilm.saturation, 0f)
        assertEquals(0.33f + VideoDevelopPolicy.HLG_EXPOSURE_OFFSET_EV, hlgFilm.exposure, 1e-6f)

        // Android SDR uses SRGB_CURVE scene-linear preview like photo mode (not displaySource), so both LUT and Film
        // keep the fixed base contrast/saturation and 0 exposure offset.
        val sdrLut = VideoDevelopPolicy.baseParams(
            tier = VideoTier.SDR,
            asShot = asShot,
            isFilmLook = false,
            appliedHardwareBiasEv = 0f,
        )
        assertEquals(0f, sdrLut.exposure, 1e-6f)
        assertEquals(VideoDevelopPolicy.AGX_BASE_CONTRAST, sdrLut.contrast, 0f)
        assertEquals(VideoDevelopPolicy.AGX_BASE_SATURATION, sdrLut.saturation, 0f)

        val sdrFilm = VideoDevelopPolicy.baseParams(
            tier = VideoTier.SDR,
            asShot = asShot,
            isFilmLook = true,
            appliedHardwareBiasEv = 0.67f,
        )
        assertEquals(-0.67f, sdrFilm.exposure, 1e-6f)
        assertEquals(VideoDevelopPolicy.AGX_BASE_CONTRAST, sdrFilm.contrast, 0f)
        assertEquals(VideoDevelopPolicy.AGX_BASE_SATURATION, sdrFilm.saturation, 0f)
    }

    @Test
    fun thermalLadderStepsDownSmoothlyAndStopsBeforeFailure() {
        val ok = ThermalLadder.evaluate(
            thermalStatus = ThermalLadder.STATUS_LIGHT,
            headroom10s = 0.45f,
            batteryPct = 80,
            charging = false,
            freeBytes = 10L * 1024 * 1024 * 1024,
        )
        assertEquals(1, ok.screenStride)
        assertFalse(ok.dimScreen)
        assertNull(ok.warning)
        assertNull(ok.stopReason)

        val moderate = ThermalLadder.evaluate(
            thermalStatus = ThermalLadder.STATUS_MODERATE,
            headroom10s = 0.70f,
            batteryPct = 60,
            charging = false,
            freeBytes = 5L * 1024 * 1024 * 1024,
        )
        assertEquals(2, moderate.screenStride)
        assertTrue(moderate.dimScreen)
        assertNull(moderate.warning)
        assertNull(moderate.stopReason)

        val severeByHeadroom = ThermalLadder.evaluate(
            thermalStatus = ThermalLadder.STATUS_MODERATE,
            headroom10s = 0.96f,
            batteryPct = 50,
            charging = false,
            freeBytes = 5L * 1024 * 1024 * 1024,
        )
        assertEquals(3, severeByHeadroom.screenStride)
        assertTrue(severeByHeadroom.dimScreen)
        assertEquals("Phone is hot", severeByHeadroom.warning)
        assertNull(severeByHeadroom.stopReason)

        val critical = ThermalLadder.evaluate(
            thermalStatus = ThermalLadder.STATUS_CRITICAL,
            headroom10s = Float.NaN,
            batteryPct = 50,
            charging = false,
            freeBytes = 5L * 1024 * 1024 * 1024,
        )
        assertNotNull(critical.stopReason)
        assertTrue(critical.stopReason!!.contains("hot"))

        // A forecast past critical while the phone itself only says MODERATE warns but keeps recording.
        val hotForecast = ThermalLadder.evaluate(
            thermalStatus = ThermalLadder.STATUS_MODERATE,
            headroom10s = 1.2f,
            batteryPct = 50,
            charging = false,
            freeBytes = 5L * 1024 * 1024 * 1024,
        )
        assertEquals("Phone is hot", hotForecast.warning)
        assertNull(hotForecast.stopReason)

        val lowBatteryUnplugged = ThermalLadder.evaluate(
            thermalStatus = ThermalLadder.STATUS_NONE,
            headroom10s = 0.2f,
            batteryPct = 4,
            charging = false,
            freeBytes = 5L * 1024 * 1024 * 1024,
        )
        assertEquals("Low battery: recording stopped", lowBatteryUnplugged.stopReason)

        // Charging at 4% battery does NOT force a stop.
        val lowBatteryCharging = ThermalLadder.evaluate(
            thermalStatus = ThermalLadder.STATUS_NONE,
            headroom10s = 0.2f,
            batteryPct = 4,
            charging = true,
            freeBytes = 5L * 1024 * 1024 * 1024,
        )
        assertNull(lowBatteryCharging.stopReason)

        val lowStorage = ThermalLadder.evaluate(
            thermalStatus = ThermalLadder.STATUS_NONE,
            headroom10s = 0.2f,
            batteryPct = 80,
            charging = false,
            freeBytes = 200L * 1024 * 1024,
        )
        assertEquals("Storage full: recording stopped", lowStorage.stopReason)
    }

    @Test
    fun videoExposureClampsAndCancelsHardwareBiasWithoutDigitalJump() {
        assertEquals(0f, VideoExposure.clamp(0.01f), 0f)
        assertEquals(0f, VideoExposure.clamp(-0.015f), 0f)
        assertEquals(0f, VideoExposure.clamp(Float.NaN), 0f)
        assertEquals(0.42f, VideoExposure.clamp(0.42f), 1e-6f)
        assertEquals(3f, VideoExposure.clamp(5f), 0f)
        assertEquals(-3f, VideoExposure.clamp(-4f), 0f)

        // Within hardware AE range (-2..+2 EV), appliedBias == exposureEv so digital residual (exposureEv - appliedBias) is 0.
        val inside = VideoExposure.appliedBiasEv(
            exposureEv = 0.73f,
            flatRaiseEv = 0f,
            hwMinEv = -2f,
            hwMaxEv = 2f,
            aeLocked = false,
            lockedBiasEv = 0f,
        )
        assertEquals(0.73f, inside, 1e-6f)
        assertEquals(0f, 0.73f - inside, 1e-6f)

        // Past hardware AE range (+2.6 EV on a ±2 EV lens), only +0.6 EV stays digital.
        val pastMax = VideoExposure.appliedBiasEv(
            exposureEv = 2.6f,
            flatRaiseEv = 0f,
            hwMinEv = -2f,
            hwMaxEv = 2f,
            aeLocked = false,
            lockedBiasEv = 0f,
        )
        assertEquals(2.0f, pastMax, 1e-6f)
        assertEquals(0.6f, 2.6f - pastMax, 1e-6f)

        // 8-bit Flat video (+1.0 EV raise) uses remaining hardware headroom (+1.0 EV) before spilling to digital.
        val flatPastMax = VideoExposure.appliedBiasEv(
            exposureEv = 1.5f,
            flatRaiseEv = 1.0f,
            hwMinEv = -2f,
            hwMaxEv = 2f,
            aeLocked = false,
            lockedBiasEv = 0f,
        )
        assertEquals(1.0f, flatPastMax, 1e-6f)
        assertEquals(0.5f, 1.5f - flatPastMax, 1e-6f)

        // While AE is locked, appliedBias stays at lockedBiasEv so dragging smoothly adjusts exposure digitally.
        val locked = VideoExposure.appliedBiasEv(
            exposureEv = 1.2f,
            flatRaiseEv = 0f,
            hwMinEv = -2f,
            hwMaxEv = 2f,
            aeLocked = true,
            lockedBiasEv = 0.5f,
        )
        assertEquals(0.5f, locked, 1e-6f)

        // Graded RAW video: compensation-free base EV avoids double-applying hardware AE + digital EV mid-take.
        val autoLift = 0.8f
        val startCaptureEv = 0.5f
        val autoExposureAtStart = autoLift - startCaptureEv
        val takeBase = VideoExposure.gradedRawTakeBaseEv(autoExposureAtStart, startCaptureEv)
        assertEquals(autoLift, takeBase, 1e-6f)
        // Moving exposureEv to +1.4 EV mid-take (within ±2 EV hw range) keeps shader exposure equal to autoLift.
        val midTakeExposureEv = 1.4f
        val midTakeApplied = VideoExposure.appliedBiasEv(midTakeExposureEv, 0f, -2f, 2f, false, 0f)
        assertEquals(autoLift, (takeBase - midTakeApplied) + midTakeExposureEv, 1e-6f)

        // Formatting
        assertEquals("0.0 EV", VideoExposure.formatEv(0f))
        assertEquals("0.0 EV", VideoExposure.formatEv(-0.02f))
        assertEquals("+0.5 EV", VideoExposure.formatEv(0.5f))
        assertEquals("-1.2 EV", VideoExposure.formatEv(-1.24f))
        assertEquals("0", VideoExposure.formatEvShort(0.02f))
        assertEquals("+0.5", VideoExposure.formatEvShort(0.5f))
        assertEquals("−1.2", VideoExposure.formatEvShort(-1.24f))
    }

    /** What the picture gains over the scene as AE meters it: the camera's part and our own. */
    private fun shown(exposureEv: Float, deliveredByAe: (Float) -> Float, digitalLift: Boolean, locked: Float? = null): Float {
        val requested = VideoExposure.requestedBiasEv(exposureEv, 0f, locked != null, locked ?: 0f, digitalLift)
        val applied = VideoExposure.appliedBiasEv(exposureEv, 0f, -4f, 4f, locked != null, locked ?: 0f, digitalLift)
        return deliveredByAe(requested) + (exposureEv - applied)
    }

    @Test
    fun rawVideoExposureWorksWhereTheCameraIgnoresABrighterCompensation() {
        // The Pixel's AE in low light: all of a darker compensation, nothing of a brighter one.
        val lowLight = { ev: Float -> minOf(ev, 0f) }
        for (ev in listOf(-3f, -1.3f, 0f, 0.5f, 2.33f, 3f)) {
            assertEquals("at $ev EV", ev, shown(ev, lowLight, digitalLift = true), 1e-6f)
            assertEquals("bright light, $ev EV", ev, shown(ev, { it }, digitalLift = true), 1e-6f)
        }
        assertEquals("what it did before", 0f, shown(3f, lowLight, digitalLift = false), 1e-6f)
        // The ISP's video still leaves a brighter Exposure to the camera.
        assertEquals(1.4f, VideoExposure.requestedBiasEv(1.4f, 0f, false, 0f, digitalLift = false), 1e-6f)
        assertEquals(2.4f, VideoExposure.requestedBiasEv(1.4f, 1f, false, 0f, digitalLift = false), 1e-6f)
    }

    @Test
    fun lockedExposureMovesOnlyOurOwnGain() {
        for (digitalLift in listOf(true, false)) for (locked in listOf(-1f, 0f)) for (ev in listOf(-2f, 0f, 1.5f)) {
            // Whether or not the camera answers a compensation while it is locked, it is asked for the one it had.
            assertEquals(locked, VideoExposure.requestedBiasEv(ev, 0f, true, locked, digitalLift), 1e-6f)
            assertEquals(ev, shown(ev, { it }, digitalLift, locked), 1e-6f)
        }
    }

    @Test
    fun aTakesOwnGainEasesToExposure() {
        var ev = 0f
        val steps = ArrayList<Float>()
        while (ev != 2f && steps.size < 100) {
            val next = VideoExposure.ease(ev, 2f, 0.033f)
            steps += next - ev
            ev = next
        }
        assertEquals(2f, ev, 0f)
        assertTrue("never a jump: ${steps.max()}", steps.max() < 0.2f)
        assertTrue("there within half a second: ${steps.size} steps", steps.size <= 15)
        assertEquals(-1f, VideoExposure.ease(-1.01f, -1f, 0.1f), 0f)
    }
}
