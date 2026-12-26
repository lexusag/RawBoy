package app.rawboy.stab

import app.rawboy.motion.MotionData
import app.rawboy.motion.MotionFrame
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.PI
import kotlin.math.abs

class StabPlanTest {
    private val frameNs = 33_333_333L

    /** [frames] frames at 30 fps, every [dropEvery]th one missing from the file; gyro at 400 Hz from [rate] (rad/s per axis, by time). */
    private fun data(frames: Int, dropEvery: Int = 0, ois: Int = 0, zoom: Float = 1f, rate: (Double) -> DoubleArray = { doubleArrayOf(0.0, 0.0, 0.0) }): MotionData {
        val t0 = 1_000_000_000L
        val gyroT = LongArray(((frames + 4) * frameNs / 2_500_000L).toInt()) { t0 - 2 * frameNs + it * 2_500_000L }
        val gyro = FloatArray(gyroT.size * 6)
        for (i in gyroT.indices) {
            val r = rate((gyroT[i] - t0) * 1e-9)
            gyro[i * 6] = r[0].toFloat(); gyro[i * 6 + 1] = r[1].toFloat(); gyro[i * 6 + 2] = r[2].toFloat()
        }
        val list = (0 until frames).map { i ->
            MotionFrame(t0 + i * frameNs, 10_000_000L, frameNs, 20_000_000L, 0f, 6.9f, ois, "", intArrayOf(-1, -1, -1, -1),
                floatArrayOf(2844f, 2844f, 2040f, 1536f, 0f), LongArray(0), FloatArray(0), FloatArray(0))
        }
        val encoded = list.filterIndexed { i, _ -> dropEvery == 0 || i % dropEvery != dropEvery - 1 }
            .flatMap { listOf(it.t, it.t - t0) }.toLongArray()
        return MotionData(1, "{}", gyroT, gyro, LongArray(0), FloatArray(0), list, encoded, null, longArrayOf(t0), floatArrayOf(zoom))
    }

    private fun input(width: Int, height: Int, turns: Int, front: Boolean = false) =
        StabInput(width, height, turns, 90, front, 4080, "W")

    @Test
    fun stillCameraShowsTheCentralCrop() {
        for ((w, h, turns) in listOf(Triple(1920, 1440, 3), Triple(1440, 1920, 0), Triple(1920, 1440, 1), Triple(1440, 1920, 2))) {
            val plan = StabPlan.make(input(w, h, turns), data(60), 0.7)
            assertNotNull(plan)
            plan!!
            assertEquals(0.0, plan.eased, 0.0)
            val g = plan.warp(30, 3, 3)
            // Corners and centre: the 70% crop around the middle, whatever the turn.
            val lo = 0.15
            val hi = 0.85
            val expected = listOf(lo to lo, 0.5 to lo, hi to lo, lo to 0.5, 0.5 to 0.5, hi to 0.5, lo to hi, 0.5 to hi, hi to hi)
            for ((k, e) in expected.withIndex()) {
                assertEquals("turns $turns x$k", e.first, g[2 * k].toDouble(), 1e-3)
                assertEquals("turns $turns y$k", e.second, g[2 * k + 1].toDouble(), 1e-3)
            }
        }
    }

    @Test
    fun droppedFramesAreHeld() {
        val plan = StabPlan.make(input(1920, 1440, 3), data(40, dropEvery = 10), 0.7)!!
        assertEquals(40 - 1, plan.outputs.size) // the last camera frame was the dropped one, after the last encoded
        val held = plan.outputs.withIndex().filter { it.value.hold }.map { it.index }
        assertEquals(listOf(9, 19, 29), held)
        // Output times follow the camera, not the file: no gap where a frame was lost.
        for (i in 1 until plan.outputs.size) assertEquals(frameNs, plan.outputs[i].ptsNs - plan.outputs[i - 1].ptsNs)
    }

    @Test
    fun aLostFrameHoldsTheLastOneEvenWhenTheNextIsNearer() {
        // Frames 0, 1, 3 encoded; frame 2's slot is nearer frame 3 by jitter (the Pixel's timestamps aren't exact).
        val encT = longArrayOf(0L, frameNs, 3 * frameNs - 40_000L)
        assertEquals(0, StabPlan.heldSource(encT, 0L, -1))
        assertEquals(1, StabPlan.heldSource(encT, frameNs + 300_000L, 0)) // its own frame, a little off
        assertEquals(1, StabPlan.heldSource(encT, 2 * frameNs + 50_000L, 1)) // lost: the last frame stays
        assertEquals(2, StabPlan.heldSource(encT, 3 * frameNs, 1))
    }

    @Test
    fun aHeldFrameKeepsTheVirtualCameraItWasShownWith() {
        val plan = StabPlan.make(input(1920, 1440, 3), data(40, dropEvery = 10) { t -> doubleArrayOf(0.2 * kotlin.math.sin(9 * t), 0.1, 0.0) }, 0.7)!!
        for (i in 1 until plan.outputs.size) if (plan.outputs[i].hold) {
            assertEquals(plan.outputs[i - 1].source, plan.outputs[i].source)
            assertTrue(plan.outputs[i - 1].virtual === plan.outputs[i].virtual)
        }
    }

    @Test
    fun shakeIsTakenOut() {
        // A 4 Hz shake about the gyro's x axis (the camera's y: sideways in the picture), 0.5 deg amplitude.
        val amp = 0.5 * PI / 180 * 2 * PI * 4
        val plan = StabPlan.make(input(1920, 1440, 3), data(120) { t -> doubleArrayOf(amp * kotlin.math.cos(2 * PI * 4 * t), 0.0, 0.0) }, 0.7)!!
        val centres = (20 until 100).map { plan.warp(it, 3, 3)[8].toDouble() } // centre x of each frame
        val spread = centres.max() - centres.min()
        // 0.5 deg at f 1340 px is ~12 px, ~0.6% of the width: the warp follows it.
        assertTrue("spread $spread", spread > 0.008)
        assertTrue(abs(centres.average() - 0.5) < 0.01)
    }

    @Test
    fun digitalZoomMagnifiesTheShakeAndItsCorrection() {
        val still = StabPlan.make(input(1920, 1440, 3), data(60, zoom = 3f), 0.7)!!.warp(30, 3, 3)
        // A still camera: the same central crop as without zoom.
        for ((k, e) in listOf(0.15, 0.15, 0.5, 0.15, 0.85, 0.15).withIndex()) assertEquals(e, still[k].toDouble(), 1e-3)
        val amp = 0.3 * PI / 180 * 2 * PI * 4
        fun spread(zoom: Float): Double {
            val d = data(120, zoom = zoom) { t -> doubleArrayOf(amp * kotlin.math.cos(2 * PI * 4 * t), 0.0, 0.0) }
            val plan = StabPlan.make(input(1920, 1440, 3), d, 0.7)!!
            val centres = (20 until 100).map { plan.warp(it, 3, 3)[8].toDouble() }
            return centres.max() - centres.min()
        }
        assertEquals(2.0, spread(2f) / spread(1f), 0.1)
    }

    @Test
    fun selfiesAreLeftAlone() {
        assertNull(StabPlan.make(input(1440, 1920, 0, front = true), data(30), 0.7))
    }

    @Test
    fun unreadOisIsModelled() {
        // OIS on with no lens-shift samples (Pixel 9 Pro W, T2, T3): planned through the lens model, not refused.
        assertTrue(StabPlan.unreadOis(data(30, ois = 1)))
        assertNotNull(StabPlan.make(input(1920, 1440, 3), data(30, ois = 1), 0.7))
        // A small 4 Hz tremor (0.2 deg) is mostly the lens's: the warp follows only what reaches the picture.
        val amp = 0.2 * PI / 180 * 2 * PI * 4
        val shake = { t: Double -> doubleArrayOf(amp * kotlin.math.cos(2 * PI * 4 * t), 0.0, 0.0) }
        fun spread(ois: Int): Double {
            val plan = StabPlan.make(input(1920, 1440, 3), data(120, ois = ois, rate = shake), 0.7)!!
            val centres = (20 until 100).map { plan.warp(it, 3, 3)[8].toDouble() }
            return centres.max() - centres.min()
        }
        val off = spread(0)
        val on = spread(1)
        assertTrue("off $off on $on", on < off * 0.2)
    }

    @Test
    fun opticalModelTakesTremorButNotPans() {
        val dt = 0.0025
        // Tremor: +-0.1 deg at 5 Hz, well within the lens's travel: ~7% reaches the picture.
        var m = OpticalModel()
        var body = 0.0
        var picture = 0.0
        var maxBody = 0.0
        var maxPicture = 0.0
        val a = 0.1 * PI / 180
        for (k in 1..800) {
            val step = a * (kotlin.math.sin(2 * PI * 5 * k * dt) - kotlin.math.sin(2 * PI * 5 * (k - 1) * dt))
            body += step
            picture += m.pictureStep(0, step, dt)
            if (k > 400) { maxBody = maxOf(maxBody, abs(body)); maxPicture = maxOf(maxPicture, abs(picture - body * 0.07)) }
        }
        assertTrue("picture $picture body $body", maxPicture < maxBody * 0.1)
        // A steady 20 deg/s pan for 1 s runs the lens to its end: the picture turns by all but the travel.
        m = OpticalModel()
        val rate = 20 * PI / 180
        var total = 0.0
        for (k in 1..400) total += m.pictureStep(1, rate * dt, dt)
        assertTrue("total $total", abs(total - rate * 1.0) <= OpticalModel.STROKE_RAD + 1e-9)
        assertTrue(total > rate * 0.9)
    }

    @Test
    fun calmClipsKeepAWiderCrop() {
        val inp = input(1920, 1080, 3)
        assertEquals(listOf(0.9, 0.86, 0.82, 0.78, 0.74, 0.7), StabCrop.cropsFor(inp))
        assertEquals(listOf(StabCrop.CROP_16_9), StabCrop.cropsFor(StabInput(1920, 1440, 3, 90, false, 4080, "W", outWidth = 1920, outHeight = 1080)))
        // Still: the widest crop.
        assertEquals(0.9, StabCrop.plan(inp, data(90))!!.crop, 1e-9)
        // A big slow sway (6 deg at 0.5 Hz, ~140 px) needs more margin than 90% leaves (96 px a side).
        val amp = 6.0 * PI / 180 * 2 * PI * 0.5
        val sway = StabCrop.plan(inp, data(150) { t -> doubleArrayOf(amp * kotlin.math.cos(2 * PI * 0.5 * t), 0.0, 0.0) })!!
        assertTrue("crop ${sway.crop}", sway.crop < 0.9 && sway.crop > StabCrop.CROP)
    }

    @Test
    fun smoothingKeepsAHalfTurnContinuous() {
        // A camera turning steadily through more than 180 degrees: the smoothed path must not flip.
        val q = Array(200) { Quat.fromRotvec(0.0, 0.0, it * 0.03) }
        val s = StabPlan.smooth(q, 15.0)
        for (i in 40 until 160) {
            val angle = 2 * kotlin.math.acos(abs(s[i].dot(q[i])).coerceAtMost(1.0))
            assertTrue("frame $i off by $angle", angle < 0.01)
        }
    }

    @Test
    fun longLensesSmoothLonger() {
        // Pixel 9 Pro focal lengths in 1920 px stream pixels: UW, W, T, T2.
        assertEquals(StabPlan.SIGMA_S, StabPlan.sigmaSeconds(692.0, 1920), 1e-9)
        assertEquals(StabPlan.SIGMA_S, StabPlan.sigmaSeconds(1390.0, 1920), 0.01)
        assertEquals(0.69, StabPlan.sigmaSeconds(2760.0, 1920), 0.01)
        assertEquals(StabPlan.MAX_SIGMA_S, StabPlan.sigmaSeconds(6100.0, 1920), 1e-9)
    }

    @Test
    fun fourByThreeToSixteenByNinePreservesSquarePixelsAndVerticalMargin() {
        // 1920x1440 (4:3) landscape -> 1920x1080 (16:9) at crop 0.88:
        // horizontal span = 0.88 of 1920, vertical span = 0.88 * (1080 / 1440) = 0.66 of 1440 (34% vertical margin).
        val inp = StabInput(1920, 1440, 3, 90, false, 4080, "W", outWidth = 1920, outHeight = 1080)
        val plan = StabPlan.make(inp, data(60), 0.88)!!
        assertEquals(1920, plan.outWidth)
        assertEquals(1080, plan.outHeight)
        val g = plan.warp(30, 3, 3)
        // Top-left (0,0) and bottom-right (2,2):
        assertEquals(0.06, g[0].toDouble(), 1e-3)
        assertEquals(0.17, g[1].toDouble(), 1e-3)
        assertEquals(0.94, g[16].toDouble(), 1e-3)
        assertEquals(0.83, g[17].toDouble(), 1e-3)
    }

    @Test
    fun gyroDriftIsSubtractedWhenPresent() {
        // Constant 0.1 rad/s gyro reading with identical 0.1 rad/s estimated drift = stationary camera.
        val t0 = 1_000_000_000L
        val frames = 60
        val gyroT = LongArray(((frames + 4) * frameNs / 2_500_000L).toInt()) { t0 - 2 * frameNs + it * 2_500_000L }
        val gyro = FloatArray(gyroT.size * 6)
        for (i in gyroT.indices) {
            gyro[i * 6] = 0.1f; gyro[i * 6 + 1] = -0.05f; gyro[i * 6 + 2] = 0.08f
            gyro[i * 6 + 3] = 0.1f; gyro[i * 6 + 4] = -0.05f; gyro[i * 6 + 5] = 0.08f
        }
        val list = (0 until frames).map { i ->
            MotionFrame(
                t0 + i * frameNs, 10_000_000L, frameNs, 20_000_000L, 0f, 6.9f, 0, "",
                intArrayOf(-1, -1, -1, -1), floatArrayOf(2844f, 2844f, 2040f, 1536f, 0f),
                LongArray(0), FloatArray(0), FloatArray(0),
            )
        }
        val encoded = list.flatMap { listOf(it.t, it.t - t0) }.toLongArray()
        val d = MotionData(1, "{}", gyroT, gyro, LongArray(0), FloatArray(0), list, encoded, null)
        val plan = StabPlan.make(input(1920, 1440, 3), d, 0.7)!!
        assertEquals(0.0, plan.eased, 1e-6)
        val g = plan.warp(30, 3, 3)
        assertEquals(0.5, g[8].toDouble(), 1e-3)
        assertEquals(0.5, g[9].toDouble(), 1e-3)
    }

    @Test
    fun brownConradyDistortionRoundTrip() {
        val k1 = -0.08; val k2 = 0.02; val k3 = -0.005; val p1 = 0.001; val p2 = -0.0015
        val distorted = DoubleArray(2)
        val recovered = DoubleArray(2)
        for ((x, y) in listOf(0.0 to 0.0, 0.25 to -0.18, -0.35 to 0.22, 0.4 to 0.3)) {
            StabPlan.distort(x, y, k1, k2, k3, p1, p2, distorted)
            StabPlan.undistort(distorted[0], distorted[1], k1, k2, k3, p1, p2, recovered)
            assertEquals("x=$x", x, recovered[0], 1e-6)
            assertEquals("y=$y", y, recovered[1], 1e-6)
        }
    }

    @Test
    fun horizonLockLevelsConstantTiltWithinCrop() {
        val t0 = 1_000_000_000L
        val frames = 60
        val gyroT = LongArray(((frames + 4) * frameNs / 2_500_000L).toInt()) { t0 - 2 * frameNs + it * 2_500_000L }
        val gyro = FloatArray(gyroT.size * 6)
        // Phone held portrait (turns = 0, sensorOrientation = 90) tilted 4 deg sideways.
        val tiltRad = 4.0 * PI / 180.0
        val gx = (9.81 * kotlin.math.sin(tiltRad)).toFloat()
        val gy = (9.81 * kotlin.math.cos(tiltRad)).toFloat()
        val accelT = LongArray(frames * 2) { t0 + it * (frameNs / 2) }
        val accel = FloatArray(accelT.size * 3)
        for (i in accelT.indices) {
            accel[i * 3] = gx; accel[i * 3 + 1] = gy; accel[i * 3 + 2] = 0f
        }
        val list = (0 until frames).map { i ->
            MotionFrame(
                t0 + i * frameNs, 10_000_000L, frameNs, 20_000_000L, 0f, 6.9f, 0, "",
                intArrayOf(-1, -1, -1, -1), floatArrayOf(2844f, 2844f, 2040f, 1536f, 0f),
                LongArray(0), FloatArray(0), FloatArray(0),
            )
        }
        val encoded = list.flatMap { listOf(it.t, it.t - t0) }.toLongArray()
        val d = MotionData(1, "{}", gyroT, gyro, accelT, accel, list, encoded, null)
        val noLock = StabPlan.make(StabInput(1440, 1920, 0, 90, false, 4080, "W", horizonLock = false), d, 0.7)!!
        val withLock = StabPlan.make(StabInput(1440, 1920, 0, 90, false, 4080, "W", horizonLock = true), d, 0.7)!!
        // Upright level phone (accel = (0, +9.81, 0)) must stay completely unrotated under horizon lock.
        val levelAccel = FloatArray(accelT.size * 3)
        for (i in accelT.indices) levelAccel[i * 3 + 1] = 9.81f
        val dLevel = MotionData(1, "{}", gyroT, gyro, accelT, levelAccel, list, encoded, null)
        val levelLock = StabPlan.make(StabInput(1440, 1920, 0, 90, false, 4080, "W", horizonLock = true), dLevel, 0.7)!!
        val gLevel = levelLock.warp(30, 3, 3)
        val g0 = noLock.warp(30, 3, 3)
        assertEquals(g0[0].toDouble(), gLevel[0].toDouble(), 1e-3)
        assertEquals(g0[1].toDouble(), gLevel[1].toDouble(), 1e-3)

        // Top-left corner (0, 0) rotates when horizon lock levels the 4 deg tilt, while centre stays at (0.5, 0.5).
        val g1 = withLock.warp(30, 3, 3)
        assertEquals(0.5, g1[8].toDouble(), 1e-3)
        assertEquals(0.5, g1[9].toDouble(), 1e-3)
        assertTrue("corner should rotate under horizon lock", abs(g1[0] - g0[0]) > 0.01 || abs(g1[1] - g0[1]) > 0.01)
    }
}
