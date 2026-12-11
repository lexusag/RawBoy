package app.rawboy.stab

import app.rawboy.motion.MotionData
import app.rawboy.motion.MotionFrame
import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

/** A small grey copy of a video frame: [width] x [height] luma values (0..255), row by row. */
class GreyFrame(val width: Int, val height: Int, val px: FloatArray) {
    operator fun get(x: Int, y: Int) = px[y * width + x]
}

/**
 * Camera motion measured from the picture alone, for videos recorded without gyro data. Each pair of neighbouring
 * frames gives the content's shift and turn ([estimate]: block matching on a grid of patches, a robust fit of shift +
 * rotation); [motionData] turns those steps into the gyro-like [MotionData] [StabPlan] reads, so the rest of the
 * stabilizer (smoothing, pans, crop, rendering) is the same as with a gyro.
 *
 * Less accurate than a gyro: no rolling-shutter correction (the picture's motion is the whole frame's), subjects that
 * move pull the estimate where they cover much of the frame, and flat, dark or blurred frames give no measurement (they
 * count as still). The focal length is a guess ([FOCAL_PER_LONG_SIDE]): it only weighs turning against shifting.
 */
object PictureMotion {
    /** Width the grey copies are made at (about; the reader steps the source by whole pixels). */
    const val WIDTH = 320

    /** Focal length in pixels of the video's long side: a phone's main camera (about 70 degrees across). */
    const val FOCAL_PER_LONG_SIDE = 0.75

    /** The lens label written into the header, so logs show the motion was measured from the picture. */
    const val LABEL = "picture"

    private const val COARSE = 4
    private const val COARSE_SEARCH = 10
    private const val PATCH = 24
    private const val FINE_SEARCH = 5
    private const val COLUMNS = 8
    private const val ROWS = 6
    private const val MIN_PATCHES = 6

    /** Content motion from one frame to the next, in grey-copy pixels and radians (+ = clockwise on screen). */
    class Step(val dx: Double, val dy: Double, val angle: Double, val measured: Boolean) {
        companion object {
            val NONE = Step(0.0, 0.0, 0.0, false)
        }
    }

    /** Where the content of [a] went in [b]: shift and turn around the frame's centre. */
    fun estimate(a: GreyFrame, b: GreyFrame): Step {
        if (a.width != b.width || a.height != b.height || a.width < 4 * PATCH || a.height < 2 * PATCH) return Step.NONE
        // Coarse shift on quarter-size copies, searched in full: up to ~12% of the width a frame.
        val ca = shrink(a, COARSE)
        val cb = shrink(b, COARSE)
        val coarse = coarseShift(ca, cb)
        val gx = coarse.first * COARSE
        val gy = coarse.second * COARSE
        // Fine: each textured patch on a grid finds its own shift near the coarse one.
        val xs = ArrayList<Double>()
        val ys = ArrayList<Double>()
        val us = ArrayList<Double>()
        val vs = ArrayList<Double>()
        val margin = FINE_SEARCH + 1
        for (r in 0 until ROWS) for (c in 0 until COLUMNS) {
            val px = margin + max(0, abs(gx)) + ((a.width - 2 * margin - 2 * abs(gx) - PATCH) * c) / (COLUMNS - 1)
            val py = margin + max(0, abs(gy)) + ((a.height - 2 * margin - 2 * abs(gy) - PATCH) * r) / (ROWS - 1)
            if (px < 0 || py < 0 || px + PATCH > a.width || py + PATCH > a.height) continue
            if (contrast(a, px, py) < 4.0) continue
            val m = matchPatch(a, b, px, py, gx, gy) ?: continue
            xs += px + PATCH / 2.0 - a.width / 2.0
            ys += py + PATCH / 2.0 - a.height / 2.0
            us += m.first
            vs += m.second
        }
        if (xs.size < MIN_PATCHES) {
            // Too little texture for a turn: keep the coarse shift if it clearly beat staying put.
            return if (coarse.third) Step(gx.toDouble(), gy.toDouble(), 0.0, true) else Step.NONE
        }
        // u = tx - angle * y, v = ty + angle * x; refit without the patches that disagree (moving subjects).
        var keep = BooleanArray(xs.size) { true }
        var fit = fit(xs, ys, us, vs, keep) ?: return Step.NONE
        repeat(2) {
            val res = DoubleArray(xs.size) { residual(fit, xs[it], ys[it], us[it], vs[it]) }
            val limit = max(0.75, 2.5 * res.sorted()[res.size / 2])
            val next = BooleanArray(xs.size) { res[it] <= limit }
            if (next.count { it } < MIN_PATCHES) return@repeat
            keep = next
            fit = fit(xs, ys, us, vs, keep) ?: return Step.NONE
        }
        return Step(fit[0], fit[1], fit[2], true)
    }

    /**
     * Gyro-like motion data for a video [width] x [height] (upright pixels, as decoded) whose frames show at
     * [ptsNs] and moved by [steps] from each frame to the next ([steps] has one entry fewer than [ptsNs]); [greyWidth]
     * is the width the steps were measured at. [fps] and [bitrate] describe the video for the renderer.
     */
    fun motionData(steps: List<Step>, ptsNs: LongArray, width: Int, height: Int, greyWidth: Int, fps: Int, bitrate: Int): MotionData {
        require(steps.size == ptsNs.size - 1) { "one step between each pair of frames" }
        val f = FOCAL_PER_LONG_SIDE * max(width, height)
        val scale = width.toDouble() / greyWidth
        // The sensor clock is the file's, a second on (times stay positive).
        val t0 = 1_000_000_000L
        val t = LongArray(ptsNs.size) { ptsNs[it] + t0 }
        // Two samples per frame interval, both holding that interval's rate: the plan's trapezoid integration then
        // turns the camera by exactly the step, within the interval it belongs to.
        val gyroT = LongArray(2 * ptsNs.size)
        val gyro = FloatArray(gyroT.size * 6)
        gyroT[0] = t[0] - 2
        gyroT[1] = t[0] - 1
        for (i in 1 until ptsNs.size) {
            val dt = ((t[i] - t[i - 1]).coerceAtLeast(1_000_000L)) * 1e-9
            val s = steps[i - 1]
            // A world point seen by a camera turned by +theta about y moves left by f * theta, about x down; the
            // content turns opposite to the camera's roll. StabPlan reads camera (x, y, z) as -(gyro y, gyro x, gyro z).
            val camX = s.dy * scale / f
            val camY = -s.dx * scale / f
            val camZ = -s.angle
            val g = floatArrayOf((-camY / dt).toFloat(), (-camX / dt).toFloat(), (-camZ / dt).toFloat())
            gyroT[2 * i] = t[i - 1] + 1
            gyroT[2 * i + 1] = t[i]
            for (k in 0 until 2) {
                val o = (2 * i + k) * 6
                gyro[o] = g[0]; gyro[o + 1] = g[1]; gyro[o + 2] = g[2]
                gyro[o + 3] = Float.NaN; gyro[o + 4] = Float.NaN; gyro[o + 5] = Float.NaN
            }
        }
        for (o in listOf(0, 6)) {
            gyro[o + 3] = Float.NaN; gyro[o + 4] = Float.NaN; gyro[o + 5] = Float.NaN
        }
        val intrinsics = floatArrayOf(f.toFloat(), f.toFloat(), width / 2f, height / 2f, 0f)
        val frames = t.map { ti ->
            MotionFrame(ti, 0L, 0L, 0L, 0f, 0f, 0, "", intArrayOf(-1, -1, -1, -1), intrinsics, LongArray(0), FloatArray(0), FloatArray(0))
        }
        val encoded = LongArray(2 * t.size) { if (it % 2 == 0) t[it / 2] else ptsNs[it / 2] }
        val header = JSONObject()
            .put(
                "recording",
                JSONObject().put("width", width).put("height", height).put("turns", 0).put("fps", fps)
                    .put("bitrate", bitrate).put("flat", false),
            )
            .put(
                "lens",
                JSONObject().put("activeArray", JSONArray(listOf(0, 0, width, height))).put("sensorOrientation", 0)
                    .put("facing", "back").put("label", LABEL),
            )
        return MotionData(1, header.toString(), gyroT, gyro, LongArray(0), FloatArray(0), frames, encoded, null)
    }

    /** [g] averaged over [k] x [k] blocks. */
    internal fun shrink(g: GreyFrame, k: Int): GreyFrame {
        val w = g.width / k
        val h = g.height / k
        val out = FloatArray(w * h)
        for (y in 0 until h) for (x in 0 until w) {
            var sum = 0f
            for (j in 0 until k) for (i in 0 until k) sum += g[x * k + i, y * k + j]
            out[y * w + x] = sum / (k * k)
        }
        return GreyFrame(w, h, out)
    }

    /** The whole-pixel shift of [b] against [a] with the least mean difference, and whether it clearly beat none. */
    private fun coarseShift(a: GreyFrame, b: GreyFrame): Triple<Int, Int, Boolean> {
        val s = min(COARSE_SEARCH, min(a.width, a.height) / 4)
        var best = Double.MAX_VALUE
        var bx = 0
        var by = 0
        var still = Double.MAX_VALUE
        for (dy in -s..s) for (dx in -s..s) {
            var sum = 0.0
            var n = 0
            for (y in s until a.height - s) for (x in s until a.width - s) {
                sum += abs(a[x, y] - b[x + dx, y + dy])
                n++
            }
            val cost = sum / n
            if (dx == 0 && dy == 0) still = cost
            if (cost < best) {
                best = cost; bx = dx; by = dy
            }
        }
        return Triple(bx, by, best < still * 0.9)
    }

    /** Standard deviation of the patch at ([x], [y]): patches without texture can't be matched. */
    private fun contrast(g: GreyFrame, x: Int, y: Int): Double {
        var s = 0.0
        var s2 = 0.0
        for (j in 0 until PATCH) for (i in 0 until PATCH) {
            val v = g[x + i, y + j].toDouble()
            s += v; s2 += v * v
        }
        val n = (PATCH * PATCH).toDouble()
        return sqrt(max(0.0, s2 / n - (s / n) * (s / n)))
    }

    /** The patch's shift from [a] to [b] near ([gx], [gy]), to a fraction of a pixel, or null when it's unclear. */
    private fun matchPatch(a: GreyFrame, b: GreyFrame, x: Int, y: Int, gx: Int, gy: Int): Pair<Double, Double>? {
        val n = 2 * FINE_SEARCH + 1
        val cost = DoubleArray(n * n) { Double.MAX_VALUE }
        var best = Double.MAX_VALUE
        var bi = -1
        for (j in 0 until n) for (i in 0 until n) {
            val dx = gx + i - FINE_SEARCH
            val dy = gy + j - FINE_SEARCH
            if (x + dx < 0 || y + dy < 0 || x + dx + PATCH > b.width || y + dy + PATCH > b.height) continue
            var sum = 0.0
            for (q in 0 until PATCH) for (p in 0 until PATCH) sum += abs(a[x + p, y + q] - b[x + dx + p, y + dy + q])
            cost[j * n + i] = sum
            if (sum < best) {
                best = sum; bi = j * n + i
            }
        }
        if (bi < 0) return null
        val i = bi % n
        val j = bi / n
        // On the search's edge the true shift may lie beyond it.
        if (i == 0 || j == 0 || i == n - 1 || j == n - 1) return null
        fun sub(l: Double, c: Double, r: Double): Double {
            val d = l - 2 * c + r
            return if (d > 0) (0.5 * (l - r) / d).coerceIn(-0.5, 0.5) else 0.0
        }
        val ox = sub(cost[j * n + i - 1], best, cost[j * n + i + 1])
        val oy = sub(cost[(j - 1) * n + i], best, cost[(j + 1) * n + i])
        return Pair(gx + i - FINE_SEARCH + ox, gy + j - FINE_SEARCH + oy)
    }

    /** Least squares of u = tx - angle * y, v = ty + angle * x over the kept patches: (tx, ty, angle). */
    private fun fit(xs: List<Double>, ys: List<Double>, us: List<Double>, vs: List<Double>, keep: BooleanArray): DoubleArray? {
        // Normal equations of the 3 unknowns.
        val m = Array(3) { DoubleArray(3) }
        val r = DoubleArray(3)
        fun add(row: DoubleArray, value: Double) {
            for (p in 0 until 3) {
                for (q in 0 until 3) m[p][q] += row[p] * row[q]
                r[p] += row[p] * value
            }
        }
        for (k in xs.indices) {
            if (!keep[k]) continue
            add(doubleArrayOf(1.0, 0.0, -ys[k]), us[k])
            add(doubleArrayOf(0.0, 1.0, xs[k]), vs[k])
        }
        return solve3(m, r)
    }

    private fun residual(f: DoubleArray, x: Double, y: Double, u: Double, v: Double): Double {
        val eu = u - (f[0] - f[2] * y)
        val ev = v - (f[1] + f[2] * x)
        return sqrt(eu * eu + ev * ev)
    }

    private fun solve3(m: Array<DoubleArray>, r: DoubleArray): DoubleArray? {
        val a = Array(3) { i -> doubleArrayOf(m[i][0], m[i][1], m[i][2], r[i]) }
        for (c in 0 until 3) {
            val p = (c until 3).maxBy { abs(a[it][c]) }
            if (abs(a[p][c]) < 1e-9) return null
            val tmp = a[c]; a[c] = a[p]; a[p] = tmp
            for (k in 0 until 3) {
                if (k == c) continue
                val f = a[k][c] / a[c][c]
                for (q in c until 4) a[k][q] -= f * a[c][q]
            }
        }
        return DoubleArray(3) { a[it][3] / a[it][it] }
    }
}
