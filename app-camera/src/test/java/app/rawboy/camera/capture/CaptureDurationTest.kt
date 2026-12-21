package app.rawboy.camera.capture

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class CaptureDurationTest {
    @Test
    fun toneForOneFourAndEightFrames() {
        assertEquals(CaptureDuration.BadgeTone.WHITE, CaptureDuration.toneFor(1))
        assertEquals(CaptureDuration.BadgeTone.AMBER, CaptureDuration.toneFor(4))
        assertEquals(CaptureDuration.BadgeTone.AMBER, CaptureDuration.toneFor(8))
    }

    @Test
    fun totalSecondsMultipliesFramesByShutterSpeed() {
        val shutter15 = 1_000_000_000L / 15
        assertEquals(8.0 / 15.0, CaptureDuration.totalSeconds(8, shutter15), 1e-4)
        assertEquals(4.0 / 15.0, CaptureDuration.totalSeconds(4, shutter15), 1e-4)
        assertEquals(1.0 / 15.0, CaptureDuration.totalSeconds(1, shutter15), 1e-4)
        assertEquals(0.0, CaptureDuration.totalSeconds(0, shutter15), 0.0)
        assertEquals(0.0, CaptureDuration.totalSeconds(4, 0L), 0.0)
    }

    @Test
    fun formatValueCoversFastModerateAndLongCaptures() {
        // 1 frame at 1/1000 s = 0.001 s -> floored at 0.01
        assertEquals("0.01", CaptureDuration.formatValue(1, 1_000_000L))
        // 1 frame at 1/30 s = 0.033 s -> 0.03
        assertEquals("0.03", CaptureDuration.formatValue(1, 1_000_000_000L / 30))
        // 4 frames at 1/60 s = 0.067 s -> 0.07
        assertEquals("0.07", CaptureDuration.formatValue(4, 1_000_000_000L / 60))
        // 4 frames at 1/30 s = 0.133 s -> 0.1
        assertEquals("0.1", CaptureDuration.formatValue(4, 1_000_000_000L / 30))
        // 4 frames at 1/15 s = 0.267 s -> 0.3
        assertEquals("0.3", CaptureDuration.formatValue(4, 1_000_000_000L / 15))
        // 8 frames at 1/15 s = 0.533 s -> 0.5
        assertEquals("0.5", CaptureDuration.formatValue(8, 1_000_000_000L / 15))
        // 8 frames at 1/4 s = 2.0 s -> 2 (drops .0)
        assertEquals("2", CaptureDuration.formatValue(8, 250_000_000L))
        // 4 frames at 1/3 s = 1.333 s -> 1.3
        assertEquals("1.3", CaptureDuration.formatValue(4, 1_000_000_000L / 3))
        // 8 frames at 1.5 s = 12 s -> 12
        assertEquals("12", CaptureDuration.formatValue(8, 1_500_000_000L))
    }

    @Test
    fun formatBoundaryTransitionsAvoidTrailingZeros() {
        assertEquals("0.09", CaptureDuration.formatSecondsValue(0.094))
        assertEquals("0.1", CaptureDuration.formatSecondsValue(0.095))
        assertEquals("0.9", CaptureDuration.formatSecondsValue(0.94))
        assertEquals("1", CaptureDuration.formatSecondsValue(0.96))
        assertEquals("9.9", CaptureDuration.formatSecondsValue(9.94))
        assertEquals("10", CaptureDuration.formatSecondsValue(9.96))
    }

    @Test
    fun unknownExposureReturnsNull() {
        assertNull(CaptureDuration.formatValue(1, null))
        assertNull(CaptureDuration.formatValue(8, 0L))
        assertNull(CaptureDuration.formatValue(0, 10_000_000L))
        assertNull(CaptureDuration.remainingValue(2, 8, null))
    }

    @Test
    fun remainingValueCountsDownAsFramesArrive() {
        val shutter10 = 100_000_000L // 0.1 s per frame
        assertEquals("0.8", CaptureDuration.remainingValue(captured = 0, total = 8, exposureNs = shutter10))
        assertEquals("0.5", CaptureDuration.remainingValue(captured = 3, total = 8, exposureNs = shutter10))
        assertEquals("0.1", CaptureDuration.remainingValue(captured = 7, total = 8, exposureNs = shutter10))
        assertEquals("0.1", CaptureDuration.remainingValue(captured = 8, total = 8, exposureNs = shutter10))
    }
}
