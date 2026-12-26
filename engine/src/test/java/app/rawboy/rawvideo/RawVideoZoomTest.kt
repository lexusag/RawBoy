package app.rawboy.rawvideo

import app.rawboy.rawvideo.RawVideoZoom.Pass
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RawVideoZoomTest {
    private fun pass(zoom: Float, fullRes: Boolean = false, binned: Boolean = false, sizedFor: Float = zoom) =
        RawVideoZoom.pass(4080, 3072, zoom, fullRes, binned, sizedFor)

    @Test
    fun withoutZoomNothingChanges() {
        assertEquals(Pass(2040, 1536, false), pass(1f))
        assertEquals(Pass(4080, 3072, true), pass(1f, fullRes = true))
        assertEquals(Pass(2040, 1536, false), pass(1f, binned = true))
    }

    @Test
    fun zoomedInThePartShownIsDemosaiced() {
        assertEquals(Pass(2040, 1536, true), pass(2f))
        assertEquals(Pass(1020, 768, true), pass(4f)) // a texel per raw pixel, not more
        assertEquals(Pass(2040, 1536, true), pass(2f, fullRes = true))
        assertFalse(pass(1.1f).demosaic)
    }

    @Test
    fun aHotPhoneIsNotAskedForMore() {
        // Binned below 2x, as without zoom: no demosaic of half the frame.
        assertEquals(Pass(2720 / 2, 2048 / 2, false), pass(1.5f, binned = true))
        assertTrue(pass(2.5f, binned = true).demosaic)
        for (binned in listOf(false, true)) for (fullRes in listOf(false, true)) {
            val rest = pass(1f, fullRes, binned)
            for (i in 10..150) {
                val p = pass(i / 10f, fullRes, binned)
                assertTrue("zoom ${i / 10f}", p.width <= rest.width && p.height <= rest.height)
                assertTrue("zoom ${i / 10f}", p.width >= 512) // the whole-image copies are made from it
            }
        }
    }

    @Test
    fun aPinchKeepsTheSizeUntilItRests() {
        val settled = RawVideoZoom.Settled()
        assertEquals(2f, settled.frame(2f), 0f) // the first frame at once
        for (i in 1..30) assertEquals(2f, settled.frame(2f + i * 0.05f), 0f)
        repeat(RawVideoZoom.FRAMES - 1) { assertEquals(2f, settled.frame(3.5f), 0f) }
        assertEquals(3.5f, settled.frame(3.5f), 0f)
        // Meanwhile the size is the old zoom's, the picture the new one's.
        assertEquals(Pass(2040, 1536, true), pass(3f, sizedFor = 2f))
    }
}
