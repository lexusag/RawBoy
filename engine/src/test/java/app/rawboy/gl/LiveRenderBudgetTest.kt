package app.rawboy.gl

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class LiveRenderBudgetTest {
    private val w = 1080
    private val h = 1920 // ~2.07 MP

    @Test
    fun fastGpuNeverScalesDown() {
        val b = LiveRenderBudget()
        var t = 1000L
        repeat(10) {
            val scale = b.scaleForFrame(t, w, h, settle = false)
            assertEquals(1f, scale, 0f)
            b.recordFrameMs(8.0, w, h, scale, wasStreaming = b.streaming, hadUpload = false)
            t += 16L
        }
        assertEquals(Double.POSITIVE_INFINITY, b.pixelBudget, 0.0)
    }

    @Test
    fun slowGpuStepsDownDuringDragAndSnapsBackOnSettle() {
        val b = LiveRenderBudget()
        // First draw starts the drag; slow GPU triggers budget reduction.
        val s0 = b.scaleForFrame(1000L, w, h, settle = false)
        assertEquals(1f, s0, 0f)
        b.recordFrameMs(42.0, w, h, s0, wasStreaming = b.streaming, hadUpload = false)

        // Next frame within SETTLE_MS should render at reduced scale.
        val s1 = b.scaleForFrame(1020L, w, h, settle = false)
        assertTrue("expected reduced scale, got $s1", s1 in LiveRenderBudget.MIN_SCALE..0.85f)

        // Continued slow frames clamp at MIN_SCALE.
        var s = s1
        var t = 1040L
        repeat(8) {
            b.recordFrameMs(40.0, w, h, s, wasStreaming = true, hadUpload = false)
            s = b.scaleForFrame(t, w, h, settle = false)
            t += 20L
        }
        assertEquals(LiveRenderBudget.MIN_SCALE, s, 0.01f)

        // Settle frame always draws at full resolution.
        assertEquals(1f, b.scaleForFrame(t + 160L, w, h, settle = true), 0f)
    }

    @Test
    fun textureUploadFramesDoNotPenalizeBudget() {
        val b = LiveRenderBudget()
        val s0 = b.scaleForFrame(1000L, w, h, settle = false)
        b.recordFrameMs(120.0, w, h, s0, wasStreaming = false, hadUpload = true)
        assertEquals(Double.POSITIVE_INFINITY, b.pixelBudget, 0.0)
        assertEquals(1f, b.scaleForFrame(1016L, w, h, settle = false), 0f)
    }

    @Test
    fun budgetRecoversWhenFramesBecomeFast() {
        val b = LiveRenderBudget()
        val s0 = b.scaleForFrame(1000L, w, h, settle = false)
        b.recordFrameMs(40.0, w, h, s0, wasStreaming = false, hadUpload = false)
        assertTrue(b.pixelBudget < w * h)

        var t = 1016L
        repeat(20) {
            val s = b.scaleForFrame(t, w, h, settle = false)
            b.recordFrameMs(6.0, w, h, s, wasStreaming = b.streaming, hadUpload = false)
            t += 16L
        }
        assertEquals(Double.POSITIVE_INFINITY, b.pixelBudget, 0.0)
    }
}
