package app.rawboy.camera.capture

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DoubleExposureTest {
    @Test
    fun mixIsTheMeanAndLightenTheMaximum() {
        assertFalse(DoubleExposureBlend.MIX.lighten)
        assertTrue(DoubleExposureBlend.LIGHTEN.lighten)
    }

    @Test
    fun theCapsuleCyclesBothBlends() {
        assertEquals(DoubleExposureBlend.LIGHTEN, DoubleExposureBlend.MIX.next())
        assertEquals(DoubleExposureBlend.MIX, DoubleExposureBlend.LIGHTEN.next())
    }

    @Test
    fun storedNamesComeBackAndUnknownOnesAreMix() {
        for (b in DoubleExposureBlend.entries) assertEquals(b, DoubleExposureBlend.of(b.name))
        assertEquals(DoubleExposureBlend.MIX, DoubleExposureBlend.of(null))
        assertEquals(DoubleExposureBlend.MIX, DoubleExposureBlend.of("SCREEN"))
    }

    @Test
    fun onlyTheMeanLowersNoise() {
        assertEquals(2f, DoubleExposureBlend.MIX.effectiveFrames)
        assertEquals(1f, DoubleExposureBlend.LIGHTEN.effectiveFrames)
    }

    @Test
    fun aSecondShotNeedsTheSameCameraAndRawSize() {
        assertTrue(doubleExposureMatches("0", 4080, 3072, "0", 4080, 3072))
        assertFalse(doubleExposureMatches("0", 4080, 3072, "0/5", 4080, 3072))
        assertFalse(doubleExposureMatches("0", 4080, 3072, "0", 8160, 6144))
    }
}
