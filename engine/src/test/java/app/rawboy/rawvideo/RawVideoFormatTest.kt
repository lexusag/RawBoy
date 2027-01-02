package app.rawboy.rawvideo

import app.rawboy.lens.FrameAspect
import app.rawboy.rawvideo.RawVideoFormat.Framing
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class RawVideoFormatTest {
    @Test
    fun cropsKeepTheBayerPhase() {
        for ((w, h) in listOf(4080 to 3072, 4000 to 3000, 3840 to 2160, 4032 to 2268, 3264 to 2448, 9 to 9)) {
            for (framing in Framing.entries) {
                val c = RawVideoFormat.computeCrop(w, h, framing)
                assertEquals("x even $w x $h $framing", 0, c.x % 2)
                assertEquals("y even $w x $h $framing", 0, c.y % 2)
                assertEquals("width % 4 $w x $h $framing", 0, c.width % 4)
                assertEquals("height even $w x $h $framing", 0, c.height % 2)
                assertTrue(c.x + c.width <= w && c.y + c.height <= h)
            }
        }
    }

    @Test
    fun sixteenByNineUsesTheFullWidthOfAFourByThreeSensor() {
        // Pixel 9 Pro main camera.
        val c = RawVideoFormat.computeCrop(4080, 3072, Framing.HD_16_9)
        assertEquals(RawVideoFormat.CropRect(0, 388, 4080, 2294), c)
        assertEquals(c, RawVideoFormat.computeCrop(4080, 3072, Framing.UHD_16_9))
        assertEquals(RawVideoFormat.CropRect(0, 0, 4080, 3072), RawVideoFormat.computeCrop(4080, 3072, Framing.OPEN_GATE_4_3))
    }

    @Test
    fun aWideSensorIsCutInWidth() {
        val c = RawVideoFormat.computeCrop(4000, 2000, Framing.HD_16_9)
        assertEquals(2000, c.height)
        assertEquals(3556, c.width) // 2000 * 16/9 = 3555.6 -> 3556, a multiple of 4
        assertEquals(222, c.x)
    }

    @Test
    fun outputSizesTurnWithThePhone() {
        assertEquals(1920 to 1080, RawVideoFormat.outputSize(Framing.HD_16_9, 0))
        assertEquals(1080 to 1920, RawVideoFormat.outputSize(Framing.HD_16_9, 90))
        assertEquals(3840 to 2160, RawVideoFormat.outputSize(Framing.UHD_16_9, 180))
        assertEquals(2160 to 3840, RawVideoFormat.outputSize(Framing.UHD_16_9, 270))
        assertEquals(1920 to 1440, RawVideoFormat.outputSize(Framing.OPEN_GATE_4_3, 0))
    }

    @Test
    fun cropFractionsSwapWhenTurned() {
        val c = RawVideoFormat.computeCrop(4080, 3072, Framing.HD_16_9)
        val (fx, fy) = RawVideoFormat.cropFractions(c, 4080, 3072, 0)
        assertEquals(1f, fx, 1e-6f)
        assertEquals(2294f / 3072f, fy, 1e-6f)
        val (tx, ty) = RawVideoFormat.cropFractions(c, 4080, 3072, 90)
        assertEquals(fy, tx, 1e-6f)
        assertEquals(fx, ty, 1e-6f)
    }

    @Test
    fun hdBinsAndUhdDemosaicsInFull() {
        val c = RawVideoFormat.computeCrop(4080, 3072, Framing.HD_16_9)
        assertFalse(RawVideoFormat.needsFullResDemosaic(1920, 1080, c.width, c.height))
        assertTrue(RawVideoFormat.needsFullResDemosaic(3840, 2160, c.width, c.height))
        // The 4:3 open gate at 1920 x 1440 still bins on a 12 MP sensor.
        assertFalse(RawVideoFormat.needsFullResDemosaic(1920, 1440, 4080, 3072))
    }

    @Test
    fun fpsRangesAndSupport() {
        val pixel = listOf(15 to 15, 15 to 30, 24 to 24, 30 to 30, 60 to 60)
        assertEquals(24 to 24, RawVideoFormat.pickFpsRange(pixel, 24))
        assertEquals(30 to 30, RawVideoFormat.pickFpsRange(pixel, 30))
        assertEquals(15 to 30, RawVideoFormat.pickFpsRange(listOf(15 to 30), 24))
        assertNull(RawVideoFormat.pickFpsRange(listOf(15 to 24), 30))
        assertTrue(RawVideoFormat.supportsFps(pixel, 33_333_333L, 30))
        assertFalse(RawVideoFormat.supportsFps(pixel, 41_666_667L, 30))
        assertTrue(RawVideoFormat.supportsFps(pixel, 0L, 24))
    }

    @Test
    fun shutterAnglesAndCaps() {
        assertEquals(33_333_333L, RawVideoFormat.frameDurationNs(30))
        assertEquals(41_666_667L, RawVideoFormat.frameDurationNs(24))
        assertEquals(41_066_667L, RawVideoFormat.maxExposureNs(24))
        assertEquals(20_833_333L, RawVideoFormat.exposureForAngle(180, 24))
        assertEquals(16_666_667L, RawVideoFormat.exposureForAngle(180, 30))
        assertEquals("180° · 1/48", RawVideoFormat.angleHint(20_833_333L, 24))
        assertEquals("90° · 1/96", RawVideoFormat.angleHint(10_416_667L, 24))
        assertEquals("180° · 1/60", RawVideoFormat.angleHint(16_666_667L, 30))
        assertEquals("90° · 1/120", RawVideoFormat.angleHint(8_333_333L, 30))
        assertNull(RawVideoFormat.angleHint(4_000_000L, 24)) // 1/250 at 24 fps is 35°
        assertEquals(RawVideoFormat.maxExposureNs(30), RawVideoFormat.capExposureNs(100_000_000L, 30))
        assertEquals(1_000_000L, RawVideoFormat.capExposureNs(1_000_000L, 30))
        assertEquals("1/250", RawVideoFormat.formatShutter(4_000_000L))
    }

    @Test
    fun bitratesAndEncoderSizes() {
        assertEquals(24_000_000, RawVideoFormat.scaleBitrate(24_000_000, 24))
        assertEquals(30_000_000, RawVideoFormat.scaleBitrate(24_000_000, 30))
        assertEquals(1920 to 1080, RawVideoFormat.encoderSize(1920, 1080))
        assertEquals(4080 to 2296, RawVideoFormat.encoderSize(4083, 2297))
        assertEquals(16 to 16, RawVideoFormat.encoderSize(3, 3))
    }

    @Test fun videoShapeSizesFitInsideTheFrame() {
        assertEquals(1920 to 1080, RawVideoFormat.shapeSize(FrameAspect.SIXTEEN_NINE, false))
        assertEquals(3840 to 2160, RawVideoFormat.shapeSize(FrameAspect.SIXTEEN_NINE, true))
        assertEquals(1440 to 1080, RawVideoFormat.shapeSize(FrameAspect.FULL, false))
        assertEquals(1080 to 1080, RawVideoFormat.shapeSize(FrameAspect.SQUARE, false))
        assertEquals(1344 to 1080, RawVideoFormat.shapeSize(FrameAspect.FOUR_FIVE, false))
        assertEquals(1616 to 1080, RawVideoFormat.shapeSize(FrameAspect.THREE_TWO, false))
        assertEquals(1920 to 800, RawVideoFormat.shapeSize(FrameAspect.CINEMA, false))
        assertEquals(1920 to 704, RawVideoFormat.shapeSize(FrameAspect.XPAN, false))
        for (shape in FrameAspect.entries) for (uhd in listOf(false, true)) {
            val (long, short) = RawVideoFormat.shapeSize(shape, uhd)
            assertEquals(0, long % 8)
            assertEquals(0, short % 8)
        }
    }

    @Test fun aSquareTakeKeepsEveryRow() {
        assertEquals(RawVideoFormat.CropRect(504, 0, 3072, 3072), RawVideoFormat.computeCrop(4080, 3072, 1f))
    }
}
