package app.rawboy.camera.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The fixed viewfinder zone (design page 18): controls keep their places whatever the picture's shape. */
class PortraitGeometryTest {
    // A Pixel 9 Pro at density 3 inside the system bars: 1280 x 2610 px; bar 48 dp, stock name 44 dp, shutter rows 148 dp.
    private val w = 1280
    private val h = 2610
    private val bar = 144
    private val name = 132
    private val shutter = 444

    private fun at(aspect: Float) = PortraitGeometry.portrait(w, h, bar, name, shutter, aspect)

    @Test
    fun photoFillsTheZoneUnderTheBar() {
        val g = at(3f / 4f)
        assertFalse(g.compact)
        assertEquals(PixelRect(0, bar, w, 1707), g.zone)
        assertEquals(g.zone, g.picture)
        assertFalse(g.pictureUnderBar)
        assertFalse(g.pictureUnderControls)
    }

    @Test
    fun zoneControlsAndShutterStayForEveryPictureShape() {
        val photo = at(3f / 4f)
        for (aspect in listOf(9f / 16f, 2448f / 3440f, 1f, 3f / 2f, 0f)) {
            val g = at(aspect)
            assertEquals("zone at $aspect", photo.zone, g.zone)
            assertEquals("controls at $aspect", photo.controls, g.controls)
            assertEquals("shutter at $aspect", photo.shutterTop, g.shutterTop)
        }
    }

    @Test
    fun uprightVideoRunsOnUnderTheControls() {
        val g = at(9f / 16f)
        assertEquals(bar, g.picture.top)
        assertEquals(w, g.picture.width)
        assertEquals(2276, g.picture.height)
        assertTrue(g.pictureUnderControls)
        assertFalse(g.pictureUnderBar)
    }

    @Test
    fun widerPictureIsCentredInTheZone() {
        val g = at(1f)
        assertEquals(PixelRect(0, bar + (1707 - w) / 2, w, w), g.picture)
    }

    @Test
    fun stockNameSitsInTheMiddleOfTheGap() {
        val g = at(3f / 4f)
        val gap = g.shutterTop - g.zone.bottom
        assertEquals(name, g.controls.height)
        assertEquals(g.zone.bottom + (gap - name) / 2, g.controls.top)
    }

    @Test
    fun shortScreenLaysTheBarAndControlsOverThePicture() {
        // Pixel 2 at density 2.625: 1080 x 1730 px inside the system bars.
        val g = PortraitGeometry.portrait(1080, 1730, 126, 116, 389, 3f / 4f)
        assertTrue(g.compact)
        assertTrue(g.picture.width >= 1080 * COMPACT_PICTURE_SHARE)
        // The zone is what the bar and the controls leave uncovered; the controls sit right above the shutter rows.
        assertEquals(126, g.zone.top)
        assertEquals(1730 - 389 - 116, g.zone.bottom)
        assertEquals(g.zone.bottom, g.controls.top)
        assertTrue(g.pictureUnderBar)
        assertTrue(g.pictureUnderControls)
        // And it stays put for video too.
        val video = PortraitGeometry.portrait(1080, 1730, 126, 116, 389, 9f / 16f)
        assertEquals(g.zone, video.zone)
        assertEquals(g.controls, video.controls)
    }

    @Test
    fun fitKeepsTheAspect() {
        val r = PortraitGeometry.fit(16f / 9f, PixelRect(100, 0, 1600, 1600))
        assertEquals(PixelRect(100, 350, 1600, 900), r)
    }
}
