package app.rawboy.retouch

import android.content.Context
import android.util.Log
import app.rawboy.develop.FaceBox
import app.rawboy.develop.FacePlace
import app.rawboy.develop.FaceRecord
import app.rawboy.develop.FaceRetouch
import app.rawboy.develop.FaceRoster
import app.rawboy.develop.FaceValue
import app.rawboy.develop.FaceValues
import app.rawboy.gl.PixelRect
import app.rawboy.gl.PreviewImage
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.ShortBuffer
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * The faces of one open photo and their retouch, one by one (port of iOS `FaceFinder.swift` and `PhotoRetouch.swift`): finds them,
 * makes a mask for each, and puts the retouch of all of them into the one map the develop shader takes. Nothing runs until it is
 * asked. What was learned of a face is kept, so a slider only puts it together anew. Works on the preview's pixels, so no raw is
 * decoded for it. One call works at a time, off the main thread.
 *
 * MediaPipe sees only the large faces of a whole picture, so parts of it are looked through as well; then each face is looked at by
 * itself, and one in a group gets as good a mask as a portrait.
 */
class FaceWork(private val context: Context, preview: PreviewImage, roster: FaceRoster) {
    private val lock = Mutex()

    /** The photo as it is now: healing makes another. Faces stay where they are. */
    private var image = preview

    /** Numbers the faces of the photo. */
    @Volatile
    var roster: FaceRoster = roster
        private set

    /** The numbers of the faces there are now; null before the first [find]. */
    private var found: List<Int>? = null
    private val masks = HashMap<Int, FaceMasks?>()

    private class Learned(val rect: PixelRect) {
        var basis: PortraitBasis? = null

        /** Looked, whether there was skin to work on or not. */
        var done = false
        var skin: Pair<PortraitWeights, RetouchMap>? = null
        var eyes: Pair<FaceValues, List<RetouchGains>>? = null
    }

    private val learned = HashMap<Int, Learned>()

    private suspend fun <T> work(block: suspend () -> T): T = withContext(Dispatchers.Default) { lock.withLock { block() } }

    // ---- Finding ----

    /** The faces in the photo, from left to right, with those marked by hand. */
    suspend fun find(): List<FaceRecord> = work { findNow() }

    private suspend fun findNow(): List<FaceRecord> {
        if (found == null) {
            val start = System.nanoTime()
            val places = detect()
            val (now, ids) = roster.update(places)
            roster = now
            found = ids
            Log.i(TAG, "faces: ${places.size} in ${(System.nanoTime() - start) / 1_000_000} ms")
        }
        val now = found.orEmpty()
        return roster.faces.filter { it.id in now || it.byHand }.sortedWith(compareBy({ it.place.box.midX }, { it.id }))
    }

    /** A face the user tapped at [x], [y] (fractions of the picture): its number, or null when nothing there looks like one. */
    suspend fun add(x: Float, y: Float): Int? = work {
        val before = findNow().map { it.id }
        val place = look(x.toDouble(), y.toDouble()) ?: return@work null
        val (now, id) = roster.add(place)
        roster = now
        if (id !in before) {
            // The neighbours give up the skin that is this face's.
            masks.clear()
            learned.clear()
        }
        id
    }

    private suspend fun detect(): List<FacePlace> {
        val out = ArrayList<FacePlace>()
        for (part in parts(image.width, image.height)) {
            currentCoroutineContext().ensureActive()
            for (place in facesIn(part)) {
                val same = out.any { o ->
                    val b = o.box
                    b.overlap(place.box) > SAME || place.box.midX in b.x..b.x + b.width && place.box.midY in b.y..b.y + b.height ||
                        b.midX in place.box.x..place.box.x + place.box.width && b.midY in place.box.y..place.box.y + place.box.height
                }
                if (!same) out += place
            }
        }
        return out.filter { min(it.box.width * image.width, it.box.height * image.height) >= SMALLEST }.sortedByDescending { it.box.area }.take(MAX_FACES)
    }

    /** Whole faces in one part of the picture. */
    private fun facesIn(part: PixelRect): List<FacePlace> {
        val side = max(part.width, part.height)
        val k = min(side, LOOK_SIDE).toDouble() / side
        val w = max((part.width * k).roundToInt(), 1)
        val h = max((part.height * k).roundToInt(), 1)
        val cut = FaceCrop.cut(image, part, w, h)
        val whole = part.width == image.width && part.height == image.height
        return SkinSegmenter.meshes(context, cut.image(part.width, part.height)).mapNotNull { m ->
            if (!isLikely(m, cut)) return@mapNotNull null
            // A face the part cuts through is seen whole in another.
            val xs = m.indices.step(2).map { m[it] }
            val ys = m.indices.step(2).map { m[it + 1] }
            if (!whole && (xs.min() < 0.01f || ys.min() < 0.01f || xs.max() > 0.99f || ys.max() > 0.99f)) return@mapNotNull null
            FaceParts.place(FloatArray(m.size) { i -> if (i % 2 == 0) part.x + m[i] * part.width else part.y + m[i] * part.height }, image.width, image.height)
        }
    }

    /** Close up, the model finds faces in foliage and cloth. Those are rarely as red as skin; of a picture without colour nothing can be told. */
    private fun isLikely(mesh: FloatArray, cut: FacePixels): Boolean {
        if (mesh.size < FaceParts.MESH) return false
        var red = 0f
        var green = 0f
        var blue = 0f
        for (i in CHEEKS) {
            val x = (mesh[i * 2] * cut.width).toInt().coerceIn(0, cut.width - 1)
            val y = (mesh[i * 2 + 1] * cut.height).toInt().coerceIn(0, cut.height - 1)
            red += cut.rgb[(y * cut.width + x) * 3]
            green += cut.rgb[(y * cut.width + x) * 3 + 1]
            blue += cut.rgb[(y * cut.width + x) * 3 + 2]
        }
        return red > 0.95f * green || abs(red - green) + abs(blue - green) < 0.08f * green
    }

    /**
     * The face around a place, looked for closer and closer: a small face fills one of the cuts, whatever its size is. First whole
     * faces, then, for one that is turned away or half covered, the patch of face skin under the finger.
     */
    private suspend fun look(x: Double, y: Double): FacePlace? {
        val atX = x * image.width
        val atY = y * image.height
        var patch: FacePlace? = null
        for (share in doubleArrayOf(0.7, 0.45, 0.28, 0.17, 0.1)) {
            currentCoroutineContext().ensureActive()
            val side = (min(image.width, image.height) * share).toInt()
            if (side < SMALLEST * 2) break
            val area = PixelRect(
                (atX.toInt() - side / 2).coerceIn(0, image.width - side), (atY.toInt() - side / 2).coerceIn(0, image.height - side), side, side,
            )
            facesIn(area).firstOrNull { f ->
                val b = f.box
                x in b.x - b.width * 0.25..b.x + b.width * 1.25 && y in b.y - b.height * 0.25..b.y + b.height * 1.25
            }?.let { return it }
            if (patch != null) continue
            val n = side.coerceIn(CUT_LEAST, CUT_MOST)
            val k = side.toDouble() / n
            val tapX = (atX - area.x) / k
            val tapY = (atY - area.y) / k
            val lit = FaceParts.balanced(FaceCrop.cut(image, area, n, n), FaceBox(tapX - n * 0.2, tapY - n * 0.2, n * 0.4, n * 0.4))
            val face = SkinSegmenter.segment(context, lit.image(side, side), side, side).face ?: continue
            patch = blob(face, n, tapX.toInt(), tapY.toInt())?.let { b ->
                FacePlace(
                    FaceBox((b.x * k + area.x) / image.width, (b.y * k + area.y) / image.height, b.width * k / image.width, b.height * k / image.height),
                )
            }
        }
        return patch
    }

    // ---- One face ----

    private fun masksOf(face: FaceRecord, all: List<FaceRecord>): FaceMasks? = masks.getOrPut(face.id) {
        val start = System.nanoTime()
        make(face, all.filter { it.id != face.id }.map { it.place }).also {
            Log.i(TAG, "masks of face ${face.id}: ${(System.nanoTime() - start) / 1_000_000} ms")
        }
    }

    private fun make(face: FaceRecord, others: List<FacePlace>): FaceMasks? {
        val area = FaceCrop.square(face.place, image.width, image.height)
        val side = area.width.coerceIn(CUT_LEAST, CUT_MOST)
        val cut = FaceCrop.cut(image, area, side, side)
        val s = side.toDouble() / area.width

        // To pixels of the cut.
        fun local(p: FacePlace) = p.box.let { b ->
            FacePlace(FaceBox((b.x * image.width - area.x) * s, (b.y * image.height - area.y) * s, b.width * image.width * s, b.height * image.height * s), p.turns)
        }
        val own = local(face.place)
        val rest = others.map(::local)
        // The models know upright faces: the cut is turned for them, and what they find is turned back.
        val turns = face.place.turns
        val lit = FaceParts.balanced(cut, own.box)
        val upright = FacePixels(side, side, FaceCrop.turned(lit.rgb, side, (4 - turns) % 4, channels = 3))
        val scale = image.fullWidth.toDouble() / image.width
        val full = (area.width * scale).roundToInt()
        val skin = SkinSegmenter.segment(context, upright.image(full, full), full, full)
        if (!skin.hasSkin || skin.width != side) return null
        val allSkin = FaceCrop.turned(skin.toFloatArray(), side, turns)
        val faceSkin = skin.face?.let { FaceCrop.turned(it, side, turns) } ?: allSkin
        var data = FloatArray(side * side) { i ->
            // The one has the fine edges but the neck too, the other tells the face from it.
            val v = allSkin[i] * FaceParts.smoothstep(0.15f, 0.5f, faceSkin[i])
            if (v > 0.002f) v * FaceParts.share(i % side + 0.5, i / side + 0.5, own, rest) else 0f
        }
        val mesh = FaceParts.mesh(own.box, skin.meshes.map { FaceCrop.turnedPoints(it, turns) }, side) ?: FloatArray(0)
        FaceParts.beard(data, cut, FloatArray(mesh.size) { mesh[it] * side })?.let { beard -> for (i in data.indices) data[i] *= 1 - beard[i] }
        val tone = FaceParts.tone(data, cut)
        if (mesh.isEmpty()) data = FaceParts.careful(data, cut, tone, max(own.box.width, own.box.height).toFloat())
        val patch = MaskPatch(area, side, side, data)
        val points = FloatArray(mesh.size) { i -> if (i % 2 == 0) area.x + mesh[i] * area.width else area.y + mesh[i] * area.height }
        return FaceMasks(
            face.id, patch, FaceParts.eyes(points, image, patch, tone), FaceParts.teeth(points, image, tone), points, tone, skin.sigmaPx, skin.faceDiameterPx,
        )
    }

    /** What the skin values of face [id] work on, for the screen to tint: 0..255 a pixel over [Area.box]. */
    class Area(val box: FaceBox, val width: Int, val height: Int, val alpha: ByteArray)

    suspend fun area(id: Int): Area? = work {
        val all = findNow()
        val m = masksOf(all.firstOrNull { it.id == id } ?: return@work null, all)?.skin ?: return@work null
        val w = image.width.toDouble()
        val h = image.height.toDouble()
        Area(
            FaceBox(m.rect.x / w, m.rect.y / h, m.rect.width / w, m.rect.height / h), m.width, m.height,
            ByteArray(m.data.size) { (m.data[it] * 255 + 0.5f).toInt().toByte() },
        )
    }

    // ---- The map ----

    /** Learns the skin of [ids], the first ones first, before a slider asks for it: of many large faces only as many as fit in the memory of one and a quarter. */
    suspend fun prepare(ids: List<Int>) {
        var room = MAX_CUT * MAX_CUT * 5 / 4
        for (id in ids) {
            work {
                val all = findNow()
                val face = all.firstOrNull { it.id == id } ?: return@work
                val side = min(FaceCrop.square(face.place, image.width, image.height).width, MAX_CUT)
                room -= side * side
                if (room >= 0) masksOf(face, all)?.let { learn(face, it) }
            }
        }
    }

    private fun learn(face: FaceRecord, m: FaceMasks): Learned {
        val known = learned.getOrPut(face.id) { Learned(m.skin.rect) }
        if (known.done) return known
        val start = System.nanoTime()
        val side = min(known.rect.width, MAX_CUT)
        val scale = image.fullWidth.toDouble() / image.width
        val full = (known.rect.width * scale).roundToInt()
        known.basis = PortraitRetouch.analyze(FaceCrop.cut(image, known.rect, side, side).image(full, full), m.engineMask())
        known.done = true
        Log.i(TAG, "face ${face.id}: learned in ${(System.nanoTime() - start) / 1_000_000} ms at $side px")
        return known
    }

    /**
     * The map for [faces] on [preview]; null without anything to do. [skin]: the photo's own mask, which skin smoothing goes by, kept
     * in the map's first channel.
     */
    suspend fun map(preview: PreviewImage, faces: FaceRetouch, skin: SkinMask?): RetouchMap? = work {
        if (preview !== image) {
            // A face is learned from its healed skin: a map made with a spot still there would leave its ghost.
            image = preview
            learned.clear()
        }
        val all = findNow()
        val parts = ArrayList<Pair<RetouchMap, PortraitBasis>>()
        val rects = ArrayList<PixelRect>()
        val eyes = ArrayList<RetouchGains>()
        for (f in all) {
            val v = faces[f.id]
            if (!v.isActive) continue
            currentCoroutineContext().ensureActive()
            val m = masksOf(f, all) ?: continue
            val known = if (v.skin.isActive) learn(f, m) else learned.getOrPut(f.id) { Learned(m.skin.rect) }
            val basis = known.basis
            if (v.skin.isActive && basis != null) {
                val made = known.skin?.takeIf { it.first == v.skin }?.second ?: PortraitRetouch.compose(basis, v.skin).also { known.skin = v.skin to it }
                parts += made to basis
                rects += known.rect
            }
            if (known.eyes?.first != v) known.eyes = v to eyesOf(m, v)
            eyes += known.eyes!!.second
        }
        if (parts.isEmpty() && eyes.isEmpty()) return@work null
        val w = preview.width
        val h = preview.height
        val out = ByteBuffer.allocateDirect(w * h * 8).order(ByteOrder.nativeOrder()).asShortBuffer()
        if (skin != null && skin.hasSkin) {
            val mask = PortraitRetouch.resize(skin.toFloatArray(), skin.width, skin.height, w, h)
            for (i in mask.indices) out.put(i * 4, PortraitRetouch.floatToHalf(mask[i]))
        }
        for ((i, p) in parts.withIndex()) {
            val (made, basis) = p
            val r = rects[i]
            val from = made.halves
            put(out, w, h, r, made.width, made.height, PixelRect(basis.x0, basis.y0, basis.w, basis.h), adds = false) { px, c ->
                PortraitRetouch.halfToFloat(from.get(px * 4 + 1 + c))
            }
        }
        // Eyes and teeth lie on the skin of all.
        for (g in eyes) put(out, w, h, g.rect, g.width, g.height, PixelRect(0, 0, g.width, g.height), adds = true) { px, c -> g.data[px * 3 + c] }
        RetouchMap(w, h, out, 100f)
    }

    private fun eyesOf(m: FaceMasks, v: FaceValues): List<RetouchGains> {
        val out = ArrayList<RetouchGains>()
        for (e in m.eyes) {
            EyeRetouch.gains(
                e, image, m.tone, v[FaceValue.WHITES] / 100, v[FaceValue.IRIS_LIGHT] / 100, v[FaceValue.IRIS_COLOR] / 100, v[FaceValue.SHARPNESS] / 100,
            )?.let(out::add)
        }
        m.teeth?.let { EyeRetouch.teeth(it, image, m.tone, v[FaceValue.TEETH] / 100) }?.let(out::add)
        return out
    }

    companion object {
        private const val TAG = "RawBoyFaces"

        /** More faces than this is a crowd: the largest are kept. */
        private const val MAX_FACES = 20

        /** Smaller boxes (preview pixels) are not worth a retouch. */
        private const val SMALLEST = 20.0
        private const val SAME = 0.3

        /** The sides of a face's cut for the models: its pixels, within what they and the mask's edges need. */
        private const val CUT_LEAST = 256
        private const val CUT_MOST = 640

        /** Larger cuts are learned from at this size: what is learned of a face takes some 100 bytes a pixel. */
        private const val MAX_CUT = 1024
        private const val LOOK_SIDE = 384
        private val CHEEKS = intArrayOf(50, 280, 205, 425, 9, 151)

        /** The parts of a picture that are looked through: the whole, then squares half and a quarter of its short side, a third over each other. */
        internal fun parts(w: Int, h: Int): List<PixelRect> {
            val out = arrayListOf(PixelRect(0, 0, w, h))
            for (share in doubleArrayOf(0.6, 0.32)) {
                val side = (min(w, h) * share).toInt()
                if (side < SMALLEST * 4) break
                fun starts(n: Int): List<Int> {
                    val steps = max(ceil((n - side) / (side * 0.67)).toInt(), 0)
                    return (0..steps).map { if (steps == 0) (n - side) / 2 else ((n - side).toDouble() * it / steps).roundToInt() }
                }
                for (y in starts(h)) for (x in starts(w)) out += PixelRect(x, y, side, side)
            }
            return out
        }

        /** The bounds of the face skin (confidences of an [n] x [n] cut) that hangs together around a tap; null when it is a speck or fills the cut. */
        internal fun blob(face: FloatArray, n: Int, tapX: Int, tapY: Int): FaceBox? {
            if (face.size != n * n) return null
            val start = tapY.coerceIn(0, n - 1) * n + tapX.coerceIn(0, n - 1)
            if (face[start] <= 0.5f) return null
            val seen = BooleanArray(n * n)
            val stack = IntArray(n * n)
            var top = 0
            stack[top++] = start
            seen[start] = true
            var x0 = n
            var y0 = n
            var x1 = 0
            var y1 = 0
            while (top > 0) {
                val i = stack[--top]
                val x = i % n
                val y = i / n
                x0 = min(x0, x)
                x1 = max(x1, x)
                y0 = min(y0, y)
                y1 = max(y1, y)
                fun visit(j: Int, inside: Boolean) {
                    if (inside && !seen[j] && face[j] > 0.5f) {
                        seen[j] = true
                        stack[top++] = j
                    }
                }
                visit(i - 1, x > 0)
                visit(i + 1, x < n - 1)
                visit(i - n, y > 0)
                visit(i + n, y < n - 1)
            }
            val w = x1 - x0 + 1
            val h = y1 - y0 + 1
            return if (min(w, h) < n / 8 || max(w, h) >= n * 9 / 10) null else FaceBox(x0.toDouble(), y0.toDouble(), w.toDouble(), h.toDouble())
        }

        /**
         * Lays gains over [rect] of the map [out] ([w] x [h]). They are [pw] x [ph] pixels, of which only those in [has] are any.
         * [adds]: on top of what is there already (an eye on its face); else, where two faces meet, the stronger one counts: their skins don't.
         */
        internal inline fun put(
            out: ShortBuffer, w: Int, h: Int, rect: PixelRect, pw: Int, ph: Int, has: PixelRect, adds: Boolean, gain: (Int, Int) -> Float,
        ) {
            // From a pixel of the map to one of the part, by their centres.
            val sx = pw.toFloat() / rect.width
            val sy = ph.toFloat() / rect.height
            val g = FloatArray(3)
            val y0 = max(floor(rect.y + has.y / sy).toInt(), 0)
            val y1 = min(ceil(rect.y + (has.y + has.height) / sy).toInt(), h)
            val x0 = max(floor(rect.x + has.x / sx).toInt(), 0)
            val x1 = min(ceil(rect.x + (has.x + has.width) / sx).toInt(), w)
            for (y in y0 until y1) {
                val v = ((y + 0.5f - rect.y) * sy - 0.5f).coerceIn(0f, ph - 1f)
                val ya = v.toInt()
                val yb = min(ya + 1, ph - 1)
                val ty = v - ya
                for (x in x0 until x1) {
                    val u = ((x + 0.5f - rect.x) * sx - 0.5f).coerceIn(0f, pw - 1f)
                    val xa = u.toInt()
                    val xb = min(xa + 1, pw - 1)
                    val tx = u - xa
                    val o = (y * w + x) * 4 + 1
                    var now = 0f
                    var was = 0f
                    for (c in 0 until 3) {
                        val top = gain(ya * pw + xa, c).let { if (tx > 0) it * (1 - tx) + gain(ya * pw + xb, c) * tx else it }
                        val low = if (ty > 0) gain(yb * pw + xa, c) * (1 - tx) + gain(yb * pw + xb, c) * tx else 0f
                        g[c] = top * (1 - ty) + low * ty
                        val old = PortraitRetouch.halfToFloat(out.get(o + c))
                        if (adds) g[c] += old
                        now += abs(g[c])
                        was += abs(old)
                    }
                    if (adds || now > was) for (c in 0 until 3) out.put(o + c, PortraitRetouch.floatToHalf(g[c]))
                }
            }
        }
    }
}
