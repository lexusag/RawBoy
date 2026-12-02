package app.rawboy.retouch

import org.junit.Assert.assertTrue
import org.junit.Test

class GuidedFilterColorTest {
    @Test
    fun sharpensBlurryMaskAlongIsoluminantColorEdge() {
        val w = 32
        val h = 32
        val rgb = FloatArray(w * h * 3)
        val mask = FloatArray(w * h)
        // Left half: warm skin-like colour; Right half: isoluminant green/teal background.
        for (y in 0 until h) {
            for (x in 0 until w) {
                val i = y * w + x
                if (x < 16) {
                    rgb[i * 3] = 0.80f; rgb[i * 3 + 1] = 0.45f; rgb[i * 3 + 2] = 0.35f
                } else {
                    rgb[i * 3] = 0.25f; rgb[i * 3 + 1] = 0.62f; rgb[i * 3 + 2] = 0.50f
                }
                // Coarse blurry mask centered on the x=15.5 boundary (input at x=15 is 0.58, at x=16 is 0.42).
                mask[i] = ((18.5f - x) / 6f).coerceIn(0f, 1f)
            }
        }
        val refined = Filters.guidedFilterColor(rgb, mask, w, h, radius = 4, eps = 1e-3f)
        // Right next to the colour edge (x=15 vs x=16), the refined mask should snap sharply.
        val leftEdge = refined[16 * w + 15]
        val rightEdge = refined[16 * w + 16]
        assertTrue("Expected left side of colour edge > 0.75, got $leftEdge", leftEdge > 0.75f)
        assertTrue("Expected right side of colour edge < 0.25, got $rightEdge", rightEdge < 0.25f)
        assertTrue("Expected sharp jump across isoluminant edge (> 0.55), got ${leftEdge - rightEdge}", leftEdge - rightEdge > 0.55f)
    }
}
