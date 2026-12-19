package app.rawboy.camera.capture

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LongExposureStackTest {
    @Test
    fun nativeModesMatchLongExposureMode() {
        // rawboy::LongExposureMode: Average 0, Lighten 1, SigmaClip 2.
        assertEquals(0, LongExposureStack.WATER.nativeMode)
        assertEquals(1, LongExposureStack.TRAILS.nativeMode)
        assertEquals(2, LongExposureStack.REMOVE_PEOPLE.nativeMode)
        assertEquals(2, LongExposureStack.NIGHT.nativeMode)
    }

    @Test
    fun trailsNeverAlignAndATripodTurnsAlignmentOff() {
        assertFalse(LongExposureStack.TRAILS.alignsWhen(tripod = false))
        for (s in LongExposureStack.entries) assertFalse(s.alignsWhen(tripod = true))
        assertTrue(LongExposureStack.WATER.alignsWhen(tripod = false))
        assertTrue(LongExposureStack.REMOVE_PEOPLE.alignsWhen(tripod = false))
    }

    @Test
    fun removePeopleKeepsFramesShortSoPassersByStayDistinct() {
        assertEquals(250_000_000L, LongExposureStack.REMOVE_PEOPLE.maxFrameNs)
        // The others keep the old 0.5 s frame limit.
        assertEquals(500_000_000L, LongExposureStack.WATER.maxFrameNs)
        assertEquals(500_000_000L, LongExposureStack.NIGHT.maxFrameNs)
    }

    @Test
    fun smallPhonesStackTheHeavyChoicesAsTheMean() {
        assertEquals(LongExposureStack.WATER, LongExposureStack.REMOVE_PEOPLE.forMemory(heavyFeatures = false))
        assertEquals(LongExposureStack.WATER, LongExposureStack.NIGHT.forMemory(heavyFeatures = false))
        assertEquals(LongExposureStack.TRAILS, LongExposureStack.TRAILS.forMemory(heavyFeatures = false))
        assertEquals(LongExposureStack.NIGHT, LongExposureStack.NIGHT.forMemory(heavyFeatures = true))
    }

    @Test
    fun theOldLightenSettingCarriesOver() {
        assertEquals(LongExposureStack.TRAILS, LongExposureStack.of(null, lighten = true))
        assertEquals(LongExposureStack.WATER, LongExposureStack.of(null, lighten = false))
        assertEquals(LongExposureStack.NIGHT, LongExposureStack.of("NIGHT", lighten = true))
        assertEquals(LongExposureStack.WATER, LongExposureStack.of("GONE", lighten = false))
    }

    @Test
    fun effectiveFramesAsBefore() {
        // Average: like merging N frames, capped at 8; lighten keeps one frame's noise.
        assertEquals(8f, LongExposureStack.WATER.effectiveFrames(40), 0f)
        assertEquals(3f, LongExposureStack.REMOVE_PEOPLE.effectiveFrames(3), 0f)
        assertEquals(1f, LongExposureStack.TRAILS.effectiveFrames(40), 0f)
    }

    @Test
    fun everyPresetBringsAnOfferedLength() {
        for (stack in LongExposureStack.entries) {
            assertTrue(stack.name, stack.defaultSeconds in app.rawboy.camera.CameraSettings.LONG_EXPOSURES)
        }
        assertTrue(app.rawboy.camera.CameraSettings.DEFAULT_LONG_EXPOSURE in app.rawboy.camera.CameraSettings.LONG_EXPOSURES)
    }
}
