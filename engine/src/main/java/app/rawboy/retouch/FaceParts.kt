package app.rawboy.retouch

import app.rawboy.auto.analysis.SceneAnalyzer
import app.rawboy.develop.FaceBox
import app.rawboy.develop.FacePlace
import app.rawboy.gl.PixelRect
import app.rawboy.gl.PreviewImage
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

/** A small mask (0..1) and the part of the picture it covers, in the preview's pixels. */
internal class MaskPatch(val rect: PixelRect, val width: Int, val height: Int, val data: FloatArray)

/** The white and the iris of an open eye, over the same part of the picture. */
internal class EyeMasks(val whites: MaskPatch, val iris: MaskPatch)

/** What one face's settings act on (port of iOS `FaceMasks`). A part that can't be told in the photo is missing, and its sliders have nothing to do. */
internal class FaceMasks(
    val id: Int,
    /** This face's skin only: no neck, no other faces; eyes, brows, lips and nostrils are left out. */
    val skin: MaskPatch,
    /** Up to two: a closed, covered or turned away eye is missing. */
    val eyes: List<EyeMasks>,
    /** null: the mouth is closed. */
    val teeth: MaskPatch?,
    /** MediaPipe's points, x and y in pixels of the preview; empty when it found none (a profile). */
    val mesh: FloatArray,
    /** The skin's middle colour, linear. */
    val tone: FloatArray,
    val sigmaPx: Float,
    val faceDiameterPx: Float,
) {
    /** This face as a [SkinMask] over the skin's part of the picture alone, for [PortraitRetouch.analyze] with the same cut. */
    fun engineMask(): SkinMask {
        val r = skin.rect
        val points = FloatArray(mesh.size) { i -> if (i % 2 == 0) (mesh[i] - r.x) / r.width else (mesh[i] - r.y) / r.height }
        val buffer = ByteBuffer.allocateDirect(skin.data.size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
        buffer.put(skin.data).position(0)
        return SkinMask(
            skin.width, skin.height, buffer, sigmaPx, skin.data.any { it > 0.5f }, faceDiameterPx, face = skin.data,
            faces = listOfNotNull(if (points.isEmpty()) null else FaceShape.fromMesh(points)),
            meshes = if (points.isEmpty()) emptyList() else listOf(points),
        )
    }
}

/** Linear Rec.2020 pixels as floats, three a pixel. */
internal class FacePixels(val width: Int, val height: Int, val rgb: FloatArray) {
    fun light(i: Int): Float = FaceParts.luminance(rgb[i * 3], rgb[i * 3 + 1], rgb[i * 3 + 2])

    /** [fullWidth] x [fullHeight]: of the whole photo's pixels it covers. */
    fun image(fullWidth: Int, fullHeight: Int): PreviewImage {
        val out = ByteBuffer.allocateDirect(rgb.size * 2).order(ByteOrder.nativeOrder())
        val halves = out.asShortBuffer()
        for (v in rgb) halves.put(PortraitRetouch.floatToHalf(v))
        return PreviewImage(width, height, out, fullWidth, fullHeight)
    }
}

/** Cutting a face out of the preview. */
internal object FaceCrop {
    /** Side of the cut / long side of the face's box: the model wants some hair and neck around the face. */
    private const val MARGIN = 2.15

    /** The square around a face in pixels of a [w] x [h] picture, moved, never squeezed, to stay inside it. */
    fun square(place: FacePlace, w: Int, h: Int): PixelRect {
        val box = place.box
        val span = max(box.width * w, box.height * h)
        val side = (span * MARGIN).roundToInt().coerceAtLeast(16).coerceAtMost(min(w, h))
        // A little higher than the box, which starts at the brows: the forehead belongs to the face.
        val x = box.midX * w + 0.08 * span * place.upX - side / 2.0
        val y = box.midY * h + 0.08 * span * place.upY - side / 2.0
        return PixelRect(x.roundToInt().coerceIn(0, w - side), y.roundToInt().coerceIn(0, h - side), side, side)
    }

    /** A square map of [side] with [channels] values a pixel, turned clockwise by [turns] quarters. */
    fun turned(v: FloatArray, side: Int, turns: Int, channels: Int = 1): FloatArray {
        if (turns % 4 == 0) return v
        val end = side - 1
        val out = FloatArray(v.size)
        for (y in 0 until side) for (x in 0 until side) {
            val from = when (turns % 4) {
                1 -> (end - x) * side + y
                2 -> (end - y) * side + end - x
                else -> x * side + end - y
            }
            for (c in 0 until channels) out[(y * side + x) * channels + c] = v[from * channels + c]
        }
        return out
    }

    /** The same turn for points: x and y in fractions of the square. */
    fun turnedPoints(points: FloatArray, turns: Int): FloatArray {
        val out = points.copyOf()
        for (i in points.indices step 2) {
            val x = points[i]
            val y = points[i + 1]
            when (turns % 4) {
                1 -> { out[i] = 1 - y; out[i + 1] = x }
                2 -> { out[i] = 1 - x; out[i + 1] = 1 - y }
                3 -> { out[i] = y; out[i + 1] = 1 - x }
            }
        }
        return out
    }

    /** [r] of [image] resampled to [width] x [height] (a tent as wide as the step, so smaller copies don't alias). */
    fun cut(image: PreviewImage, r: PixelRect, width: Int, height: Int): FacePixels {
        val xs = Weights(r.width, width)
        val ys = Weights(r.height, height)
        val src = image.pixels.duplicate().order(ByteOrder.nativeOrder()).asShortBuffer()
        val line = ShortArray(r.width * 3)
        val rows = FloatArray(width * r.height * 3)
        for (y in 0 until r.height) {
            src.position(((r.y + y) * image.width + r.x) * 3)
            src.get(line)
            for (x in 0 until width) {
                var red = 0f
                var green = 0f
                var blue = 0f
                for (k in 0 until xs.count[x]) {
                    val w = xs.weights[x * xs.most + k]
                    val i = (xs.first[x] + k) * 3
                    red += w * SceneAnalyzer.halfToFloat(line[i])
                    green += w * SceneAnalyzer.halfToFloat(line[i + 1])
                    blue += w * SceneAnalyzer.halfToFloat(line[i + 2])
                }
                val o = (y * width + x) * 3
                rows[o] = red
                rows[o + 1] = green
                rows[o + 2] = blue
            }
        }
        val out = FloatArray(width * height * 3)
        val n = width * 3
        for (y in 0 until height) for (k in 0 until ys.count[y]) {
            val w = ys.weights[y * ys.most + k]
            val from = (ys.first[y] + k) * n
            for (x in 0 until n) out[y * n + x] += w * rows[from + x]
        }
        return FacePixels(width, height, out)
    }

    private class Weights(from: Int, to: Int) {
        private val step = from.toFloat() / to
        private val reach = max(step, 1f)
        val most = ceil(2 * reach).toInt() + 1
        val first = IntArray(to)
        val count = IntArray(to)
        val weights = FloatArray(to * most)

        init {
            for (i in 0 until to) {
                val c = (i + 0.5f) * step - 0.5f
                val a = max(ceil(c - reach).toInt(), 0)
                val b = max(min(floor(c + reach).toInt(), from - 1), a)
                first[i] = a
                count[i] = min(b - a + 1, most)
                var sum = 0f
                for (k in 0 until count[i]) sum += max(1 - abs(a + k - c) / reach, 0f).also { weights[i * most + k] = it }
                if (sum > 0) for (k in 0 until count[i]) weights[i * most + k] /= sum else weights[i * most] = 1f
            }
        }
    }
}

/** From a face's points and pixels to its masks (port of iOS `FaceParts`). Pure, so that it can be tested without a model. */
internal object FaceParts {
    // Points of MediaPipe's face mesh, each outline in order around the shape.
    val RIGHT_EYE = intArrayOf(33, 7, 163, 144, 145, 153, 154, 155, 133, 173, 157, 158, 159, 160, 161, 246)
    val LEFT_EYE = intArrayOf(263, 249, 390, 373, 374, 380, 381, 382, 362, 398, 384, 385, 386, 387, 388, 466)
    private val INNER_LIPS = intArrayOf(78, 191, 80, 81, 82, 13, 312, 311, 310, 415, 308, 324, 318, 402, 317, 14, 87, 178, 88, 95)

    /** Centre and four points on the rim of each iris. */
    private val IRISES = listOf(intArrayOf(468, 469, 470, 471, 472), intArrayOf(473, 474, 475, 476, 477))
    const val MESH = 478 * 2

    /** Below these gaps (of the shape's width) an eye or a mouth counts as closed. */
    private const val CLOSED_EYE = 0.12f
    private const val CLOSED_MOUTH = 0.085f

    /** Smaller than this in the preview there is nothing to work on. */
    private const val SMALLEST_EYE = 6f

    class P(val x: Float, val y: Float)

    fun luminance(r: Float, g: Float, b: Float): Float = 0.2627f * r + 0.6780f * g + 0.0593f * b
    fun luminance(c: FloatArray): Float = luminance(c[0], c[1], c[2])
    fun smoothstep(a: Float, b: Float, x: Float): Float = PortraitRetouch.smoothstep(a, b, x)
    private fun away(a: P, b: P) = hypot(a.x - b.x, a.y - b.y)

    // ---- Whose skin ----

    /** How far [x], [y] is from a face, 1 at about its outline; all in the same pixels. */
    fun distance(x: Double, y: Double, face: FacePlace): Float {
        // The box ends at the brows; the face goes on above it.
        val b = face.box
        val hw = b.width * if (face.turns % 2 == 0) 0.5 else 0.65
        val hh = b.height * if (face.turns % 2 == 0) 0.65 else 0.5
        val dx = (x - b.midX - face.upX * b.width * 0.12) / hw
        val dy = (y - b.midY - face.upY * b.height * 0.12) / hh
        return sqrt(dx * dx + dy * dy).toFloat()
    }

    /** 1 on the skin of [face], 0 on that of [others]; between two faces the shares add up to 1. */
    fun share(x: Double, y: Double, face: FacePlace, others: List<FacePlace>): Float {
        val own = distance(x, y, face)
        var share = 1 - smoothstep(1.5f, 1.8f, own)
        for (o in others) if (share > 0) share *= smoothstep(-0.08f, 0.08f, distance(x, y, o) - own)
        return share
    }

    // ---- From a mesh to a face ----

    /** Where the face with [mesh] (x, y in pixels) is in a picture [w] x [h]. The box is from the brows to the chin, as Apple's detector draws it. */
    fun place(mesh: FloatArray, w: Int, h: Int): FacePlace? {
        if (mesh.size < 468 * 2) return null
        fun at(i: Int) = P(mesh[i * 2], mesh[i * 2 + 1])
        val top = at(10)
        val chin = at(152)
        val long = max(away(top, chin), 1f)
        val ux = (top.x - chin.x) / long
        val uy = (top.y - chin.y) / long
        val turns = Math.floorMod((Math.toDegrees(kotlin.math.atan2(ux.toDouble(), -uy.toDouble())) / 90).roundToInt(), 4)
        val brow = (at(105).let { it.x * ux + it.y * uy } + at(334).let { it.x * ux + it.y * uy }) / 2
        var x0 = Float.MAX_VALUE
        var y0 = Float.MAX_VALUE
        var x1 = -Float.MAX_VALUE
        var y1 = -Float.MAX_VALUE
        for (i in 0 until 468) {
            val p = at(i)
            if (p.x * ux + p.y * uy > brow + 0.03f * long) continue
            x0 = min(x0, p.x)
            x1 = max(x1, p.x)
            y0 = min(y0, p.y)
            y1 = max(y1, p.y)
        }
        val l = max(x0, 0f).toDouble() / w
        val t = max(y0, 0f).toDouble() / h
        val box = FaceBox(l, t, min(x1.toDouble() / w, 1.0) - l, min(y1.toDouble() / h, 1.0) - t)
        return if (box.width > 0 && box.height > 0) FacePlace(box, turns) else null
    }

    /** Of the [meshes] (fractions of a [side] px cut) the one that lies on [box] (pixels): a neighbour may be in the cut too. */
    fun mesh(box: FaceBox, meshes: List<FloatArray>, side: Int): FloatArray? {
        val span = max(box.width, box.height)
        return meshes.filter { it.size >= MESH }.map { m ->
            val b = place(FloatArray(m.size) { m[it] * side }, side, side)?.box ?: return@map m to Double.MAX_VALUE
            m to hypot((b.midX * side - box.midX), (b.midY * side - box.midY)) / span
        }.minByOrNull { it.second }?.takeIf { it.second < 0.4 }?.first
    }

    // ---- Shapes ----

    private fun points(mesh: FloatArray, indices: IntArray): List<P> = indices.map { P(mesh[it * 2], mesh[it * 2 + 1]) }

    /** The gap between the lids or lips of a closed [outline] in its middle, as a share of its width. */
    fun openness(outline: List<P>): Float {
        val n = outline.size
        val half = n / 2
        val width = away(outline[half], outline[0])
        if (width <= 0) return 0f
        return (half / 2 - 1..half / 2 + 1).map { away(outline[it], outline[n - it]) }.average().toFloat() / width
    }

    /** Coverage (smooth edges) of the closed [outline] in a [w] x [h] map laid over [area]. */
    fun fill(outline: List<P>, area: PixelRect, w: Int, h: Int): FloatArray {
        val out = FloatArray(w * h)
        val sx = w.toFloat() / area.width
        val sy = h.toFloat() / area.height
        val pts = outline.map { P((it.x - area.x) * sx, (it.y - area.y) * sy) }
        val cuts = ArrayList<Float>()
        for (line in 0 until h * ROWS) {
            val y = (line + 0.5f) / ROWS
            cuts.clear()
            for (i in pts.indices) {
                val a = pts[i]
                val b = pts[(i + 1) % pts.size]
                if ((a.y <= y) != (b.y <= y)) cuts += a.x + (y - a.y) / (b.y - a.y) * (b.x - a.x)
            }
            cuts.sort()
            for (k in 0 until cuts.size - 1 step 2) {
                val from = cuts[k].coerceIn(0f, w.toFloat())
                val to = cuts[k + 1].coerceIn(0f, w.toFloat())
                for (x in from.toInt() until min(ceil(to).toInt(), w)) {
                    out[line / ROWS * w + x] += max(min(to, x + 1f) - max(from, x.toFloat()), 0f) / ROWS
                }
            }
        }
        for (i in out.indices) out[i] = min(out[i], 1f)
        return out
    }

    fun disc(centre: P, radius: Float, area: PixelRect, w: Int, h: Int): FloatArray {
        val sx = area.width.toFloat() / w
        val sy = area.height.toFloat() / h
        return FloatArray(w * h) { i ->
            val x = area.x + (i % w + 0.5f) * sx
            val y = area.y + (i / w + 0.5f) * sy
            ((radius - hypot(x - centre.x, y - centre.y)) / max(sx, sy) + 0.5f).coerceIn(0f, 1f)
        }
    }

    /** Two box means of [r] pixels to each side, close to a Gaussian; the edge repeats. */
    fun blurred(v: FloatArray, w: Int, h: Int, r: Int): FloatArray {
        fun pass(v: FloatArray, step: Int, line: Int, n: Int, lines: Int): FloatArray {
            val out = FloatArray(v.size)
            for (l in 0 until lines) {
                fun at(i: Int) = v[l * line + i.coerceIn(0, n - 1) * step]
                var sum = 0f
                for (i in -r..r) sum += at(i)
                for (i in 0 until n) {
                    out[l * line + i * step] = sum / (2 * r + 1)
                    sum += at(i + r + 1) - at(i - r)
                }
            }
            return out
        }
        var out = v
        repeat(2) { out = pass(pass(out, 1, w, w, h), w, 1, h, w) }
        return out
    }

    // ---- The face in its cut ----

    /** The median linear colour under [mask]. */
    fun tone(mask: FloatArray, cut: FacePixels): FloatArray {
        // Every few pixels are plenty for a middle.
        val on = mask.indices.step(max(mask.size / 40_000, 1)).filter { mask[it] > 0.78f }
        if (on.isEmpty()) return floatArrayOf(1f, 1f, 1f)
        return FloatArray(3) { c -> on.map { cut.rgb[it * 3 + c] }.sorted()[on.size / 2] }
    }

    /**
     * The model's own exposure puts the average of the cut at middle grey, so a lit face on a dark stage burns out. There the dark is
     * lifted until the face at [box] (pixels) comes out right; other cuts stay as they are.
     */
    fun balanced(cut: FacePixels, box: FaceBox): FacePixels {
        val n = cut.width * cut.height
        val light = FloatArray(n) { max(cut.light(it), 1e-5f) }
        val xs = box.x + box.width * 0.2..box.x + box.width * 0.8
        val ys = box.y + box.height * 0.2..box.y + box.height * 0.8
        val face = (0 until n).filter { (it % cut.width).toDouble() in xs && (it / cut.width).toDouble() in ys }.map { light[it] }.sorted()
        if (face.isEmpty()) return cut
        val key = face[face.size / 2]
        val mean = kotlin.math.exp(light.sumOf { kotlin.math.ln(it.toDouble()) } / n).toFloat()
        if (key <= 4 * mean) return cut
        val rgb = cut.rgb.copyOf()
        for (i in 0 until n) if (light[i] < key / 4) for (c in 0 until 3) rgb[i * 3 + c] += key / 4 - light[i]
        return FacePixels(cut.width, cut.height, rgb)
    }

    /**
     * [mask] of a face nobody could give points for (a profile), without what isn't plain skin: lashes, brows, nostrils and hair
     * edges stand out from the skin around them far more than any blemish, lips are redder. [size]: the face's in pixels of the cut.
     */
    fun careful(mask: FloatArray, cut: FacePixels, tone: FloatArray, size: Float): FloatArray {
        val w = cut.width
        val h = cut.height
        val light = FloatArray(w * h) { log2(max(cut.light(it), 1e-5f)) }
        val fine = blurred(light, w, h, max((size * 0.012f).toInt(), 1))
        val wide = blurred(light, w, h, max((size * 0.07f).toInt(), 2))
        val skinRed = tone[0] / max(tone[1], 1e-5f)
        val other = FloatArray(w * h) { i ->
            val red = cut.rgb[i * 3] / max(cut.rgb[i * 3 + 1], 1e-5f) / max(skinRed, 1e-5f)
            max(smoothstep(0.3f, 0.7f, abs(fine[i] - wide[i])), smoothstep(1.12f, 1.3f, red))
        }
        // Spread and softened, so that the retouch ends before the lid and not on it.
        val spread = blurred(other, w, h, max((size * 0.035f).toInt(), 1))
        return FloatArray(w * h) { mask[it] * (1 - smoothstep(0.1f, 0.4f, spread[it])) }
    }

    /**
     * How much of a beard is at each pixel of [cut], 0..1; null for a face without one. The model takes a beard for skin. Hair is full
     * of fine light and dark and mostly darker than the cheeks: both are measured against the upper face, and looked for only where
     * beards grow. [mesh]: pixels of the cut, [mask]: the face's skin.
     */
    fun beard(mask: FloatArray, cut: FacePixels, mesh: FloatArray): FloatArray? {
        if (mesh.size < MESH) return null
        val w = cut.width
        val h = cut.height
        fun at(i: Int) = P(mesh[i * 2], mesh[i * 2 + 1])
        // Across the eyes and down to the chin, in face widths.
        val size = max(away(at(454), at(234)), away(at(152), at(10)) * 0.75f)
        if (size < 60) return null
        val eyesWide = max(away(at(263), at(33)), 1e-3f)
        val ax = (at(263).x - at(33).x) / eyesWide
        val ay = (at(263).y - at(33).y) / eyesWide
        val sign = if (-ay * (at(152).x - at(9).x) + ax * (at(152).y - at(9).y) < 0) -1f else 1f
        val dx = -ay * sign
        val dy = ax * sign
        val nose = at(2)
        val eyes = P((at(33).x + at(263).x) / 2, (at(33).y + at(263).y) / 2)
        val middle = P((at(234).x + at(454).x) / 2, (at(234).y + at(454).y) / 2)
        val half = max(away(at(454), at(234)) / 2, size * 0.3f)
        val light = FloatArray(w * h) { log2(max(cut.light(it), 1e-5f)) }
        fun soft(v: FloatArray, s: Float) = blurred(v, w, h, max((size * s).roundToInt(), 1))
        // A small face has no more than its own pixels to tell the hair by.
        val near = (size * 0.003f).roundToInt()
        val far = max((size * 0.012f).roundToInt(), near + 1)
        val fine = if (near > 0) blurred(light, w, h, near) else light
        val wide = blurred(light, w, h, far)
        // Only within the skin: its edge is no hair.
        val inside = soft(mask, 0.018f).also { for (i in it.indices) it[i] = max(it[i], 1e-3f) }
        val e = soft(FloatArray(w * h) { abs(fine[it] - wide[it]) * mask[it] }, 0.018f)
        val l = soft(FloatArray(w * h) { light[it] * mask[it] }, 0.018f)
        val grows = FloatArray(w * h)
        val plainRough = ArrayList<Float>()
        val plainLight = ArrayList<Float>()
        for (i in light.indices) {
            if (mask[i] <= 0.1f) continue
            val x = i % w + 0.5f
            val y = i / w + 0.5f
            val below = ((x - nose.x) * dx + (y - nose.y) * dy) / size
            val side = abs((x - middle.x) * ax + (y - middle.y) * ay) / half
            val underEyes = ((x - eyes.x) * dx + (y - eyes.y) * dy) / size
            grows[i] = max(smoothstep(-0.02f, 0.03f, below), smoothstep(0.72f, 0.85f, side) * smoothstep(0f, 0.08f, underEyes))
            if (mask[i] > 0.78f && inside[i] > 0.85f && below < -0.05f && side < 0.7f) {
                plainRough += e[i] / inside[i]
                plainLight += l[i] / inside[i]
            }
        }
        if (plainRough.size <= 200) return null
        val usual = max(plainRough.sorted()[plainRough.size / 2], 0.008f)
        val lit = plainLight.sorted()[plainLight.size / 2]
        val hair = FloatArray(w * h)
        var room = 0f
        var sum = 0f
        for (i in light.indices) {
            if (grows[i] <= 0) continue
            val r = e[i] / inside[i] / usual
            val dark = lit - l[i] / inside[i]
            hair[i] = grows[i] * max(smoothstep(2.3f, 4f, r), smoothstep(1.3f, 2.2f, r) * smoothstep(0.3f, 0.9f, dark))
            room += grows[i] * mask[i]
            sum += hair[i] * mask[i]
        }
        // A crease or the edge of a shadow is rough too, but not a good part of the lower face.
        val there = smoothstep(0.16f, 0.28f, sum / max(room, 1f))
        if (there <= 0) return null
        return soft(hair, 0.02f).also { for (i in it.indices) it[i] = smoothstep(0.2f, 0.6f, it[i]) * there }
    }

    // ---- Eyes and teeth ----

    /** The open eyes of the face with [mesh] (pixels); [tone]: the linear colour of its [skin], to tell the whites from the lids. */
    fun eyes(mesh: FloatArray, image: PreviewImage, skin: MaskPatch, tone: FloatArray): List<EyeMasks> {
        if (mesh.size < MESH) return emptyList()
        val rings = IRISES.map { points(mesh, it) }
        return listOf(RIGHT_EYE, LEFT_EYE).mapNotNull { indices ->
            val outline = points(mesh, indices)
            if (away(outline[8], outline[0]) < SMALLEST_EYE || openness(outline) < CLOSED_EYE || covered(outline, skin)) return@mapNotNull null
            val middle = middle(outline)
            val ring = rings.minBy { away(it[0], middle) }
            val radius = ring.drop(1).map { away(it, ring[0]) }.average().toFloat()
            val f = Field(outline, image)
            val opening = fill(outline, f.area, f.w, f.h)
            val iris = disc(ring[0], radius, f.area, f.w, f.h)
            val rim = disc(ring[0], radius * 1.08f, f.area, f.w, f.h)
            val white = whiteness(FaceCrop.cut(image, f.area, f.w, f.h), tone)
            EyeMasks(
                whites = MaskPatch(f.area, f.w, f.h, FloatArray(opening.size) { opening[it] * (1 - rim[it]) * white[it] }),
                iris = MaskPatch(f.area, f.w, f.h, FloatArray(opening.size) { opening[it] * iris[it] }),
            )
        }
    }

    fun teeth(mesh: FloatArray, image: PreviewImage, tone: FloatArray): MaskPatch? {
        if (mesh.size < MESH) return null
        val outline = points(mesh, INNER_LIPS)
        if (away(outline[10], outline[0]) < SMALLEST_EYE || openness(outline) < CLOSED_MOUTH) return null
        val f = Field(outline, image)
        val mouth = fill(outline, f.area, f.w, f.h)
        val white = whiteness(FaceCrop.cut(image, f.area, f.w, f.h), tone)
        val data = FloatArray(mouth.size) { mouth[it] * white[it] }
        // An open mouth without teeth to see, or something in front of it.
        return if (data.sum() * 3 > mouth.sum()) MaskPatch(f.area, f.w, f.h, data) else null
    }

    /**
     * 1 where a colour in the eye or mouth can be white in the light the [skin] is in: not as red as lips, lids, tongue and gums
     * (measured: whites and teeth 0.8-1.0 of the skin's red to green, lips 1.0-1.2), and not a dark gap or a lash. A mean over a small
     * window, so that noise doesn't make holes.
     */
    private fun whiteness(c: FacePixels, skin: FloatArray): FloatArray {
        val skinRed = max(skin[0] / max(skin[1], 1e-5f), 1e-5f)
        val skinLight = max(luminance(skin), 1e-5f)
        val v = FloatArray(c.width * c.height) { i ->
            val red = c.rgb[i * 3] / max(c.rgb[i * 3 + 1], 1e-5f) / skinRed
            (1 - smoothstep(1.02f, 1.2f, red)) * smoothstep(0.1f, 0.3f, c.light(i) / skinLight)
        }
        return Filters.box(v, c.width, c.height, max(max(c.width, c.height) / 80, 1))
    }

    private fun middle(outline: List<P>) = P(outline.map { it.x }.average().toFloat(), outline.map { it.y }.average().toFloat())

    /** Whether there is no skin under the eye with [outline]: sunglasses, hair or a hand. */
    private fun covered(outline: List<P>, skin: MaskPatch): Boolean {
        val middle = middle(outline)
        val alongX = outline[8].x - outline[0].x
        val alongY = outline[8].y - outline[0].y
        val sign = if (-alongY * (outline[4].x - middle.x) + alongX * (outline[4].y - middle.y) < 0) -1f else 1f
        var sum = 0f
        for (k in 1..7) for (reach in floatArrayOf(0.3f, 0.4f)) {
            val px = outline[k].x - alongY * sign * reach
            val py = outline[k].y + alongX * sign * reach
            val x = floor((px - skin.rect.x) / skin.rect.width * skin.width).toInt()
            val y = floor((py - skin.rect.y) / skin.rect.height * skin.height).toInt()
            if (x in 0 until skin.width && y in 0 until skin.height) sum += skin.data[y * skin.width + x]
        }
        // Measured: 0.82 and more with eyes in sight, ordinary glasses too; 0.54 and less behind dark ones.
        return sum / 14 < 0.68f
    }

    /** The pixels of [image] around a small shape, and the size of a map fine enough for its outline. */
    private class Field(outline: List<P>, image: PreviewImage) {
        val area: PixelRect
        val w: Int
        val h: Int

        init {
            val left = outline.minOf { it.x }
            val right = outline.maxOf { it.x }
            val pad = 0.12f * (right - left) + 1
            val x0 = (left - pad).toInt().coerceIn(0, image.width - 2)
            val y0 = (outline.minOf { it.y } - pad).toInt().coerceIn(0, image.height - 2)
            val x1 = ((right + pad).toInt() + 1).coerceIn(x0 + 2, image.width)
            val y1 = ((outline.maxOf { it.y } + pad).toInt() + 1).coerceIn(y0 + 2, image.height)
            area = PixelRect(x0, y0, x1 - x0, y1 - y0)
            val long = max(area.width, area.height)
            val scale = (long * 2).coerceIn(48, 256).toFloat() / long
            w = max((area.width * scale).toInt(), 1)
            h = max((area.height * scale).toInt(), 1)
        }
    }

    private const val ROWS = 4
    fun log2(v: Float): Float = kotlin.math.log2(v)
}
