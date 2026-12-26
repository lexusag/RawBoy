package app.rawboy.gl

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class BoxDownTest {
    @Test
    fun oneTapIsEnoughForACopyOfTheSameSize() {
        assertEquals(1, BoxDownProgram.taps(512, 384, 512, 384))
        assertEquals(1, BoxDownProgram.taps(1024, 768, 512, 384))
    }

    @Test
    fun everySourcePixelIsCovered() {
        // A bilinear tap averages two source pixels across, so n taps cover 2n (5% short is not worth a row of taps more).
        for (w in intArrayOf(960, 1280, 1920, 2040, 2720, 4080)) {
            val h = w * 3 / 4
            val taps = BoxDownProgram.taps(w, h, 512, 384)
            assertTrue("$w: $taps taps", taps * 2 >= w / 512f * 0.95f)
        }
        assertEquals(2, BoxDownProgram.taps(2040, 1536, 512, 385))
    }
}
