package app.rawboy.stab

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.sin

class PictureMotionTest {
    private val w = 320
    private val h = 180

    /** A smooth random texture, sampled anywhere (bilinear over a coarse lattice of random values). */
    private class Scene(seed: Int) {
        private val n = 64
        private val v = FloatArray(n * n)

        init {
            var s = seed.toLong()
            for (i in v.indices) {
                s = (s * 6364136223846793005L + 1442695040888963407L)
                v[i] = ((s ushr 33) % 256).toFloat()
            }
        }

        private fun at(i: Int, j: Int) = v[((j % n + n) % n) * n + ((i % n + n) % n)]

        fun sample(x: Double, y: Double): Float {
            val gx = x / 6.0
            val gy = y / 6.0
            val i = floor(gx).toInt()
            val j = floor(gy).toInt()
            val fx = (gx - i).toFloat()
            val fy = (gy - j).toFloat()
            val top = at(i, j) * (1 - fx) + at(i + 1, j) * fx
            val bottom = at(i, j + 1) * (1 - fx) + at(i + 1, j + 1) * fx
            return top * (1 - fy) + bottom * fy
        }
    }

    /** The scene seen with its content moved by ([dx], [dy]) and turned by [angle] around the frame's centre. */
    private fun frame(scene: Scene, dx: Double, dy: Double, angle: Double = 0.0): GreyFrame {
        val px = FloatArray(w * h)
        val c = cos(angle)
        val s = sin(angle)
        for (y in 0 until h) for (x in 0 until w) {
            // Inverse: the output point came from the content point turned back and shifted back.
            val ox = x - w / 2.0 - dx
            val oy = y - h / 2.0 - dy
            val sx = c * ox + s * oy + w / 2.0
            val sy = -s * ox + c * oy + h / 2.0
            px[y * w + x] = scene.sample(sx + 500, sy + 500)
        }
        return GreyFrame(w, h, px)
    }

    @Test
    fun measuresShiftAndTurn() {
        val scene = Scene(7)
        val a = frame(scene, 0.0, 0.0)
        for ((dx, dy, angle) in listOf(Triple(3.4, -1.7, 0.0), Triple(-22.0, 9.0, 0.0), Triple(1.0, 2.0, 0.01), Triple(0.0, 0.0, -0.02))) {
            val s = PictureMotion.estimate(a, frame(scene, dx, dy, angle))
            assertTrue(s.measured)
            assertEquals("dx of $dx", dx, s.dx, 0.25)
            assertEquals("dy of $dy", dy, s.dy, 0.25)
            assertEquals("angle of $angle", angle, s.angle, 0.002)
        }
    }

    @Test
    fun blankFramesMeasureNothing() {
        val flat = GreyFrame(w, h, FloatArray(w * h) { 40f })
        assertFalse(PictureMotion.estimate(flat, flat).measured)
    }

    @Test
    fun aMovingSubjectDoesNotPullTheEstimate() {
        val scene = Scene(3)
        val a = frame(scene, 0.0, 0.0)
        val b = frame(scene, 2.0, 1.0)
        // A subject over a sixth of the frame moving the other way.
        val other = frame(Scene(11), -6.0, 0.0)
        for (y in 40 until 110) for (x in 120 until 200) {
            a.px[y * w + x] = frame(Scene(11), 0.0, 0.0).px[y * w + x]
            b.px[y * w + x] = other.px[y * w + x]
        }
        val s = PictureMotion.estimate(a, b)
        assertEquals(2.0, s.dx, 0.4)
        assertEquals(1.0, s.dy, 0.4)
    }

    @Test
    fun stabilizesTheShakeItMeasured() {
        // A still scene filmed with a 4 Hz sideways shake of 6 px (at 320) in a 1920 x 1080 video.
        val scene = Scene(5)
        val frames = 90
        val fps = 30.0
        val offsets = DoubleArray(frames) { 6.0 * sin(2 * PI * 4 * it / fps) }
        val grey = offsets.map { frame(scene, it, 0.0) }
        val steps = (1 until frames).map { PictureMotion.estimate(grey[it - 1], grey[it]) }
        val pts = LongArray(frames) { (it * 1e9 / fps).toLong() }
        val data = PictureMotion.motionData(steps, pts, 1920, 1080, w, 30, 20_000_000)
        val input = StabInput.of(data.headerJson)
        val plan = StabCrop.plan(input, data)!!
        assertEquals(frames, plan.outputs.size)
        // Each frame's centre is looked up where its content went: 0.5 + offset / width (the steady camera's view).
        for (i in 20 until 70) {
            val x = plan.warp(i, 3, 3)[8].toDouble()
            assertEquals("frame $i", 0.5 + offsets[i] / w, x, 0.002)
        }
        assertTrue("crop ${plan.crop}", plan.crop >= 0.86)
    }
}
