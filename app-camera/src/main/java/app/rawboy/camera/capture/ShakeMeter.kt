package app.rawboy.camera.capture

import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * How much the phone shakes right now, 0 (steady) to 1 (shaking hard), for the shutter ring's shake reference while
 * the next shot merges frames. Rotation about its own mean (a steady pan isn't shake) and linear acceleration, RMS over
 * a short window, each at twice the level where the iPhone's `ShakeDetector` starts to call it shaking (gyro 0.15 rad/s,
 * 0.06 G). Keep in step with `ios/Camera/capture/ShakeMeter.swift`.
 */
class ShakeMeter {
    private val gyroT = ArrayList<Long>()
    private val gx = ArrayList<Float>()
    private val gy = ArrayList<Float>()
    private val gz = ArrayList<Float>()
    private val accT = ArrayList<Long>()
    private val accSq = ArrayList<Float>()

    var level = 0f
        private set

    fun reset() {
        gyroT.clear(); gx.clear(); gy.clear(); gz.clear(); accT.clear(); accSq.clear()
        level = 0f
    }

    /** Linear acceleration in G, at [timeNs]. */
    fun accel(timeNs: Long, x: Float, y: Float, z: Float) {
        if (!(x.isFinite() && y.isFinite() && z.isFinite())) return
        accT.add(timeNs); accSq.add(x * x + y * y + z * z)
        trim(accT, timeNs) { accSq.removeAt(0) }
    }

    /** A gyro sample in rad/s; the new level (a step of 1/8) when it changed, else null. */
    fun gyro(timeNs: Long, x: Float, y: Float, z: Float): Float? {
        if (!(x.isFinite() && y.isFinite() && z.isFinite())) return null
        if (gyroT.isNotEmpty() && (timeNs < gyroT.last() || timeNs - gyroT.last() > WINDOW_NS)) reset()
        gyroT.add(timeNs); gx.add(x); gy.add(y); gz.add(z)
        trim(gyroT, timeNs) { gx.removeAt(0); gy.removeAt(0); gz.removeAt(0) }
        val n = gyroT.size
        if (n < MIN_SAMPLES) return null
        val mx = gx.sum() / n
        val my = gy.sum() / n
        val mz = gz.sum() / n
        var gyroSq = 0f
        for (i in 0 until n) {
            val dx = gx[i] - mx
            val dy = gy[i] - my
            val dz = gz[i] - mz
            gyroSq += dx * dx + dy * dy + dz * dz
        }
        gyroSq /= n
        val a = if (accSq.isEmpty()) 0f else accSq.sum() / accSq.size
        val raw = max(sqrt(gyroSq) / GYRO_FULL, sqrt(a) / ACCEL_FULL)
        val next = (min(max(raw, 0f), 1f) * STEPS).let { Math.round(it) } / STEPS
        if (next == level) return null
        level = next
        return next
    }

    private inline fun trim(times: ArrayList<Long>, now: Long, drop: () -> Unit) {
        while (times.isNotEmpty() && times[0] < now - WINDOW_NS) {
            times.removeAt(0)
            drop()
        }
    }

    companion object {
        const val WINDOW_NS = 300_000_000L
        const val GYRO_FULL = 0.30f
        const val ACCEL_FULL = 0.12f
        const val STEPS = 8f
        private const val MIN_SAMPLES = 3

        /** Offset (px-ish units, [radius] at level 1) of the ring's [arc]-th arc at [level] and [seconds]; 0 when steady. */
        fun offset(level: Float, seconds: Double, arc: Int, radius: Float = 6f): Pair<Float, Float> {
            val l = min(max(level, 0f), 1f)
            if (l <= 0f) return 0f to 0f
            val p = arc * 2.1
            return Pair(
                (l * radius * sin(seconds * 23 + p) * cos(seconds * 7 + p)).toFloat(),
                (l * radius * sin(seconds * 19 + p * 1.7)).toFloat(),
            )
        }

        /** How far the gaps between the three arcs open, degrees: 0 when steady. */
        fun gapDegrees(level: Float): Float = if (level <= 0f) 0f else 6f + min(level, 1f) * 24f
    }
}
