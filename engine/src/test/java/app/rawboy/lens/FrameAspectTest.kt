package app.rawboy.lens

import org.junit.Assert.assertEquals
import org.junit.Test

class FrameAspectTest {
    private fun assertEdges(e: ZoomPolicy.CropEdges, l: Float, t: Float, r: Float, b: Float) {
        assertEquals(l, e.left, 1e-5f)
        assertEquals(t, e.top, 1e-5f)
        assertEquals(r, e.right, 1e-5f)
        assertEquals(b, e.bottom, 1e-5f)
    }

    @Test fun fullKeepsTheFrameOrTheZoom() {
        assertEdges(FrameAspect.cropEdges(FrameAspect.FULL, 4000, 3000), 0f, 0f, 1f, 1f)
        assertEdges(FrameAspect.cropEdges(FrameAspect.FULL, 4000, 3000, 2f), 0.25f, 0.25f, 0.75f, 0.75f)
    }

    @Test fun squareCutsTheLongSide() {
        // Landscape 4:3: keep 3/4 of the width.
        assertEdges(FrameAspect.cropEdges(FrameAspect.SQUARE, 4000, 3000), 0.125f, 0f, 0.875f, 1f)
        // Portrait 3:4: keep 3/4 of the height.
        assertEdges(FrameAspect.cropEdges(FrameAspect.SQUARE, 3000, 4000), 0f, 0.125f, 1f, 0.875f)
    }

    @Test fun wideRatiosCutTheShortSideAndKeepOrientation() {
        // 16:9 on landscape 4:3: height kept (4/3) / (16/9) = 0.75.
        assertEdges(FrameAspect.cropEdges(FrameAspect.SIXTEEN_NINE, 4000, 3000), 0f, 0.125f, 1f, 0.875f)
        // Held upright it is 9:16: width kept 0.75.
        assertEdges(FrameAspect.cropEdges(FrameAspect.SIXTEEN_NINE, 3000, 4000), 0.125f, 0f, 0.875f, 1f)
    }

    @Test fun fourFiveOnAPortraitFrame() {
        // 3:4 portrait to 4:5: 0.75 -> 0.8 is wider, so the height is cut to 0.75 / 0.8.
        val e = FrameAspect.cropEdges(FrameAspect.FOUR_FIVE, 3000, 4000)
        assertEdges(e, 0f, (1f - 0.9375f) / 2f, 1f, 1f - (1f - 0.9375f) / 2f)
        // The result is 4:5.
        assertEquals(0.8f, (e.right - e.left) * 3000 / ((e.bottom - e.top) * 4000), 1e-4f)
    }

    @Test fun combinesWithDigitalZoom() {
        val e = FrameAspect.cropEdges(FrameAspect.SQUARE, 4000, 3000, 2f)
        assertEdges(e, 0.3125f, 0.25f, 0.6875f, 0.75f)
        assertEquals(1f, (e.right - e.left) * 4000 / ((e.bottom - e.top) * 3000), 1e-4f)
    }

    @Test fun shownFollowsTheFrame() {
        assertEquals(16f / 9f, FrameAspect.shown(FrameAspect.SIXTEEN_NINE, 4f / 3f), 1e-6f)
        assertEquals(9f / 16f, FrameAspect.shown(FrameAspect.SIXTEEN_NINE, 3f / 4f), 1e-6f)
        assertEquals(0.75f, FrameAspect.shown(FrameAspect.FULL, 0.75f), 1e-6f)
    }

    @Test fun idsRoundTrip() {
        FrameAspect.entries.forEach { assertEquals(it, FrameAspect.byId(it.id)) }
        assertEquals(FrameAspect.FULL, FrameAspect.byId("nonsense"))
        assertEquals(FrameAspect.FULL, FrameAspect.byId(null))
    }

    /** The viewfinder's shade and grid show the very rectangle the photo is cut to, upright and turned. */
    @Test
    fun shownRectIsTheCrop() {
        for (shape in FrameAspect.entries) {
            for ((w, h) in listOf(3000 to 4000, 4000 to 3000)) {
                val r = FrameAspect.shownRect(shape, w.toFloat(), h.toFloat())
                val c = FrameAspect.cropEdges(shape, w, h)
                assertEquals(shape.id, c.left, r.x / w, 1e-4f)
                assertEquals(shape.id, c.top, r.y / h, 1e-4f)
                assertEquals(shape.id, c.right, (r.x + r.width) / w, 1e-4f)
                assertEquals(shape.id, c.bottom, (r.y + r.height) / h, 1e-4f)
            }
        }
        assertEquals(FrameAspect.entries.toSet(), FrameAspect.PANEL_ORDER.toSet())
    }
}
