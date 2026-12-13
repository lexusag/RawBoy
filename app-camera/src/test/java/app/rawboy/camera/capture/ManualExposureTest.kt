package app.rawboy.camera.capture

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** ISO and shutter by hand ([ManualExposure], port of iOS `ManualExposureTests`/`ManualCarryTests`). */
class ManualExposureTest {
    /** AE's metered exposure of the tests: 1/100 s at ISO 200. */
    private val metered = ExposureProgram.Exposure(10_000_000L, 200)

    private fun takeOver(shown: ExposureProgram.Exposure = metered, autoEv: Float = 0.5f, exposureEv: Float = 0f) =
        ManualExposure.takeOver(shown, metered.gain, autoEv, exposureEv, 50..6400, 10_000L..1_000_000_000L)!!

    @Test
    fun takingOverKeepsThePicture() {
        val m = takeOver()
        assertEquals(0f, m.capturedEv, 0.001f)
        assertEquals(0.5f, m.developEv, 0.001f)
        // With Exposure +1.5: the shown values are the program's, and what the raw doesn't carry stays in the develop.
        val brighter = takeOver(ExposureProgram.Exposure(20_000_000L, 200), exposureEv = 1.5f)
        assertEquals(1f, brighter.capturedEv, 0.001f)
        assertEquals(0.5f + 1.5f, brighter.capturedEv + brighter.developEv, 0.001f)
    }

    @Test
    fun settingOneFreezesTheOther() {
        var m = takeOver().withIso(800)
        assertEquals(metered.exposureNs, m.exposureNs)
        assertEquals(800, m.iso)
        m = m.withShutter(2_000_000L)
        assertEquals(800, m.iso)
        assertEquals(2_000_000L, m.exposureNs)
    }

    @Test
    fun aDarkFrameStaysDark() {
        val m = takeOver().withShutter(metered.exposureNs / 4)
        assertEquals(-2f, m.capturedEv, 0.001f)
        // The develop holds the takeover's exposure: the raw's 2 EV less light shows, it isn't metered back.
        assertEquals(0.5f, m.developEv, 0.001f)
    }

    @Test
    fun valuesStayWithinTheSensor() {
        var m = takeOver().withIso(100_000)
        assertEquals(6400, m.iso)
        m = m.withIso(1)
        assertEquals(50, m.iso)
        m = m.withShutter(1L)
        assertEquals(10_000L, m.exposureNs)
        m = m.withShutter(Long.MAX_VALUE)
        assertEquals(1_000_000_000L, m.exposureNs)
    }

    @Test
    fun nothingToTakeOverBeforeTheCameraMeters() {
        assertNull(ManualExposure.takeOver(metered, 0.0, 0f, 0f, 50..6400, 10_000L..1_000_000_000L))
        assertNull(ManualExposure.takeOver(metered, metered.gain, 0f, 0f, 0..0, 0L..0L))
    }

    @Test
    fun scalesAreThirdStopsAndCoverTheRange() {
        assertEquals(100, ManualExposure.ISO_STOPS[ManualExposure.ISO_100_STOP])
        assertEquals(200, ManualExposure.ISO_STOPS[9])
        assertEquals(33_333_333L, ManualExposure.SHUTTER_STOPS_NS[24])
        assertEquals(1_000_000_000L, ManualExposure.SHUTTER_STOPS_NS[ManualExposure.ONE_SECOND_STOP])
        assertEquals(ManualExposure.SHUTTER_STOPS_NS.sorted(), ManualExposure.SHUTTER_STOPS_NS.toList())
        // ISO 54...12000: from 50 (clamped to 54) to 12800 (clamped to 12000).
        val iso = ManualExposure.isoIndices(54, 12_000)
        assertEquals(50, ManualExposure.ISO_STOPS[iso.first])
        assertEquals(12_800, ManualExposure.ISO_STOPS[iso.last])
        assertEquals(ManualExposure.ISO_100_STOP, ManualExposure.nearestIsoStop(104))
        assertEquals(24, ManualExposure.nearestShutterStop(33_000_000L))
    }

    @Test
    fun valuesInRangeCarryAsTheyAre() {
        val m = ManualExposure.takeOver(ExposureProgram.Exposure(8_000_000L, 400), 4.0, 0.5f, 0f, 32..12_800, 20_000L..1_000_000_000L)!!
        val moved = m.moved(50..3200, 100_000L..500_000_000L)!!
        assertEquals(400, moved.iso)
        assertEquals(8_000_000L, moved.exposureNs)
        assertFalse(moved.isClamped)
        assertEquals(m.developEv, moved.developEv, 0f)
    }

    @Test
    fun outOfRangeClampsAndComesBack() {
        val m = ManualExposure.takeOver(ExposureProgram.Exposure(1_000_000_000L, 6400), 4.0, 0.5f, 0f, 32..12_800, 20_000L..1_000_000_000L)!!
        val moved = m.moved(50..3200, 100_000L..500_000_000L)!!
        assertEquals(3200, moved.iso)
        assertEquals(500_000_000L, moved.exposureNs)
        assertTrue(moved.isClamped)
        val back = moved.moved(32..12_800, 20_000L..1_000_000_000L)!!
        assertEquals(6400, back.iso)
        assertEquals(1_000_000_000L, back.exposureNs)
        assertFalse(back.isClamped)
        // A change on the narrow lens is the new wanted value; the shutter, untouched, stays the wanted one.
        val back2 = moved.withIso(800).moved(32..12_800, 20_000L..1_000_000_000L)!!
        assertEquals(800, back2.iso)
        assertEquals(1_000_000_000L, back2.exposureNs)
        assertNull(m.moved(0..0, 0L..0L))
    }

    @Test
    fun aLongShutterPreviewsShorterWithTheSameLight() {
        val manual = ExposureProgram.Exposure(500_000_000L, 100)
        val p = ManualExposure.preview(manual, 50, 6400, 66_666_667L)
        assertEquals(66_666_667L, p.exposureNs)
        assertEquals(750, p.iso)
        assertEquals(1f, ManualExposure.previewShortfall(manual, p), 0.01f)
        // Past the highest ISO the rest is digital.
        val dark = ManualExposure.preview(ExposureProgram.Exposure(1_000_000_000L, 3200), 50, 6400, 66_666_667L)
        assertEquals(6400, dark.iso)
        assertEquals(7.5f, ManualExposure.previewShortfall(ExposureProgram.Exposure(1_000_000_000L, 3200), dark), 0.01f)
        // A short one streams as it is.
        val short = ExposureProgram.Exposure(4_000_000L, 200)
        assertEquals(short, ManualExposure.preview(short, 50, 6400, 66_666_667L))
    }
}
