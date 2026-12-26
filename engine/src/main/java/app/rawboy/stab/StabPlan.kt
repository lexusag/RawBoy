package app.rawboy.stab

import app.rawboy.motion.MotionData
import app.rawboy.motion.MotionFrame
import org.json.JSONObject
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * What [StabPlan] needs besides the motion data: the video's geometry and the lens. All of it is in the `.motion`
 * header ([Stabilizer.inputOf]).
 */
class StabInput(
    /** The source video's pixel size (as encoded, turned to the recording's orientation). */
    val width: Int,
    val height: Int,
    /** Clockwise quarter turns of the recording (`recording.turns`) and the lens's sensor orientation in degrees. */
    val turns: Int,
    val sensorOrientation: Int,
    val front: Boolean,
    /** The active array's width: OIS samples are in its pixels. */
    val activeWidth: Int,
    val label: String,
    /** Target stabilized output size (defaults to source size; 4:3 recordings can output 16:9 at ~88% horizontal crop). */
    val outWidth: Int = width,
    val outHeight: Int = height,
    /** Camera2 `LENS_DISTORTION` `[k1, k2, k3, p1, p2]`, or empty for pinhole. */
    val distortion: FloatArray = FloatArray(0),
    /** Level camera roll against the accelerometer gravity vector (bounded by the crop guard). */
    val horizonLock: Boolean = false,
) {
    companion object {
        /** The geometry and lens [StabPlan] needs, from a `.motion` header. */
        fun of(headerJson: String): StabInput {
            val h = JSONObject(headerJson)
            val rec = h.getJSONObject("recording")
            val lens = h.getJSONObject("lens")
            val width = rec.getInt("width")
            val height = rec.getInt("height")
            val active = lens.optJSONArray("activeArray")
            val activeWidth = active?.let { it.getInt(2) - it.getInt(0) } ?: 0
            val distArr = lens.optJSONArray("distortion")
            val distortion = if (distArr != null && distArr.length() >= 5) {
                FloatArray(distArr.length()) { distArr.optDouble(it, 0.0).toFloat() }
            } else FloatArray(0)
            // Full-frame 4:3 recordings (1920x1440, 1440x1920, or 4K Open Gate 2888x3840) crop to 16:9 for higher sharpness.
            val minSide = minOf(width, height).coerceAtLeast(1)
            val maxSide = maxOf(width, height)
            val fullFrame43 = kotlin.math.abs(maxSide.toDouble() / minSide.toDouble() - 4.0 / 3.0) < 0.02
            val short16x9 = ((maxSide * 9 / 16) and 7.inv()).coerceAtLeast(16)
            val outWidth = if (fullFrame43) if (width > height) width else short16x9 else width
            val outHeight = if (fullFrame43) if (width > height) short16x9 else height else height
            return StabInput(
                width = width,
                height = height,
                turns = rec.getInt("turns"),
                sensorOrientation = lens.optInt("sensorOrientation", 90),
                front = lens.optString("facing") == "front",
                activeWidth = activeWidth,
                label = lens.optString("label"),
                outWidth = outWidth,
                outHeight = outHeight,
                distortion = distortion,
                horizonLock = rec.optBoolean("horizonLock", false),
            )
        }
    }
}

/**
 * The stabilized camera path of one recording and the warp of each output frame, from its motion data: the gyro
 * (with uncalibrated drift subtracted) gives the camera's orientation at any time, a pan-aware smoothed copy of it
 * (optionally horizon-leveled via the accelerometer) is the virtual camera, and each output point looks up the source
 * row it came from (rolling shutter), lens distortion, and the lens's OIS shift at that row's time. Where the crop
 * would show the frame's edge, the virtual camera follows the real one, easing in and out over ±0.4 s.
 *
 * Coordinates: the *stream* is the camera's landscape frame (x right, y down, the sensor's readout order); the video
 * is the stream turned clockwise [quarterTurns] times. Camera rays: x right, y down, z forward.
 */
class StabPlan private constructor(
    private val input: StabInput,
    /** The visible share of the tighter side (e.g. 0.88 for 4:3 -> 16:9, or 0.70 for 4:3 -> 4:3). */
    val crop: Double,
    private val pixelScale: Double,
    private val gyroT: LongArray,
    private val orientations: Array<Quat>,
    private val oisT: LongArray,
    private val oisX: FloatArray,
    private val oisY: FloatArray,
    /** Pixels of the stream per active-array pixel. */
    private val oisScale: Double,
    private val fx: Double,
    private val fy: Double,
    private val cx: Double,
    private val cy: Double,
    private val k1: Double,
    private val k2: Double,
    private val k3: Double,
    private val p1: Double,
    private val p2: Double,
    private val hasDistortion: Boolean,
    /** One per output frame, in order. */
    val outputs: List<Output>,
    /** The encoded frames in file order (their camera frames). */
    val sources: List<MotionFrame?>,
    /** Their times in the file (ns), in the same order. */
    val sourcePtsNs: LongArray,
    /** Their camera (sensor) times, in the same order. */
    private val sourceT: LongArray,
    /** Their digital zoom, in the same order: the lens's geometry is the unzoomed frame's. */
    private val sourceZoom: DoubleArray,
    private val typicalExposureNs: Long,
    private val typicalSkewNs: Long,
    /** Share of the output frames where the crop's limit made the virtual camera follow the real one. */
    val eased: Double,
) {
    /** Output video pixel dimensions (16:9 when cropping 4:3 -> 16:9, else source dimensions). */
    val outWidth: Int get() = input.outWidth
    val outHeight: Int get() = input.outHeight

    /** An output frame: the encoded frame it shows, whether it repeats the one before (a frame the recorder lost), its time in the file and the virtual camera. */
    class Output(val source: Int, val hold: Boolean, val ptsNs: Long, val virtual: Quat)

    private val quarterTurns = ((input.sensorOrientation / 90 + input.turns) % 4 + 4) % 4
    private val streamW = if (quarterTurns % 2 == 0) input.width else input.height
    private val streamH = if (quarterTurns % 2 == 0) input.height else input.width

    /**
     * The source position of each point of a [gx] x [gy] grid over output frame [index] (corners included, row by
     * row from the top left), as fractions of the source video's width and height (0..1 across the pixels' outer edges).
     */
    fun warp(index: Int, gx: Int, gy: Int): FloatArray {
        val out = outputs[index]
        val src = sources[out.source]
        val ts = sourceT[out.source]
        val zoom = sourceZoom[out.source]
        val midX = streamW / 2.0 - 0.5
        val midY = streamH / 2.0 - 0.5
        // A frame whose capture result never came keeps the typical exposure and skew.
        val e = src?.exposureNs?.takeIf { it > 0 } ?: typicalExposureNs
        val skew = src?.skewNs?.takeIf { it > 0 } ?: typicalSkewNs
        val v = out.virtual.matrix()
        val result = FloatArray(gx * gy * 2)
        val p = DoubleArray(2)
        val tmp = DoubleArray(2)
        val outCenterX = input.outWidth / 2.0 - 0.5
        val outCenterY = input.outHeight / 2.0 - 0.5
        val inCenterX = input.width / 2.0 - 0.5
        val inCenterY = input.height / 2.0 - 0.5
        for (j in 0 until gy) for (i in 0 until gx) {
            // Output pixel in output video coords -> centered square-pixel crop in source video coords -> stream coords.
            val xv = (i.toDouble() / (gx - 1)) * input.outWidth - 0.5
            val yv = (j.toDouble() / (gy - 1)) * input.outHeight - 0.5
            videoToStream(
                inCenterX + (xv - outCenterX) * pixelScale,
                inCenterY + (yv - outCenterY) * pixelScale,
                p,
            )
            p[0] = midX + (p[0] - midX) / zoom
            p[1] = midY + (p[1] - midY) / zoom
            // The virtual camera's ray (undistorted when lens distortion coefficients are present).
            var rx = (p[0] - cx) / fx
            var ry = (p[1] - cy) / fy
            if (hasDistortion) {
                undistort(rx, ry, k1, k2, k3, p1, p2, tmp)
                rx = tmp[0]
                ry = tmp[1]
            }
            val vx = v[0] * rx + v[1] * ry + v[2]
            val vy = v[3] * rx + v[4] * ry + v[5]
            val vz = v[6] * rx + v[7] * ry + v[8]
            // Which source row: first guessed from the output row, then from the row the first guess found.
            var readout = (p[1] / (streamH - 1)).coerceIn(0.0, 1.0)
            var sx = p[0]
            var sy = p[1]
            for (k in 0 until 2) {
                val t = ts + e / 2 + (skew * readout).toLong()
                val c = orientationAt(t).inv().matrix()
                val dx = c[0] * vx + c[1] * vy + c[2] * vz
                val dy = c[3] * vx + c[4] * vy + c[5] * vz
                val dz = c[6] * vx + c[7] * vy + c[8] * vz
                var nx = dx / dz
                var ny = dy / dz
                if (hasDistortion) {
                    distort(nx, ny, k1, k2, k3, p1, p2, tmp)
                    nx = tmp[0]
                    ny = tmp[1]
                }
                sx = cx + fx * nx + oisScale * interp(oisT, oisX, t)
                sy = cy + fy * ny + oisScale * interp(oisT, oisY, t)
                readout = (sy / (streamH - 1)).coerceIn(0.0, 1.0)
            }
            streamToVideo(midX + (sx - midX) * zoom, midY + (sy - midY) * zoom, p)
            val o = (j * gx + i) * 2
            result[o] = ((p[0] + 0.5) / input.width).toFloat()
            result[o + 1] = ((p[1] + 0.5) / input.height).toFloat()
        }
        return result
    }

    /** Video pixel -> stream pixel: the video's clockwise turns undone. */
    private fun videoToStream(x0: Double, y0: Double, out: DoubleArray) {
        var x = x0
        var y = y0
        var w = input.width
        var h = input.height
        repeat(quarterTurns) {
            val nx = y
            val ny = w - 1 - x
            x = nx
            y = ny
            val t = w; w = h; h = t
        }
        out[0] = x
        out[1] = y
    }

    private fun streamToVideo(x0: Double, y0: Double, out: DoubleArray) {
        var x = x0
        var y = y0
        var w = streamW
        var h = streamH
        repeat(quarterTurns) {
            val nx = h - 1 - y
            val ny = x
            x = nx
            y = ny
            val t = w; w = h; h = t
        }
        out[0] = x
        out[1] = y
    }

    private fun orientationAt(t: Long): Quat = orientationAt(gyroT, orientations, t)

    companion object {
        /** Gaussian smoothing of the camera path, in seconds (prototype: σ 0.5 s), for the main camera and wider. */
        const val SIGMA_S = 0.5

        /**
         * Longest smoothing, for long lenses: the smoothing grows with the square root of the focal length over the
         * main camera's (≈ 0.75 frame widths), up to this. The focal length magnifies a hand's slow sway, and at 0.5 s
         * the virtual camera followed it (Pixel 9 Pro T2, 2026-11-22: 1.0 s took the sway left after
         * stabilizing from 37 to 25 px and 29 to 19 px; 1.5 s ran into the crop's limit on one clip).
         */
        const val MAX_SIGMA_S = 1.0

        /** The smoothing for a lens of focal length [fx] on a stream [width] pixels wide, in seconds. */
        fun sigmaSeconds(fx: Double, width: Int): Double =
            (SIGMA_S * sqrt(fx / width / 0.75)).coerceIn(SIGMA_S, MAX_SIGMA_S)

        /** How far ahead and behind the virtual camera starts following the real one near the crop's limit. */
        const val EASE_S = 0.4

        /** Angular speed (rad/s) above which smoothing loosens to follow deliberate pans without rubbery lag. */
        private const val PAN_RATE_RAD_S = 0.35

        /** Brown-Conrady radial + tangential distortion: undistorted normalized (x, y) -> distorted (out[0], out[1]). */
        internal fun distort(x: Double, y: Double, k1: Double, k2: Double, k3: Double, p1: Double, p2: Double, out: DoubleArray) {
            val r2 = x * x + y * y
            val radial = 1.0 + r2 * (k1 + r2 * (k2 + r2 * k3))
            out[0] = x * radial + 2.0 * p1 * x * y + p2 * (r2 + 2.0 * x * x)
            out[1] = y * radial + p1 * (r2 + 2.0 * y * y) + 2.0 * p2 * x * y
        }

        /** Iterative inverse of [distort] (3 fixed-point steps converge to <0.01 px for phone lenses). */
        internal fun undistort(xd: Double, yd: Double, k1: Double, k2: Double, k3: Double, p1: Double, p2: Double, out: DoubleArray) {
            var x = xd
            var y = yd
            for (iter in 0 until 4) {
                val r2 = x * x + y * y
                val radial = 1.0 + r2 * (k1 + r2 * (k2 + r2 * k3))
                val dx = 2.0 * p1 * x * y + p2 * (r2 + 2.0 * x * x)
                val dy = p1 * (r2 + 2.0 * y * y) + 2.0 * p2 * x * y
                if (radial > 0.2) {
                    x = (xd - dx) / radial
                    y = (yd - dy) / radial
                }
            }
            out[0] = x
            out[1] = y
        }

        /** Camera and encoder timestamps of one frame differ by at most this much. */
        internal const val SAME_FRAME_NS = 2_000_000L

        /**
         * The encoded frame (index into [encT]) a camera frame at [camT] shows: its own (within [SAME_FRAME_NS]), else
         * [last], the frame shown before (the recorder lost this one), or the first encoded frame before [camT] when
         * nothing was shown yet.
         */
        internal fun heldSource(encT: LongArray, camT: Long, last: Int): Int {
            val k = encT.binarySearch(camT).let { if (it >= 0) return it else -it - 1 }
            if (k < encT.size && encT[k] - camT <= SAME_FRAME_NS) return k
            if (k > 0 && camT - encT[k - 1] <= SAME_FRAME_NS) return k - 1
            return if (last >= 0) last else (k - 1).coerceAtLeast(0)
        }

        /**
         * True when the lens's optical stabilization was on and sent no lens-shift samples (Pixel 9 Pro W, T2, T3): the
         * picture then moved by only part of what the gyro says (T2, 2026-11-21: 0.57 sideways, 0.80 up/down), so the
         * plan follows [OpticalModel]'s estimate of the lens instead of the gyro alone.
         */
        fun unreadOis(data: MotionData): Boolean =
            data.frames.isNotEmpty() && data.frames.none { it.oisT.isNotEmpty() } &&
                data.frames.map { it.oisMode }.sorted()[data.frames.size / 2] == 1

        /**
         * The plan for [data], or null when it can't be stabilized (no gyro, no encoded frames, the selfie camera). A lens
         * whose optical stabilization was on without samples ([unreadOis]) is planned through [OpticalModel].
         * [gain] is the lens's picture-per-gyro scale (x, y) over its focal length (`LensProfile.motionGain`).
         */
        fun make(input: StabInput, data: MotionData, crop: Double, gain: FloatArray = floatArrayOf(1f, 1f)): StabPlan? {
            if (input.front || data.gyroT.size < 2 || data.encoded.size < 4 || data.frames.isEmpty()) return null
            val quarterTurns = ((input.sensorOrientation / 90 + input.turns) % 4 + 4) % 4
            val streamW = if (quarterTurns % 2 == 0) input.width else input.height
            val streamH = if (quarterTurns % 2 == 0) input.height else input.width
            val outStreamW = if (quarterTurns % 2 == 0) input.outWidth else input.outHeight
            val outStreamH = if (quarterTurns % 2 == 0) input.outHeight else input.outWidth
            val pixelScale = min(streamW * crop / outStreamW, streamH * crop / outStreamH)

            val frames = data.frames.associateBy { it.t }
            val validIntr = data.frames.mapNotNull { f -> f.intrinsics.takeIf { it.isNotEmpty() && it[0] > 0f } }
            if (validIntr.isEmpty() || input.activeWidth <= 0) return null
            val s = streamW.toDouble() / input.activeWidth
            fun medianAt(idx: Int, fallback: Double): Double {
                val vals = validIntr.mapNotNull { a -> a.getOrNull(idx)?.toDouble()?.takeIf { it.isFinite() && it > 0.0 } }.sorted()
                return if (vals.isEmpty()) fallback else vals[vals.size / 2] * s
            }
            val fx = medianAt(0, streamW.toDouble())
            val fy = medianAt(1, fx)
            // Use reported principal point only if it lies near the stream centre (guards against cropped sensor modes).
            val rawCx = medianAt(2, streamW / 2.0)
            val rawCy = medianAt(3, streamH / 2.0)
            val cx = if (kotlin.math.abs(rawCx - streamW / 2.0) < streamW * 0.12) rawCx else streamW / 2.0
            val cy = if (kotlin.math.abs(rawCy - streamH / 2.0) < streamH * 0.12) rawCy else streamH / 2.0

            val k1 = input.distortion.getOrNull(0)?.toDouble()?.takeIf { it.isFinite() } ?: 0.0
            val k2 = input.distortion.getOrNull(1)?.toDouble()?.takeIf { it.isFinite() } ?: 0.0
            val k3 = input.distortion.getOrNull(2)?.toDouble()?.takeIf { it.isFinite() } ?: 0.0
            val p1 = input.distortion.getOrNull(3)?.toDouble()?.takeIf { it.isFinite() } ?: 0.0
            val p2 = input.distortion.getOrNull(4)?.toDouble()?.takeIf { it.isFinite() } ?: 0.0
            val hasDistortion = k1 != 0.0 || k2 != 0.0 || k3 != 0.0 || p1 != 0.0 || p2 != 0.0

            // OIS samples, sorted by time.
            val samples = data.frames.flatMap { f -> f.oisT.indices.map { Triple(f.oisT[it], f.oisX[it], f.oisY[it]) } }
                .sortedBy { it.first }
            val oisT = LongArray(samples.size) { samples[it].first }
            val oisX = FloatArray(samples.size) { samples[it].second }
            val oisY = FloatArray(samples.size) { samples[it].third }

            // The camera's orientation (camera to world) at each gyro sample: camera rotation = (-gy, -gx, -gz) of
            // the gyro for the landscape stream, with uncalibrated gyro drift subtracted when present.
            fun unbiased(o: Int, axis: Int): Double {
                val v = data.gyro[o + axis].toDouble()
                val d = data.gyro[o + 3 + axis].toDouble()
                return if (d.isFinite()) v - d else v
            }
            val ax = gain[1].toDouble() // camera x rotation moves the picture up and down
            val ay = gain[0].toDouble()
            val n = data.gyroT.size
            val orientations = arrayOfNulls<Quat>(n)
            orientations[0] = Quat.IDENTITY
            // With an unread optical stabilization these are the picture's orientations, not the body's: the modelled
            // lens takes its share of each pitch and yaw step (roll is never stabilized optically).
            val lens = if (unreadOis(data)) OpticalModel() else null
            for (k in 1 until n) {
                val dt = (data.gyroT[k] - data.gyroT[k - 1]) * 1e-9
                val g0 = (k - 1) * 6
                val g1 = k * 6
                val wx = -(unbiased(g0, 1) + unbiased(g1, 1)) / 2.0 * ax
                val wy = -(unbiased(g0, 0) + unbiased(g1, 0)) / 2.0 * ay
                val wz = -(unbiased(g0, 2) + unbiased(g1, 2)) / 2.0
                var sx = wx * dt
                var sy = wy * dt
                if (lens != null) {
                    sx = lens.pictureStep(0, sx, dt)
                    sy = lens.pictureStep(1, sy, dt)
                }
                orientations[k] = (orientations[k - 1]!! * Quat.fromRotvec(sx, sy, wz * dt)).normalized()
            }
            val orient = orientations.requireNoNulls()

            // Encoded frames in file order, and every camera frame between the first and the last of them.
            val encT = LongArray(data.encoded.size / 2) { data.encoded[it * 2] }
            val encPts = LongArray(data.encoded.size / 2) { data.encoded[it * 2 + 1] }
            val ptsOffset = encT[0] - encPts[0]
            val camT = (frames.keys.filter { it in encT.first()..encT.last() } + encT.toList()).distinct().sorted()
            if (camT.size < 4) return null
            val sources = encT.map { frames[it] }
            fun median(v: List<Long>) = v.sorted().let { if (it.isEmpty()) 0L else it[it.size / 2] }
            val typicalExposure = median(data.frames.map { it.exposureNs }.filter { it > 0 })
            val typicalSkew = median(data.frames.map { it.skewNs }.filter { it > 0 })

            val fps = (camT.size - 1) / ((camT.last() - camT.first()) * 1e-9)
            val mids = LongArray(camT.size) { i ->
                val f = frames[camT[i]]
                camT[i] + (f?.exposureNs?.takeIf { it > 0 } ?: typicalExposure) / 2 + (f?.skewNs?.takeIf { it > 0 } ?: typicalSkew) / 2
            }
            val cm = Array(camT.size) { orientationAt(data.gyroT, orient, mids[it]) }
            val oisAt = { t: Long -> doubleArrayOf(s * interp(oisT, oisX, t), s * interp(oisT, oisY, t)) }
            val om = Array(camT.size) { oisAt(mids[it]) }
            val zooms = DoubleArray(camT.size) { data.zoomAt(camT[it]) }
            val midX = streamW / 2.0 - 0.5
            val midY = streamH / 2.0 - 0.5

            val visW = outStreamW * pixelScale
            val visH = outStreamH * pixelScale
            val border = border(streamW, streamH, visW, visH)
            val tmp = DoubleArray(2)
            fun fits(c: Quat, v: Quat, o: DoubleArray, zoom: Double): Boolean {
                val r = (c.inv() * v).matrix()
                val slack = 2.0
                for (b in border) {
                    var rx = (midX + (b[0] - midX) / zoom - cx) / fx
                    var ry = (midY + (b[1] - midY) / zoom - cy) / fy
                    if (hasDistortion) {
                        undistort(rx, ry, k1, k2, k3, p1, p2, tmp)
                        rx = tmp[0]; ry = tmp[1]
                    }
                    val dx = r[0] * rx + r[1] * ry + r[2]
                    val dy = r[3] * rx + r[4] * ry + r[5]
                    val dz = r[6] * rx + r[7] * ry + r[8]
                    if (dz <= 0) return false
                    var nx = dx / dz
                    var ny = dy / dz
                    if (hasDistortion) {
                        distort(nx, ny, k1, k2, k3, p1, p2, tmp)
                        nx = tmp[0]; ny = tmp[1]
                    }
                    val px = midX + (cx + fx * nx + o[0] - midX) * zoom
                    val py = midY + (cy + fy * ny + o[1] - midY) * zoom
                    if (px < slack || px > streamW - 1 - slack || py < slack || py > streamH - 1 - slack) return false
                }
                return true
            }
            fun alphaFor(c: Quat, v: Quat, o: DoubleArray, zoom: Double): Double {
                if (fits(c, v, o, zoom)) return 1.0
                var lo = 0.0
                var hi = 1.0
                repeat(12) {
                    val m = (lo + hi) / 2
                    if (fits(c, Quat.slerp(c, v, m), o, zoom)) lo = m else hi = m
                }
                return lo
            }

            // Pan-aware adaptive smoothing: full sigma for still/walking steadiness, blending to a faster path during
            // intentional pans so the virtual camera doesn't lag and rubber-band at pan ends.
            // Digital zoom magnifies a sway as a longer lens does.
            val sigma = sigmaSeconds(fx * zooms.sorted()[zooms.size / 2], streamW) * fps
            val slowPath = smooth(cm, sigma)
            val fastPath = smooth(cm, (sigma * 0.45).coerceAtLeast(1.5))
            val panWeight = DoubleArray(cm.size) { i ->
                val prev = cm[max(0, i - 1)]
                val next = cm[min(cm.size - 1, i + 1)]
                val dot = kotlin.math.abs(prev.dot(next)).coerceIn(0.0, 1.0)
                val dt = if (i == 0 || i == cm.size - 1) 1.0 / fps else 2.0 / fps
                val rate = (2.0 * kotlin.math.acos(dot)) / dt
                ((rate - PAN_RATE_RAD_S) / PAN_RATE_RAD_S).coerceIn(0.0, 1.0)
            }
            val smoothPanW = convolve(panWeight, gaussian((0.25 * fps).roundToInt().coerceAtLeast(1), (0.12 * fps).coerceAtLeast(1.0)))
            var v = Array(cm.size) { i -> Quat.slerp(slowPath[i], fastPath[i], smoothPanW[i].coerceIn(0.0, 1.0)) }

            // Optional horizon lock: level camera roll against the accelerometer gravity vector before edge clamping.
            if (input.horizonLock && data.accelT.size >= 4) {
                val roll = horizonRollCorrections(data.accelT, data.accel, mids, quarterTurns, fps)
                v = Array(cm.size) { i -> (v[i] * Quat.fromRotvec(0.0, 0.0, roll[i])).normalized() }
            }

            var easedShare = 0.0
            for (iteration in 0 until 3) {
                val a = DoubleArray(cm.size) { alphaFor(cm[it], v[it], om[it], zooms[it]) }
                if (a.min() >= 1.0) break
                if (iteration == 0) easedShare = a.count { it < 1.0 }.toDouble() / a.size
                // A frame that must follow the camera starts following ~0.4 s earlier and lets go slowly.
                val w = (EASE_S * fps).roundToInt().coerceAtLeast(1)
                val amin = DoubleArray(a.size) { i -> (max(0, i - w)..min(a.size - 1, i + w)).minOf { a[it] } }
                val kernel = gaussian(w, w / 2.0)
                val eased = convolve(convolve(amin, kernel).let { s1 -> DoubleArray(s1.size) { min(s1[it], a[it]) } }, kernel)
                v = Array(cm.size) { Quat.slerp(cm[it], v[it], eased[it].coerceIn(0.0, 1.0)) }
                v = smooth(v, sigma / 3)
            }
            // Last guard: never show the edge (rare small steps).
            v = Array(cm.size) { Quat.slerp(cm[it], v[it], alphaFor(cm[it], v[it], om[it], zooms[it])) }

            // Each camera frame shows its own encoded frame; one the recorder lost holds the last one shown, with the
            // last virtual camera too, so the held picture stays still. Picking the nearest encoded frame instead let
            // microsecond jitter choose the next one (18 of 29 lost frames in a Pixel 9 Pro take, 2026-12-14), which then
            // showed early under the lost slot's own virtual camera: a 47 px jump and a 20 px twitch back.
            val outputs = ArrayList<Output>(camT.size)
            for (i in camT.indices) {
                val j = heldSource(encT, camT[i], outputs.lastOrNull()?.source ?: -1)
                val prev = outputs.lastOrNull()
                val hold = prev != null && j == prev.source
                outputs += Output(j, hold = hold, ptsNs = camT[i] - ptsOffset, virtual = if (hold) prev!!.virtual else v[i])
            }
            return StabPlan(
                input, crop, pixelScale, data.gyroT, orient, oisT, oisX, oisY, s,
                fx, fy, cx, cy, k1, k2, k3, p1, p2, hasDistortion,
                outputs, sources, encPts, encT, DoubleArray(encT.size) { data.zoomAt(encT[it]) }, typicalExposure, typicalSkew, easedShare,
            )
        }

        /**
         * Estimates the per-frame roll correction (rad around camera z) that levels the horizon against the smoothed
         * accelerometer gravity vector. Fades smoothly to 0 when the camera points nearly straight up or down
         * (gimbal singularity where roll is undefined).
         */
        private fun horizonRollCorrections(
            accelT: LongArray, accel: FloatArray, mids: LongArray, quarterTurns: Int, fps: Double,
        ): DoubleArray {
            val n = mids.size
            val gx = DoubleArray(n)
            val gy = DoubleArray(n)
            val gz = DoubleArray(n)
            for (i in 0 until n) {
                val t = mids[i]
                val idx = accelT.binarySearch(t).let { if (it >= 0) it else (-it - 1).coerceIn(0, accelT.size - 1) }
                // Android TYPE_ACCELEROMETER reports upward reaction force (-g) in device coords (x right, y up, z out).
                // Stream coords are (-device y, -device x, -device z), so downward gravity g_down in stream coords is
                // (+accel.y, +accel.x, +accel.z).
                val o = idx * 3
                gx[i] = accel[o + 1].toDouble()
                gy[i] = accel[o].toDouble()
                gz[i] = accel[o + 2].toDouble()
            }
            val k = gaussian((0.5 * fps).roundToInt().coerceAtLeast(1), (0.25 * fps).coerceAtLeast(1.0))
            val sgx = convolve(gx, k)
            val sgy = convolve(gy, k)
            val sgz = convolve(gz, k)
            // Desired "down" direction in stream coordinates for the recording's orientation (quarterTurns):
            // 0 -> (0, +1), 1 -> (+1, 0), 2 -> (0, -1), 3 -> (-1, 0).
            val targetAngle = when (quarterTurns) {
                0 -> kotlin.math.PI / 2.0
                1 -> 0.0
                2 -> -kotlin.math.PI / 2.0
                else -> kotlin.math.PI
            }
            val raw = DoubleArray(n) { i ->
                val xy = kotlin.math.hypot(sgx[i], sgy[i])
                val mag = sqrt(xy * xy + sgz[i] * sgz[i])
                if (mag < 1e-3) 0.0
                else {
                    // Fade out smoothly when camera tilts > ~60 deg toward zenith/nadir.
                    val weight = ((xy / mag - 0.35) / 0.35).coerceIn(0.0, 1.0)
                    val gravAngle = kotlin.math.atan2(sgy[i], sgx[i])
                    var diff = gravAngle - targetAngle
                    while (diff > kotlin.math.PI) diff -= 2.0 * kotlin.math.PI
                    while (diff < -kotlin.math.PI) diff += 2.0 * kotlin.math.PI
                    diff.coerceIn(-0.45, 0.45) * weight
                }
            }
            return convolve(raw, k)
        }

        /** 36 points around the visible crop's edge ([visW] x [visH]), centred in stream pixels. */
        private fun border(w: Int, h: Int, visW: Double, visH: Double): List<DoubleArray> = buildList {
            val t = DoubleArray(9) { it / 8.0 }
            fun add(bx: Double, by: Double) = add(doubleArrayOf(w / 2.0 + (bx - 0.5) * visW, h / 2.0 + (by - 0.5) * visH))
            t.forEach { add(it, 0.0) }
            t.forEach { add(1.0, it) }
            t.forEach { add(1 - it, 1.0) }
            t.forEach { add(0.0, 1 - it) }
        }

        internal fun orientationAt(gyroT: LongArray, q: Array<Quat>, t: Long): Quat {
            if (t <= gyroT[0]) return q[0]
            if (t >= gyroT[gyroT.size - 1]) return q[q.size - 1]
            val i = gyroT.binarySearch(t).let { if (it >= 0) return q[it] else -it - 1 }
            val f = (t - gyroT[i - 1]).toDouble() / (gyroT[i] - gyroT[i - 1])
            return Quat.slerp(q[i - 1], q[i], f)
        }

        /** Linear interpolation of [v] at [t] (0 without samples, held at the ends). */
        internal fun interp(ts: LongArray, v: FloatArray, t: Long): Double {
            if (ts.isEmpty()) return 0.0
            if (t <= ts[0]) return v[0].toDouble()
            if (t >= ts[ts.size - 1]) return v[v.size - 1].toDouble()
            val i = ts.binarySearch(t).let { if (it >= 0) return v[it].toDouble() else -it - 1 }
            val f = (t - ts[i - 1]).toDouble() / (ts[i] - ts[i - 1])
            return v[i - 1] + (v[i] - v[i - 1]) * f
        }

        /** Gaussian average of a quaternion path ([sigma] in frames), each kept on its neighbour's hemisphere. */
        internal fun smooth(q: Array<Quat>, sigma: Double): Array<Quat> {
            val aligned = q.copyOf()
            for (i in 1 until aligned.size) if (aligned[i].dot(aligned[i - 1]) < 0) aligned[i] = -aligned[i]
            val k = gaussian((3 * sigma).roundToInt().coerceAtLeast(1), sigma)
            val w = DoubleArray(aligned.size) { aligned[it].w }
            val x = DoubleArray(aligned.size) { aligned[it].x }
            val y = DoubleArray(aligned.size) { aligned[it].y }
            val z = DoubleArray(aligned.size) { aligned[it].z }
            val sw = convolve(w, k); val sx = convolve(x, k); val sy = convolve(y, k); val sz = convolve(z, k)
            return Array(aligned.size) { Quat(sw[it], sx[it], sy[it], sz[it]).normalized() }
        }

        private fun gaussian(half: Int, sigma: Double): DoubleArray {
            val k = DoubleArray(2 * half + 1) { exp(-0.5 * ((it - half) / sigma).let { d -> d * d }) }
            val sum = k.sum()
            return DoubleArray(k.size) { k[it] / sum }
        }

        /** Same-size convolution with [k], the ends held (edge padding). */
        private fun convolve(a: DoubleArray, k: DoubleArray): DoubleArray {
            val half = k.size / 2
            return DoubleArray(a.size) { i ->
                var s = 0.0
                for (j in k.indices) s += k[j] * a[(i + j - half).coerceIn(0, a.size - 1)]
                s
            }
        }
    }
}

/**
 * The optical stabilization of a lens that doesn't report where it moved, as a spring: per axis (pitch, yaw) the lens
 * takes up [ABSORBED] of each turn of the body, up to its travel ([STROKE_RAD]), and drifts back to centre with time
 * constant [TAU_S]. The picture turns by the body's turn minus the lens's move, so a small tremor mostly stays out of
 * it while a sway or a pan, which runs the lens to its end, comes through whole. Tremor the lens took out is then not
 * "corrected" a second time (that showed a counter-shake), and the gyro still stabilizes the rest.
 *
 * Constants: a OnePlus 11 main camera's (IMX890) as measured by Fasticamera (MIT/Apache-2.0, `video-stabilization`
 * crate, `ois.rs`); not yet fitted to the Pixel 9 Pro.
 */
internal class OpticalModel {
    private val offset = DoubleArray(2)

    /** The picture's turn about axis [axis] (0 = camera x, 1 = camera y) for a body turn [body] over [dt] seconds. */
    fun pictureStep(axis: Int, body: Double, dt: Double): Double {
        val before = offset[axis]
        val after = (before * exp(-dt / TAU_S) + ABSORBED * body).coerceIn(-STROKE_RAD, STROKE_RAD)
        offset[axis] = after
        return body - (after - before)
    }

    companion object {
        /** The lens's travel, radians of body turn (~0.65 degrees). */
        const val STROKE_RAD = 0.0115

        /** How fast the lens drifts back to centre, seconds. */
        const val TAU_S = 0.35

        /** Share of a small turn the lens takes out (93%). */
        const val ABSORBED = 0.93
    }
}
