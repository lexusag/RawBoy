package app.rawboy.track

import android.content.Context
import android.graphics.Bitmap
import android.os.Process
import android.util.Log
import com.google.mediapipe.framework.image.BitmapImageBuilder
import com.google.mediapipe.tasks.core.BaseOptions
import com.google.mediapipe.tasks.core.Delegate
import com.google.mediapipe.tasks.vision.core.RunningMode
import com.google.mediapipe.tasks.vision.objectdetector.ObjectDetector
import com.google.mediapipe.tasks.vision.poselandmarker.PoseLandmarker
import java.util.Locale
import java.util.concurrent.TimeUnit
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.LinkedBlockingQueue
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/**
 * People and animals in the subject tracker's grey copies, with two of MediaPipe's models (Apache 2.0): EfficientDet-Lite0
 * for the figures, and Pose Landmarker lite, on one person's part of the copy, for where the head is: from behind too, and
 * with the face covered. The grey 320 px copy is enough for both (compared with colour and 640 px on sample pictures);
 * a person under about a third of the picture's height may be missed. An animal's head isn't told.
 *
 * Only the camera apps carry the models (`engine/src/camera/assets`); without them nothing is found. The models load at
 * the first look and stay (~30 MB) until [close]. [looks] is the one thread everything here runs on.
 */
class SubjectFinder(context: Context) : FigureFinder {
    private val app = context.applicationContext

    /** The finder's own thread, gone while it isn't used. Below the camera's, but not a background one (small cores only). */
    val looks = ThreadPoolExecutor(1, 1, 30, TimeUnit.SECONDS, LinkedBlockingQueue()) { r ->
        Thread({
            Process.setThreadPriority(Process.THREAD_PRIORITY_DEFAULT + 4)
            r.run()
        }, "RawBoy-subjects")
    }.apply { allowCoreThreadTimeOut(true) }

    private var detector: ObjectDetector? = null
    private var pose: PoseLandmarker? = null
    /** The models can't be used here (missing, or MediaPipe refused): not tried again. */
    private var broken = false
    private var lookCount = 0
    private var lookNs = 0L

    /** Loads the models ahead of the first look, which would otherwise wait a few hundred ms for them. */
    fun warmUp() = looks.execute { load() }

    /** Lets go of the models; the next look loads them again. */
    fun close() = looks.execute {
        runCatching { detector?.close() }
        runCatching { pose?.close() }
        detector = null
        pose = null
    }

    private fun load(): Boolean {
        if (broken) return false
        if (detector != null && pose != null) return true
        val started = System.nanoTime()
        try {
            if (detector == null) {
                detector = ObjectDetector.createFromOptions(
                    app,
                    ObjectDetector.ObjectDetectorOptions.builder()
                        .setBaseOptions(base(DETECTOR))
                        .setRunningMode(RunningMode.IMAGE)
                        .setMaxResults(MAX_FIGURES)
                        .setScoreThreshold(TOLD_SCORE)
                        .setCategoryAllowlist(listOf(PERSON) + ANIMALS)
                        .build(),
                )
            }
            if (pose == null) {
                pose = PoseLandmarker.createFromOptions(
                    app,
                    PoseLandmarker.PoseLandmarkerOptions.builder()
                        .setBaseOptions(base(POSE))
                        .setRunningMode(RunningMode.IMAGE)
                        .setNumPoses(1)
                        .setMinPoseDetectionConfidence(MIN_POSE)
                        .build(),
                )
            }
        } catch (t: Throwable) {
            // MediaPipe also throws Errors (a native library that doesn't load).
            broken = true
            Log.w(TAG, "people and animals can't be looked for", t)
            return false
        }
        Log.i(TAG, "models loaded in %d ms".format((System.nanoTime() - started) / 1_000_000))
        return true
    }

    private fun base(model: String) = BaseOptions.builder().setModelAssetPath(model).setDelegate(Delegate.CPU).build()

    override fun figures(frame: LumaFrame, around: Box?): List<Figure> {
        if (!load()) return emptyList()
        val started = System.nanoTime()
        val upright = Upright(frame)
        // The part of the picture around a place, enlarged: a figure a third of the picture's height was found twice as often.
        val near = around?.turned(frame.degrees)
        val side = max(PART * max(upright.width, upright.height), near?.let { max(it.width * upright.width, it.height * upright.height) * PART_MARGIN } ?: 0f)
        val part = near != null && side < WHOLE * max(upright.width, upright.height)
        val left = if (part) near!!.x * upright.width - side / 2f else 0f
        val top = if (part) near!!.y * upright.height - side / 2f else 0f
        val size = if (part) side / PART_SIDE else 1f
        var best = 0f
        val found = try {
            val image = BitmapImageBuilder(if (part) upright.part(left, top, side, PART_SIDE) else upright.whole()).build()
            image.use { detector!!.detect(it) }.detections().mapNotNull { d ->
                val c = d.categories().firstOrNull() ?: return@mapNotNull null
                best = max(best, c.score())
                if (c.score() < MIN_SCORE) return@mapNotNull null
                val b = d.boundingBox()
                val box = Box(
                    ((left + b.left * size) / upright.width).coerceIn(0f, 1f), ((top + b.top * size) / upright.height).coerceIn(0f, 1f),
                    ((left + b.right * size) / upright.width).coerceIn(0f, 1f), ((top + b.bottom * size) / upright.height).coerceIn(0f, 1f),
                )
                val person = c.categoryName() == PERSON
                val aim = if (person) FigureHead.guess(box, upright.width, upright.height) else box
                Figure(
                    if (person) Figure.Kind.PERSON else Figure.Kind.ANIMAL,
                    box.turned(-frame.degrees), aim.turned(-frame.degrees), c.score(),
                )
            }
        } catch (t: Throwable) {
            Log.w(TAG, "looking for people and animals failed", t)
            emptyList()
        }
        count(System.nanoTime() - started)
        Log.d(TAG, "${found.size} found${if (part) " in a part" else ""}, best %.2f of at least %.2f%s".format(Locale.ROOT, best, MIN_SCORE, if (upright.dark) ", dark" else ""))
        return found
    }

    override fun head(frame: LumaFrame, figure: Figure): Box? {
        if (!load()) return null
        val started = System.nanoTime()
        val upright = Upright(frame)
        val box = figure.box.turned(frame.degrees)
        val w = box.width * upright.width
        val h = box.height * upright.height
        val side = max(w, h) * POSE_MARGIN
        val left = box.x * upright.width - side / 2f
        val top = box.y * upright.height - side / 2f
        return try {
            val image = BitmapImageBuilder(upright.part(left, top, side, POSE_SIDE)).build()
            val body = image.use { pose!!.detect(it) }.landmarks().firstOrNull() ?: return null
            val points = body.map { left + it.x() * side to top + it.y() * side }
            val head = FigureHead.of(points, box, upright.width, upright.height)
            Log.d(TAG, "figure %.2f-%.2f, %.2f-%.2f; nose %.2f, %.2f; shoulders %.2f, %.2f; head %s".format(
                Locale.ROOT, box.left, box.right, box.top, box.bottom,
                points[0].first / upright.width, points[0].second / upright.height,
                (points[11].second) / upright.height, points[12].second / upright.height,
                head?.let { "%.2f, %.2f".format(Locale.ROOT, it.x, it.y) } ?: "not there",
            ))
            head?.turned(-frame.degrees)
        } catch (t: Throwable) {
            Log.w(TAG, "looking for the head failed", t)
            null
        } finally {
            lookNs += System.nanoTime() - started
        }
    }

    /** What the looks cost, now and then, for the log. */
    private fun count(ns: Long) {
        lookNs += ns
        if (++lookCount % LOG_EVERY != 0) return
        Log.i(TAG, "a look takes %.0f ms".format(lookNs / 1e6 / LOG_EVERY))
        lookNs = 0
    }

    /** The copy turned upright by gravity: the models miss people lying on their side. In the dark its levels are stretched. */
    private class Upright(private val frame: LumaFrame) {
        private val turned = frame.degrees % 180 != 0
        val width = if (turned) frame.height else frame.width
        val height = if (turned) frame.width else frame.height
        val dark get() = levels != null
        private val levels = DarkLevels.of(frame.luma, frame.width * frame.height)

        private fun grey(x: Int, y: Int): Int {
            if (x !in 0 until width || y !in 0 until height) return 0
            val w = frame.width
            val h = frame.height
            val at = when (Math.floorMod(frame.degrees, 360)) {
                90 -> (h - 1 - x) * w + y
                180 -> (h - 1 - y) * w + (w - 1 - x)
                270 -> x * w + (w - 1 - y)
                else -> y * w + x
            }
            val v = frame.luma[at].toInt() and 0xFF
            return levels?.get(v) ?: v
        }

        fun whole(): Bitmap = bitmap(width, height) { x, y -> grey(x, y) }

        /** The [side] px square from ([left], [top]) at [out] px a side, black past the picture. */
        fun part(left: Float, top: Float, side: Float, out: Int): Bitmap {
            val step = side / out
            return bitmap(out, out) { i, j ->
                val fx = left + (i + 0.5f) * step - 0.5f
                val fy = top + (j + 0.5f) * step - 0.5f
                val x = floor(fx).toInt()
                val y = floor(fy).toInt()
                val tx = fx - x
                val ty = fy - y
                val upper = grey(x, y) * (1 - tx) + grey(x + 1, y) * tx
                val lower = grey(x, y + 1) * (1 - tx) + grey(x + 1, y + 1) * tx
                (upper * (1 - ty) + lower * ty).toInt()
            }
        }

        private inline fun bitmap(w: Int, h: Int, grey: (Int, Int) -> Int): Bitmap {
            val pixels = IntArray(w * h)
            for (y in 0 until h) for (x in 0 until w) pixels[y * w + x] = 0xFF000000.toInt() or grey(x, y) * 0x010101
            return Bitmap.createBitmap(pixels, w, h, Bitmap.Config.ARGB_8888)
        }
    }

    companion object {
        private const val TAG = "RawBoySubjects"
        private const val DETECTOR = "models/efficientdet_lite0_int8.tflite"
        private const val POSE = "models/pose_landmarker_lite.task"
        private const val PERSON = "person"
        private val ANIMALS = listOf("cat", "dog", "bird", "horse", "sheep", "cow", "elephant", "bear", "zebra", "giraffe")
        private const val MAX_FIGURES = 10
        private const val MIN_SCORE = 0.35f
        /** Also asked for, only for the log. */
        private const val TOLD_SCORE = 0.15f
        private const val MIN_POSE = 0.4f
        /** The square shown to the pose model against the figure's long side, and its size, px. */
        private const val POSE_MARGIN = 1.25f
        private const val POSE_SIDE = 256
        private const val LOG_EVERY = 10
        /** A part of the picture that is looked at larger: its least share of the long side, against a figure's, and its size, px. */
        private const val PART = 0.5f
        private const val PART_MARGIN = 2f
        private const val PART_SIDE = 320
        /** From this share on the whole picture does. */
        private const val WHOLE = 0.85f
    }
}

/**
 * A dark copy's levels stretched over the whole range: in a dim room everything sits in the lowest few, and the detector
 * found 5 of 16 test figures instead of 12. A normally bright copy stays as it is: stretched, it was found no better.
 */
internal object DarkLevels {
    /** Its brightest parts below this: dark. */
    private const val DARK = 64
    private const val MOST = 8f

    /** What each level becomes, or null to leave the copy as it is. */
    fun of(luma: ByteArray, count: Int): IntArray? {
        val counts = IntArray(256)
        for (i in 0 until count) counts[luma[i].toInt() and 0xFF]++
        val low = level(counts, count / 100)
        val high = level(counts, count - count / 100 - 1)
        if (high >= DARK) return null
        val k = min(255f / max(1, high - low), MOST)
        return IntArray(256) { ((it - low) * k).toInt().coerceIn(0, 255) }
    }

    /** The level of the [n]th darkest pixel. */
    private fun level(counts: IntArray, n: Int): Int {
        var seen = 0
        for (v in counts.indices) {
            seen += counts[v]
            if (seen > n) return v
        }
        return 255
    }
}

/** Where a person's head is: from the pose's points, or guessed from the figure. Boxes are fractions of the upright picture. */
internal object FigureHead {
    // MediaPipe's pose points.
    private const val NOSE = 0
    private const val LEFT_EYE = 2
    private const val RIGHT_EYE = 5
    private const val LEFT_EAR = 7
    private const val RIGHT_EAR = 8
    private const val LEFT_SHOULDER = 11
    private const val RIGHT_SHOULDER = 12

    /** [points]: the pose's, in px of the [width] x [height] picture. Null when they are off the figure [box]. */
    fun of(points: List<Pair<Float, Float>>, box: Box, width: Int, height: Int): Box? {
        if (points.size <= RIGHT_SHOULDER) return null
        val face = listOf(NOSE, LEFT_EYE, RIGHT_EYE, LEFT_EAR, RIGHT_EAR).map { points[it] }
        val x = face.map { it.first }.average().toFloat()
        val y = face.map { it.second }.average().toFloat()
        if (!box.grown(OFF_BOX).holds(x / width, y / height)) return null
        val ears = hypot(points[LEFT_EAR].first - points[RIGHT_EAR].first, points[LEFT_EAR].second - points[RIGHT_EAR].second)
        val neckX = (points[LEFT_SHOULDER].first + points[RIGHT_SHOULDER].first) / 2f
        val neckY = (points[LEFT_SHOULDER].second + points[RIGHT_SHOULDER].second) / 2f
        val side = max(ears * EARS, hypot(x - neckX, y - neckY) * NECK)
            .coerceIn(MIN_SIDE, max(MIN_SIDE, min(box.width * width, box.height * height)))
        return Box.around(x / width, y / height, side / width, side / height)
    }

    /** At the top of the figure's middle: about a seventh of a standing person, more of one seen in part. */
    fun guess(box: Box, width: Int, height: Int): Box {
        val w = box.width * width
        val h = box.height * height
        val side = min(max(h / 7f, w * 0.35f), min(w, h))
        return Box.around(box.x, box.top + side * 0.6f / height, side / width, side / height)
    }

    private const val OFF_BOX = 0.15f
    /** A face's width against the distance between the ears, and from the shoulders to the middle of the face. */
    private const val EARS = 1.35f
    private const val NECK = 0.95f
    private const val MIN_SIDE = 6f
}
