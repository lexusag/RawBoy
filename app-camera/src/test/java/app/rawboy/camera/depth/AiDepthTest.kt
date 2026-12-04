package app.rawboy.camera.depth

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AiDepthTest {
    @Test
    fun applyPersonWithoutSubjectFocusesCenterNotLeftEdge() {
        // Depth Anything V2 outputs are multiples of 14 (even width & height), where size / 2 lands on (0, h / 2).
        val w = 28
        val h = 28
        val depth = FloatArray(w * h) { 0.85f }
        // Far background on the left edge of the middle row, near subject in the center.
        depth[(h / 2) * w + 0] = 0.95f
        depth[(h / 2) * w + w / 2] = 0.25f
        val person = FloatArray(w * h) { 0f }

        val (subject, focus) = AiDepth.applyPerson(depth, person, w, h)
        assertFalse(subject)
        assertEquals(0.25f, focus, 1e-6f)
    }

    @Test
    fun applyPersonClampsSeeThroughPartsInsideMaskOnly() {
        val w = 28
        val h = 28
        val depth = FloatArray(w * h) { 0.9f }
        val person = FloatArray(w * h) { 0f }

        // Person patch covering > 1.5% of the frame (8x8 = 64 of 784 pixels ≈ 8.2%).
        for (y in 10 until 18) {
            for (x in 10 until 18) {
                val i = y * w + x
                person[i] = 1f
                depth[i] = 0.30f
            }
        }
        // Glasses pixel inside the person reading as far background.
        val glasses = 12 * w + 12
        depth[glasses] = 0.95f

        val (subject, focus) = AiDepth.applyPerson(depth, person, w, h)
        assertTrue(subject)
        assertEquals(0.30f, focus, 1e-6f)
        // Clamped to median + PERSON_SLACK (0.30 + 0.08 = 0.38).
        assertEquals(0.38f, depth[glasses], 1e-6f)
        // Background outside the person is untouched.
        assertEquals(0.9f, depth[0], 1e-6f)
    }

    @Test
    fun toDepthInvertsAndClampsPercentiles() {
        val inv = FloatArray(100) { it.toFloat() }
        val d = AiDepth.toDepth(inv)
        // Largest inverse depth (near) -> 0, smallest (far) -> 1.
        assertEquals(1f, d[0], 1e-6f)
        assertEquals(0f, d[99], 1e-6f)
        assertTrue(d[50] in 0.45f..0.55f)
    }
}
