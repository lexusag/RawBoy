package app.rawboy.retouch

import android.content.Context
import android.graphics.Bitmap
import android.util.Log
import app.rawboy.auto.analysis.SceneAnalyzer
import app.rawboy.gl.PreviewImage
import com.google.mediapipe.framework.image.BitmapImageBuilder
import com.google.mediapipe.framework.image.ByteBufferExtractor
import com.google.mediapipe.tasks.components.containers.NormalizedLandmark
import com.google.mediapipe.tasks.core.BaseOptions
import com.google.mediapipe.tasks.core.Delegate
import com.google.mediapipe.tasks.vision.core.RunningMode
import com.google.mediapipe.tasks.vision.facelandmarker.FaceLandmarker
import com.google.mediapipe.tasks.vision.imagesegmenter.ImageSegmenter
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.pow
import kotlin.math.sqrt

/**
 * Where the skin is, as a 0..1 map over the whole image (display orientation),
 * plus the smoothing scale for the faces in it.
 */
class SkinMask(
    val width: Int,
    val height: Int,
    val data: FloatBuffer,
    /** Edge-aware smoothing sigma in full-resolution pixels, scaled to the face size. */
    val sigmaPx: Float,
    val hasSkin: Boolean,
    /** Estimated face diameter in full-resolution pixels (0 if no face). */
    val faceDiameterPx: Float,
    /** Face-skin confidence alone (same size as [data]); Portrait retouch. null: the skin mask stands in. */
    val face: FloatArray? = null,
    /** What Portrait retouch needs of each face found ([FaceShape]); empty if no landmarks were found. */
    val faces: List<FaceShape> = emptyList(),
    /** MediaPipe's 478-point face meshes (x, y pairs in fractions of the image), as the web keeps them: Portrait retouch
     *  builds its regions from these exactly as the web does, and falls back to [faces] without them. */
    val meshes: List<FloatArray> = emptyList(),
    /** Optional person foreground confidence (1 - background, same size as the 512 px base copy) when requested. */
    val person: FloatArray? = null,
) {
    /** Copies [data] into a plain [FloatArray] without mutating [data]'s position. */
    fun toFloatArray(): FloatArray {
        val dup = data.duplicate()
        dup.position(0)
        return FloatArray(width * height).also { dup.get(it) }
    }
}

/**
 * Finds skin with MediaPipe's selfie multiclass segmentation model (Apache 2.0):
 * categories 0 background, 1 hair, 2 body-skin, 3 face-skin, 4 clothes, 5 others.
 */
object SkinSegmenter {
    private const val TAG = "RawBoy"
    private const val MODEL = "models/selfie_multiclass_256x256.tflite"
    private const val LANDMARK_MODEL = "models/face_landmarker.task"

    // MediaPipe face mesh landmark indices (face_mesh_connections) for the features
    // that must never be smoothed or "healed": they are dark/pink shapes inside skin.
    private val RIGHT_EYE = intArrayOf(33, 7, 163, 144, 145, 153, 154, 155, 133, 246, 161, 160, 159, 158, 157, 173)
    private val LEFT_EYE = intArrayOf(263, 249, 390, 373, 374, 380, 381, 382, 362, 466, 388, 387, 386, 385, 384, 398)
    private val RIGHT_BROW = intArrayOf(46, 53, 52, 65, 55, 70, 63, 105, 66, 107)
    private val LEFT_BROW = intArrayOf(276, 283, 282, 295, 285, 300, 293, 334, 296, 336)
    private val LIPS = intArrayOf(61, 146, 91, 181, 84, 17, 314, 405, 321, 375, 291, 409, 270, 269, 267, 0, 37, 39, 40, 185)
    private val NOSTRILS = intArrayOf(64, 98, 97, 2, 326, 327, 294, 240, 460, 75, 305, 79, 309, 166, 392)

    /** Feature outlines and how far to grow them (eye corners and tear ducts sit just outside the lid line). */
    private val FEATURES = listOf(
        RIGHT_EYE to 1.6f, LEFT_EYE to 1.6f, RIGHT_BROW to 1.25f, LEFT_BROW to 1.25f, LIPS to 1.2f, NOSTRILS to 1.35f,
    )
    private const val BODY_SKIN = 2
    private const val FACE_SKIN = 3

    /**
     * The sRGB encoding to 0..255 that [toDisplayBitmap] used per pixel with Math.pow, as a table: [srgbSteps]`[k]` is
     * the smallest t of the power segment that encodes to at least k + 1, found by bisection on the very same
     * expression, so [srgb8] returns exactly what the per-pixel pow did (the segmentation input stays bit-identical).
     */
    private val srgbSteps: FloatArray by lazy(LazyThreadSafetyMode.PUBLICATION) {
        FloatArray(255) { k ->
            val target = k + 1
            var lo = SRGB_LINEAR_END.toRawBits() // power segment only: t > SRGB_LINEAR_END
            var hi = 1f.toRawBits()
            if (srgb8Pow(Float.fromBits(hi)) < target) return@FloatArray Float.POSITIVE_INFINITY
            while (hi - lo > 1) { // positive floats order like their bits
                val mid = (lo + hi) ushr 1
                if (srgb8Pow(Float.fromBits(mid)) >= target) hi = mid else lo = mid
            }
            Float.fromBits(hi)
        }
    }

    private const val SRGB_LINEAR_END = 0.0031308f

    /** The original per-pixel expression for the power segment. */
    private fun srgb8Pow(t: Float): Int {
        val e = 1.055f * t.toDouble().pow(1 / 2.4).toFloat() - 0.055f
        return (e.coerceIn(0f, 1f) * 255f + 0.5f).toInt()
    }

    private fun srgb8(t: Float): Int {
        if (t <= SRGB_LINEAR_END) return ((t * 12.92f).coerceIn(0f, 1f) * 255f + 0.5f).toInt()
        val steps = srgbSteps
        // How many steps t has passed (binary search: 8 compares instead of a pow).
        var lo = 0
        var hi = steps.size
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (steps[mid] <= t) lo = mid + 1 else hi = mid
        }
        return lo
    }

    /**
     * Both models stay loaded after first use (loading them took a few hundred ms per photo; together
     * they hold ~25 MB). MediaPipe tasks aren't thread-safe, so [segment] runs one call at a time.
     */
    private var segmenter: ImageSegmenter? = null
    private var landmarker: FaceLandmarker? = null

    private fun segmenter(context: Context): ImageSegmenter = segmenter ?: ImageSegmenter.createFromOptions(
        context.applicationContext,
        ImageSegmenter.ImageSegmenterOptions.builder()
            .setBaseOptions(BaseOptions.builder().setModelAssetPath(MODEL).setDelegate(Delegate.CPU).build())
            .setRunningMode(RunningMode.IMAGE)
            .setOutputConfidenceMasks(true)
            .setOutputCategoryMask(false)
            .build(),
    ).also { segmenter = it }

    private fun landmarker(context: Context): FaceLandmarker = landmarker ?: FaceLandmarker.createFromOptions(
        context.applicationContext,
        FaceLandmarker.FaceLandmarkerOptions.builder()
            .setBaseOptions(BaseOptions.builder().setModelAssetPath(LANDMARK_MODEL).setDelegate(Delegate.CPU).build())
            .setRunningMode(RunningMode.IMAGE)
            .setNumFaces(4)
            .setMinFaceDetectionConfidence(0.3f)
            .build(),
    ).also { landmarker = it }

    /** [image]: the small linear Rec.2020 copy of the photo; [fullWidth]/[fullHeight]: full-resolution size. */
    @Synchronized
    fun segment(context: Context, image: PreviewImage, fullWidth: Int, fullHeight: Int, includePerson: Boolean = false): SkinMask {
        val tStart = System.nanoTime()
        val w = image.width
        val h = image.height
        val (bitmap, rgb) = toDisplayBitmap(image)
        try {
            val skin = FloatArray(w * h)
            var face: FloatArray
            var person: FloatArray? = null
            var faceArea = 0.0
            var skinArea = 0.0
            segmenter(context).let { segmenter ->
                val result = segmenter.segment(BitmapImageBuilder(bitmap).build())
                val masks = result.confidenceMasks().orElse(null) ?: return empty()
                fun read(index: Int): FloatArray {
                    val mask = masks[index]
                    val buffer = ByteBufferExtractor.extract(mask).order(ByteOrder.nativeOrder()).asFloatBuffer()
                    val out = FloatArray(mask.width * mask.height)
                    buffer.position(0)
                    buffer.get(out)
                    return if (mask.width == w && mask.height == h) out else resize(out, mask.width, mask.height, w, h)
                }
                if (includePerson) {
                    val bg = read(0)
                    person = FloatArray(bg.size) { (1f - bg[it]).coerceIn(0f, 1f) }
                }
                face = read(FACE_SKIN)
                val body = read(BODY_SKIN)
                // The segmenter is kept, so free this result's native masks now.
                masks.forEach { it.close() }
                for (i in skin.indices) {
                    skin[i] = (face[i] + body[i]).coerceIn(0f, 1f)
                    // Count only confident face pixels: summed, the model's faint confidence everywhere
                    // else adds up to a "face" of about 2% of every frame.
                    if (face[i] > 0.5f) faceArea += 1.0
                    skinArea += skin[i]
                }
            }

            // Smoothing scale from the face size: ~1.2% of the face diameter.
            val scale = fullWidth.toDouble() / w
            val longEdge = max(fullWidth, fullHeight).toDouble()
            val faceDiameter = if (faceArea > 4) 2 * sqrt(faceArea / Math.PI) * scale else 0.0
            val sigma = if (faceArea > 4) {
                (0.012 * faceDiameter).coerceIn(3.0, 40.0)
            } else {
                (0.002 * longEdge).coerceIn(3.0, 40.0)
            }
            val hasSkin = skinArea > 0.002 * w * h
            val tSeg = System.nanoTime()
            if (!hasSkin) {
                // No skin in the frame: skip guided filter, face landmarker (and its ~15 MB model load), and the
                // 800 KB mask buffer. Every caller checks hasSkin before reading data.
                Log.d(TAG, "skin: segmentation ${(tSeg - tStart) / 1_000_000} ms (no skin)")
                return empty(sigma.toFloat(), faceDiameter.toFloat(), person)
            }

            // Snap the low-resolution mask to full RGB colour boundaries (hairline, brows, jaw, glasses, collars).
            val refined = Filters.guidedFilterColor(rgb, skin, w, h, radius = 4, eps = 1e-3f)
            val tGuided = System.nanoTime()

            // Cut eyes, brows, lips and nostrils out of the mask and extract 478-point FaceShapes for Portrait retouch.
            val (faceMeshes, softKeep) = detectFacialFeatures(context, bitmap, w, h)
            val faceShapes = faceMeshes.mapNotNull { FaceShape.fromMesh(it) }
            if (softKeep != null) {
                for (i in refined.indices) {
                    refined[i] *= softKeep[i]
                    face[i] *= softKeep[i]
                }
            }
            Log.d(
                TAG,
                "skin: segmentation ${(tSeg - tStart) / 1_000_000} ms, colour guided ${(tGuided - tSeg) / 1_000_000} ms, landmarks ${(System.nanoTime() - tGuided) / 1_000_000} ms, faces=${faceShapes.size}",
            )

            val buffer = ByteBuffer.allocateDirect(refined.size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
            buffer.put(refined).position(0)
            return SkinMask(w, h, buffer, sigma.toFloat(), hasSkin = true, faceDiameter.toFloat(), face = face, faces = faceShapes, meshes = faceMeshes, person = person)
        } finally {
            bitmap.recycle()
        }
    }

    /**
     * Where a person is (hair, skin, clothes, accessories: everything but the model's background), 0..1 over [image]'s
     * pixels, or null if segmentation fails. For depth maps, whose estimates see through glasses.
     */
    @Synchronized
    fun personMask(context: Context, image: PreviewImage): FloatArray? = try {
        val (bitmap, _) = toDisplayBitmap(image)
        val result = segmenter(context).segment(BitmapImageBuilder(bitmap).build())
        bitmap.recycle()
        val masks = result.confidenceMasks().orElse(null)
        masks?.let {
            val bg = masks[0]
            val buffer = ByteBufferExtractor.extract(bg).order(ByteOrder.nativeOrder()).asFloatBuffer()
            val raw = FloatArray(bg.width * bg.height).also { buffer.position(0); buffer.get(it) }
            val w = bg.width
            val h = bg.height
            masks.forEach { it.close() }
            val sized = if (w == image.width && h == image.height) raw else resize(raw, w, h, image.width, image.height)
            FloatArray(sized.size) { (1f - sized[it]).coerceIn(0f, 1f) }
        }
    } catch (t: Throwable) {
        // MediaPipe failures can be Errors (see CLAUDE.md): fail softly.
        Log.w(TAG, "person mask", t)
        null
    }

    /** The 478-point meshes of the faces in [image] alone (x, y in fractions of it), without looking for skin: for finding faces. */
    @Synchronized
    fun meshes(context: Context, image: PreviewImage): List<FloatArray> {
        val bitmap = toDisplayBitmap(image).first
        try {
            return landmarker(context).detect(BitmapImageBuilder(bitmap).build()).faceLandmarks().map(::meshOf)
        } finally {
            bitmap.recycle()
        }
    }

    private fun meshOf(face: List<NormalizedLandmark>) = FloatArray(face.size * 2) { i -> face[i / 2].let { if (i % 2 == 0) it.x() else it.y() } }

    /** [image] (the small linear Rec.2020 copy) as an ordinary-looking sRGB bitmap, as the models see it. */
    fun displayBitmap(image: PreviewImage): Bitmap = toDisplayBitmap(image).first

    /**
     * Finds 478-point face meshes for Portrait retouch regions ([FaceShape]) and a soft exclusion map zeroing
     * eyes, brows, lips and nostrils. Faces the landmarker can't find are left as they are.
     */
    private fun detectFacialFeatures(context: Context, image: Bitmap, w: Int, h: Int): Pair<List<FloatArray>, FloatArray?> {
        val faces = landmarker(context).detect(BitmapImageBuilder(image).build()).faceLandmarks()
        Log.d(TAG, "Face landmarker: ${faces.size} face(s); protecting eyes, brows, lips, nostrils")
        if (faces.isEmpty()) return emptyList<FloatArray>() to null
        val keep = FloatArray(w * h) { 1f }
        val meshes = ArrayList<FloatArray>(faces.size)
        for (face in faces) {
            meshes.add(meshOf(face))
            for ((indices, grow) in FEATURES) {
                val xs = FloatArray(indices.size) { face[indices[it]].x() * w }
                val ys = FloatArray(indices.size) { face[indices[it]].y() * h }
                val cx = xs.average().toFloat()
                val cy = ys.average().toFloat()
                for (i in xs.indices) {
                    xs[i] = cx + (xs[i] - cx) * grow
                    ys[i] = cy + (ys[i] - cy) * grow
                }
                fillConvexHull(xs, ys, keep, w, h)
            }
        }
        // Soften the cut so smoothing fades out instead of stopping at a hard line.
        return meshes to Filters.box(keep, w, h, 1)
    }

    /** Sets [keep] to 0 inside the convex hull of the points. */
    private fun fillConvexHull(xs: FloatArray, ys: FloatArray, keep: FloatArray, w: Int, h: Int) {
        // Monotone chain hull.
        val pts = xs.indices.sortedWith(compareBy({ xs[it] }, { ys[it] }))
        fun cross(o: Int, a: Int, b: Int) = (xs[a] - xs[o]) * (ys[b] - ys[o]) - (ys[a] - ys[o]) * (xs[b] - xs[o])
        val hull = ArrayList<Int>()
        for (p in pts) {
            while (hull.size >= 2 && cross(hull[hull.size - 2], hull[hull.size - 1], p) <= 0) hull.removeAt(hull.size - 1)
            hull.add(p)
        }
        val lower = hull.size + 1
        for (p in pts.reversed()) {
            while (hull.size >= lower && cross(hull[hull.size - 2], hull[hull.size - 1], p) <= 0) hull.removeAt(hull.size - 1)
            hull.add(p)
        }
        hull.removeAt(hull.size - 1)
        if (hull.size < 3) return
        val minX = hull.minOf { xs[it] }.toInt().coerceIn(0, w - 1)
        val maxX = hull.maxOf { xs[it] }.toInt().coerceIn(0, w - 1)
        val minY = hull.minOf { ys[it] }.toInt().coerceIn(0, h - 1)
        val maxY = hull.maxOf { ys[it] }.toInt().coerceIn(0, h - 1)
        for (y in minY..maxY) {
            for (x in minX..maxX) {
                val px = x + 0.5f
                val py = y + 0.5f
                // Inside a convex polygon = on the same side of every edge (either winding).
                var pos = false
                var neg = false
                for (k in hull.indices) {
                    val a = hull[k]
                    val b = hull[(k + 1) % hull.size]
                    val c = (xs[b] - xs[a]) * (py - ys[a]) - (ys[b] - ys[a]) * (px - xs[a])
                    if (c > 0) pos = true else if (c < 0) neg = true
                }
                if (!(pos && neg)) keep[y * w + x] = 0f
            }
        }
    }

    private fun empty(sigmaPx: Float = 3f, faceDiameterPx: Float = 0f, person: FloatArray? = null) = SkinMask(
        1, 1, ByteBuffer.allocateDirect(4).order(ByteOrder.nativeOrder()).asFloatBuffer(), sigmaPx, false, faceDiameterPx,
        person = person,
    )

    /** Linear Rec.2020 half floats -> an ordinary-looking sRGB bitmap for the model, plus interleaved 0..1 sRGB floats. */
    private fun toDisplayBitmap(image: PreviewImage): Pair<Bitmap, FloatArray> {
        val w = image.width
        val h = image.height
        val n = w * h
        val halves = image.pixels.duplicate().order(ByteOrder.nativeOrder()).asShortBuffer()
        halves.position(0)
        val row = ShortArray(w * 3)
        val rgb = FloatArray(n * 3)
        var logSum = 0.0
        var dst = 0
        for (y in 0 until h) {
            halves.get(row)
            var src = 0
            for (x in 0 until w) {
                val r = SceneAnalyzer.halfToFloat(row[src])
                val g = SceneAnalyzer.halfToFloat(row[src + 1])
                val b = SceneAnalyzer.halfToFloat(row[src + 2])
                src += 3
                // Rec.2020 -> Rec.709/sRGB primaries
                rgb[dst] = 1.6605f * r - 0.5876f * g - 0.0728f * b
                rgb[dst + 1] = -0.1246f * r + 1.1329f * g - 0.0083f * b
                rgb[dst + 2] = -0.0182f * r - 0.1006f * g + 1.1187f * b
                dst += 3
                logSum += ln(max(0.2627 * r + 0.6780 * g + 0.0593 * b, 1e-5))
            }
        }
        // Auto exposure: put the log-average at middle grey, then a soft shoulder.
        val k = (0.18 / exp(logSum / n)).toFloat()
        val pixels = IntArray(n)
        val srgb = FloatArray(n * 3)
        var j = 0
        for (i in 0 until n) {
            val vr = max(rgb[j], 0f) * k
            val vg = max(rgb[j + 1], 0f) * k
            val vb = max(rgb[j + 2], 0f) * k
            val r8 = srgb8((vr / (1f + vr)) * 1.6f)
            val g8 = srgb8((vg / (1f + vg)) * 1.6f)
            val b8 = srgb8((vb / (1f + vb)) * 1.6f)
            pixels[i] = (0xff shl 24) or (r8 shl 16) or (g8 shl 8) or b8
            srgb[j] = r8 / 255f
            srgb[j + 1] = g8 / 255f
            srgb[j + 2] = b8 / 255f
            j += 3
        }
        val bitmap = Bitmap.createBitmap(pixels, w, h, Bitmap.Config.ARGB_8888)
        return bitmap to srgb
    }

    private fun resize(src: FloatArray, sw: Int, sh: Int, dw: Int, dh: Int): FloatArray {
        val out = FloatArray(dw * dh)
        for (y in 0 until dh) {
            val fy = ((y + 0.5f) * sh / dh - 0.5f).coerceIn(0f, sh - 1f)
            val y0 = fy.toInt().coerceAtMost(sh - 2).coerceAtLeast(0)
            val ty = fy - y0
            for (x in 0 until dw) {
                val fx = ((x + 0.5f) * sw / dw - 0.5f).coerceIn(0f, sw - 1f)
                val x0 = fx.toInt().coerceAtMost(sw - 2).coerceAtLeast(0)
                val tx = fx - x0
                val y1 = (y0 + 1).coerceAtMost(sh - 1)
                val x1 = (x0 + 1).coerceAtMost(sw - 1)
                val top = src[y0 * sw + x0] * (1 - tx) + src[y0 * sw + x1] * tx
                val bottom = src[y1 * sw + x0] * (1 - tx) + src[y1 * sw + x1] * tx
                out[y * dw + x] = top * (1 - ty) + bottom * ty
            }
        }
        return out
    }
}
