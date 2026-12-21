package app.rawboy.camera.capture

import app.rawboy.gl.HeldBlend
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class DoubleExposureTest {
    @Test
    fun blendModesMapToMatchingHeldBlend() {
        assertEquals(HeldBlend.MIX, DoubleExposureBlend.MIX.heldBlend)
        assertEquals(HeldBlend.LIGHTEN, DoubleExposureBlend.LIGHTEN.heldBlend)
        assertEquals(HeldBlend.SCREEN, DoubleExposureBlend.SCREEN.heldBlend)
        assertEquals(HeldBlend.DARKEN, DoubleExposureBlend.DARKEN.heldBlend)
    }

    @Test
    fun cyclingWalksAllFourBlendsAndWraps() {
        assertEquals(DoubleExposureBlend.LIGHTEN, DoubleExposureBlend.MIX.next())
        assertEquals(DoubleExposureBlend.SCREEN, DoubleExposureBlend.LIGHTEN.next())
        assertEquals(DoubleExposureBlend.DARKEN, DoubleExposureBlend.SCREEN.next())
        assertEquals(DoubleExposureBlend.MIX, DoubleExposureBlend.DARKEN.next())
    }

    @Test
    fun storedNamesComeBackAndUnknownOnesAreMix() {
        for (b in DoubleExposureBlend.entries) assertEquals(b, DoubleExposureBlend.of(b.name))
        assertEquals(DoubleExposureBlend.MIX, DoubleExposureBlend.of(null))
        assertEquals(DoubleExposureBlend.MIX, DoubleExposureBlend.of("ADDITIVE"))
    }

    @Test
    fun mixAndScreenCountAsTwoFramesForNoise() {
        assertEquals(2f, DoubleExposureBlend.MIX.effectiveFrames)
        assertEquals(2f, DoubleExposureBlend.SCREEN.effectiveFrames)
        assertEquals(1f, DoubleExposureBlend.LIGHTEN.effectiveFrames)
        assertEquals(1f, DoubleExposureBlend.DARKEN.effectiveFrames)
    }

    @Test
    fun stackedExposuresCombineEffectiveFrames() {
        // Two 8-frame stacks averaged -> 16 effective frames; one 1-frame + one 8-frame -> 32/9.
        assertEquals(16f, DoubleExposureBlend.MIX.effectiveFrames(8f, 8f), 1e-4f)
        assertEquals(16f, DoubleExposureBlend.SCREEN.effectiveFrames(8f, 8f), 1e-4f)
        assertEquals(32f / 9f, DoubleExposureBlend.MIX.effectiveFrames(1f, 8f), 1e-4f)
        // Lighten/Darken keep one shot per pixel -> min(first, second).
        assertEquals(8f, DoubleExposureBlend.LIGHTEN.effectiveFrames(8f, 8f), 1e-4f)
        assertEquals(4f, DoubleExposureBlend.DARKEN.effectiveFrames(4f, 8f), 1e-4f)
        // Values below 1 are clamped to 1.
        assertEquals(2f, DoubleExposureBlend.MIX.effectiveFrames(0f, 0.5f), 1e-4f)
        assertEquals(1f, DoubleExposureBlend.LIGHTEN.effectiveFrames(0f, 4f), 1e-4f)
    }

    private fun held(m: FloatArray, u: Float, v: Float): Pair<Float, Float> = DoubleExposurePreview.apply(m, u, v)

    private fun assertPoint(x: Float, y: Float, p: Pair<Float, Float>) {
        assertEquals(x, p.first, 1e-4f)
        assertEquals(y, p.second, 1e-4f)
    }

    @Test
    fun sameFramingShowsTheHeldFrameWhereItWas() {
        val v = DoubleExposurePreview.View(3000, 4000, 0, flip = false)
        val m = DoubleExposurePreview.uvMap(v, v)
        assertPoint(0f, 0f, held(m, 0f, 0f))
        assertPoint(0.3f, 0.8f, held(m, 0.3f, 0.8f))
        // Another lens of the same aspect fills the same frame: the merge covers the first with the second's whole view.
        val m2 = DoubleExposurePreview.uvMap(v, DoubleExposurePreview.View(1500, 2000, 0, flip = false))
        assertPoint(0.3f, 0.8f, held(m2, 0.3f, 0.8f))
        // Both shots held sideways the same way: still in place.
        val side = DoubleExposurePreview.View(3000, 4000, 90, flip = false)
        assertPoint(0.25f, 0.6f, held(DoubleExposurePreview.uvMap(side, side), 0.25f, 0.6f))
    }

    @Test
    fun aSelfieSavedTrueOverABackShotIsMirroredBack() {
        val back = DoubleExposurePreview.View(3000, 4000, 0, flip = false)
        val selfie = DoubleExposurePreview.View(3000, 4000, 0, flip = true)
        val m = DoubleExposurePreview.uvMap(back, selfie)
        assertPoint(0.8f, 0.3f, held(m, 0.2f, 0.3f))
        // Two such selfies: both mirrored the same way, so in place.
        assertPoint(0.2f, 0.3f, held(DoubleExposurePreview.uvMap(selfie, selfie), 0.2f, 0.3f))
    }

    @Test
    fun turningThePhoneBetweenShotsTurnsAndCropsTheHeldFrame() {
        // Square pictures: a quarter turn of the phone turns the held frame a quarter the other way on the glass.
        val first = DoubleExposurePreview.View(1000, 1000, 0, flip = false)
        val now = DoubleExposurePreview.View(1000, 1000, 90, flip = false)
        val m = DoubleExposurePreview.uvMap(first, now)
        // The live top left is the second photo's top right (the phone's turned clockwise), which is the first's top right.
        assertPoint(1f, 0f, held(m, 0f, 0f))
        assertPoint(1f, 1f, held(m, 1f, 0f))
        assertPoint(0.5f, 0.5f, held(m, 0.5f, 0.5f))
        // 3:4 portrait first, then sideways: the second (landscape) covers the first (portrait), so only its middle band
        // lands in the photo: the live picture's top and bottom fall outside the held frame.
        val m2 = DoubleExposurePreview.uvMap(
            DoubleExposurePreview.View(3000, 4000, 0, flip = false),
            DoubleExposurePreview.View(3000, 4000, 90, flip = false),
        )
        assertPoint(0.5f, 0.5f, held(m2, 0.5f, 0.5f))
        assertTrue(held(m2, 0.5f, 0f).first > 1f)
        assertTrue(held(m2, 0.5f, 1f).first < 0f)
        assertPoint(0.5f, 1f, held(m2, 1f, 0.5f))
    }
}
