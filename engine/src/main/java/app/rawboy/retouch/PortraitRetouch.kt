package app.rawboy.retouch

import app.rawboy.auto.analysis.SceneAnalyzer
import app.rawboy.develop.DevelopParams
import app.rawboy.gl.PreviewImage
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.ShortBuffer
import kotlin.math.abs
import kotlin.math.cbrt
import kotlin.math.ceil
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * Independent Portrait Retouch controls (each 0..100), matching web's `PortraitWeights` and Swift's `PortraitWeights`.
 * Composed synchronously (< 5 ms) from a single cached per-photo [PortraitBasis], with zero threshold snapping
 * and zero extra GPU texture units (packed into RGBA16F `uSkinMask`: R = skin mask, GBA = log2 RGB gains).
 */
data class PortraitWeights(
    /** Small dark/red/light skin blemishes (preserves micro-pores, sharp moles, and tattoo ink). */
    val blemishes: Float = 0f,
    /** Mid-scale luminance evening (Dodge & Burn), preserving pores and macro 3D facial form. */
    val skinEven: Float = 0f,
    /** Dedicated CIE Lab a* / b* chromatic evening: clears redness, magenta cheeks, and blotchy colour. */
    val redness: Float = 0f,
    /** Dark-circle softening + subtle cool-tint neutralization below the lower eyelids (head-roll aware). */
    val underEye: Float = 0f,
    /** Softening of anatomical lines (glabella, forehead, nasolabial, crow's feet, marionette; head-roll aware). */
    val lines: Float = 0f,
    /** Oily specular hot-spot reduction on forehead/nose/cheeks with surrounding skin chroma restoration. */
    val shine: Float = 0f,
) {
    val isActive: Boolean
        get() = blemishes > 0f || skinEven > 0f || redness > 0f || underEye > 0f || lines > 0f || shine > 0f

    companion object {
        val ZERO = PortraitWeights()

        // Each slider's share of the one Retouch slider (Auto, masks). At 40 they add up to about Reblum's Natural 40.
        private const val MASTER_BLEMISHES = 1.25f
        private const val MASTER_SKIN_EVEN = 0.9f
        private const val MASTER_REDNESS = 1.1f
        private const val MASTER_UNDER_EYE = 0.3f
        private const val MASTER_LINES = 0.6f

        fun fromMaster(strength: Float): PortraitWeights {
            val s = strength.coerceIn(0f, 100f)
            return PortraitWeights(
                blemishes = min(100f, s * MASTER_BLEMISHES),
                skinEven = s * MASTER_SKIN_EVEN,
                redness = s * MASTER_REDNESS,
                underEye = s * MASTER_UNDER_EYE,
                lines = s * MASTER_LINES,
                shine = 0f,
            )
        }

        /** Effective modular weights from [p] (combines legacy/Auto master `portraitRetouch` with independent Pro sliders). */
        fun of(p: DevelopParams): PortraitWeights {
            val m = p.portraitRetouch.coerceIn(0f, 100f)
            fun c(v: Float) = v.coerceIn(0f, 100f)
            return PortraitWeights(
                blemishes = c(m * MASTER_BLEMISHES + p.retouchBlemishes),
                skinEven = c(m * MASTER_SKIN_EVEN + p.retouchSkinEven),
                redness = c(m * MASTER_REDNESS + p.retouchRedness),
                underEye = c(m * MASTER_UNDER_EYE + p.retouchUnderEye),
                lines = c(m * MASTER_LINES + p.retouchLines),
                shine = c(p.retouchShine),
            )
        }
    }
}

/**
 * Packed GPU retouch map uploaded into unit 6 (`MaskTexture`, RGBA16F).
 * RGBA per pixel: r = skin mask, g/b/a = log2 gain of linear Rec.2020 R, G, B.
 *
 * Held only as half floats in a direct buffer, ready for `glTexImage2D(GL_HALF_FLOAT)`: the map is preview-sized
 * (up to 2048 x 1365) and made again on every Portrait slider step, so 32-bit floats plus their upload copy
 * (90 MB a step) ran Android's Java heap out of memory.
 */
class RetouchMap(
    val width: Int,
    val height: Int,
    /** RGBA half floats, `width * height * 4`, read from index 0 (absolute reads only: the buffer may be shared). */
    val halves: ShortBuffer,
    /** Effective reference strength (100 for composed modular maps; >0 for legacy `skinFix` scaling). */
    val strength: Float,
) {
    /** From 32-bit floats (tests). */
    constructor(width: Int, height: Int, data: FloatArray, strength: Float) :
        this(width, height, PortraitRetouch.encodeHalves(data), strength)

    /** The same pixels with another reference [strength] (shares the buffer). */
    fun withStrength(strength: Float) = RetouchMap(width, height, halves, strength)

    /** RGBA per pixel as floats: r = the skin mask (as SkinMask.data, resampled), g, b, a = log2 gain of R, G, B. */
    val data: FloatArray by lazy(LazyThreadSafetyMode.PUBLICATION) {
        FloatArray(width * height * 4) { PortraitRetouch.halfToFloat(halves.get(it)) }
    }
}

/**
 * Cached per-photo multi-band portrait analysis. Built once per photo off the UI thread, then linearly
 * composed via [PortraitRetouch.compose] in < 5 ms whenever any Portrait slider moves.
 */
class PortraitBasis internal constructor(
    val mapW: Int,
    val mapH: Int,
    internal val x0: Int,
    internal val y0: Int,
    internal val w: Int,
    internal val h: Int,
    /** The map with no retouch: the skin mask in r, zero gains (RGBA half floats, see [RetouchMap]). */
    internal val template: ShortArray,
    internal val k: Float,
    internal val scene: FloatArray,
    internal val lin: FloatArray,
    internal val coreKeep: FloatArray,
    /** Where the spots are (0..1, soft edge) and how clearly each stands out (0 faint .. 1 obvious). */
    internal val spotMask: FloatArray,
    internal val spotRank: FloatArray,
    internal val spotL: FloatArray,
    internal val spotA: FloatArray,
    internal val spotB: FloatArray,
    internal val evenL: FloatArray,
    internal val redA: FloatArray,
    internal val redB: FloatArray,
    internal val underEyeL: FloatArray,
    internal val underEyeA: FloatArray,
    internal val underEyeB: FloatArray,
    internal val linesL: FloatArray,
    internal val shineL: FloatArray,
    internal val shineA: FloatArray,
    internal val shineB: FloatArray,
)

object PortraitRetouch {
    /** Detail bands: band k lies between Gaussians of these sigmas (fractions of the face width). */
    private val BANDS = floatArrayOf(0.0025f, 0.0055f, 0.012f, 0.024f, 0.048f, 0.09f)
    /**
     * What Skin even takes of each band at 100 (half on body skin): mostly 0.25-1.2% of the face, hardly any of its shape.
     * What is finer than the first band (pores, fine hair, grain) always stays.
     */
    private val EVEN_GAIN = floatArrayOf(0.8f, 0.8f, 0.4f, 0.14f, 0.03f)
    /** The same for Redness, in colour bands between Gaussians of these sigmas (fractions of the face width). */
    private val COLOUR_BANDS = floatArrayOf(0.0025f, 0.006f, 0.028f, 0.06f)
    private val COLOUR_GAIN = floatArrayOf(1f, 0.4f, 0.15f)
    /** Where the kept core of the skin is no more than this nothing is retouched, so nothing is worked out. */
    private const val KEEP_MIN = 1e-4f
    /** Blurs this wide or wider are made at half size. */
    private const val HALF_SIZE_SIGMA = 3f
    /** What Under-eyes takes of the dark side of the two finest bands at 100: creases. */
    private val CREASE_GAIN = floatArrayOf(0.35f, 0.5f)
    /** How far Under-eyes brings hollows, bulges and colour to the cheek's at 100, and how wide it looks for the cheek (face widths). */
    private const val BAG_HOLLOW = 0.7f
    private const val BAG_BULGE = 0.35f
    private const val BAG_COLOUR = 0.7f
    private const val BAG_REACH = 0.06f
    /** Spot sizes Blemishes looks for (inner and outer Gaussian, fractions of the face width). */
    private val SPOT_SCALES = arrayOf(floatArrayOf(0.0022f, 0.0085f), floatArrayOf(0.0045f, 0.018f))
    /** A spot stands out by this many local spreads; at SPOT_OBVIOUS it is healed first. */
    private const val SPOT_MIN = 2.6f
    private const val SPOT_OBVIOUS = 5f
    /** Larger spots (side of a square, of the face width) and ones longer than this times their width are left alone. */
    private const val SPOT_MAX_SIZE = 0.02f
    private const val SPOT_MAX_LENGTH = 3.0
    /** Higher work resolution (1000 px per face) keeps spots & fine details crisp at 100%. */
    private const val MAX_FACE_PX = 1000f
    /**
     * Most work pixels (the skin's bounding box at the work scale): the analysis holds ~40 float planes of it, so a
     * close portrait at 1000 px per face (a 2048 x 1365 box) needed over 512 MB and crashed Android with
     * OutOfMemoryError. Past this the work scale steps down, as for a face wider than [MAX_FACE_PX].
     */
    internal const val MAX_WORK_PIXELS = 700_000
    private val INV_LN2 = (1.0 / ln(2.0)).toFloat()

    internal fun smoothstep(a: Float, b: Float, x: Float): Float {
        val t = ((x - a) / (b - a)).coerceIn(0f, 1f)
        return t * t * (3f - 2f * t)
    }

    /** True when any independent modular Portrait retouch slider is raised on [p]. */
    fun hasModular(p: DevelopParams): Boolean =
        p.retouchBlemishes > 0f || p.retouchSkinEven > 0f || p.retouchRedness > 0f ||
            p.retouchUnderEye > 0f || p.retouchLines > 0f || p.retouchShine > 0f

    /** The shader's `uSkinFix` for legacy Portrait retouch [strength] 0..100 with [map]. */
    fun skinFix(strength: Float, map: RetouchMap?): Float {
        if (map == null || strength <= 0f || map.strength <= 0f) return 0f
        return min(2.5f, strength / map.strength)
    }

    /** The shader's `uSkinFix` for [p] with [map]: 1.0 when modular weights are baked into [map]. */
    fun skinFix(p: DevelopParams, map: RetouchMap?): Float {
        if (map == null || map.strength <= 0f) return 0f
        // The faces' own values are baked into their map (FaceWork).
        if (p.faces.isActive) return 1f
        if (!PortraitWeights.of(p).isActive) return 0f
        if (hasModular(p) || map.strength == 100f) return 1f
        return min(2.5f, p.portraitRetouch / map.strength)
    }

    /**
     * Stage 1: Computes the cached orthogonal [PortraitBasis] for [preview] + [skin].
     * Expensive multi-scale blurs run ONCE here; slider drags only call [compose].
     */
    fun analyze(preview: PreviewImage, skin: SkinMask): PortraitBasis? {
        if (!skin.hasSkin) return null
        val skinData = skin.toFloatArray()
        // MediaPipe's own 478-point meshes when the segmenter kept them (web's maths exactly), else the FaceShapes.
        val meshes = skin.meshes.filter { it.size >= 478 * 2 }
        var fwPreview = 0f
        if (meshes.isNotEmpty()) {
            for (m in meshes) fwPreview = max(fwPreview, meshExtentPx(m, preview.width.toFloat(), preview.height.toFloat()))
        } else {
            for (f in skin.faces) {
                fwPreview = max(fwPreview, faceExtentPx(f, preview.width.toFloat(), preview.height.toFloat()))
            }
        }
        if (fwPreview <= 0f) fwPreview = skin.faceDiameterPx * preview.width / max(preview.fullWidth, 1)
        if (fwPreview <= 8f) return null

        var step = max(1, ceil(fwPreview / MAX_FACE_PX).toInt())
        var box: Box
        while (true) {
            val sw = preview.width / step
            val sh = preview.height / step
            if (sw <= 0 || sh <= 0) return null
            box = skinBox(skinData, skin.width, skin.height, sw.toFloat(), sh.toFloat(), 0.3f * fwPreview / step) ?: return null
            if (box.w.toLong() * box.h <= MAX_WORK_PIXELS) break
            step++
        }
        val fw = fwPreview / step
        val fullW = preview.width / step
        val fullH = preview.height / step
        val (x0, y0, w, h) = box
        val n = w * h

        val scene = FloatArray(n * 3)
        downscale(preview, step, x0, y0, w, h, scene)
        val mask = resizeRegion(skinData, skin.width, skin.height, fullW.toFloat(), fullH.toFloat(), x0, y0, w, h)

        var logSum = 0.0
        var wSum = 0.0
        for (i in 0 until n) {
            val y = 0.2627f * scene[i * 3] + 0.678f * scene[i * 3 + 1] + 0.0593f * scene[i * 3 + 2]
            val m = if (mask[i] > 0.5f) 1.0 else 0.0
            logSum += m * ln(max(y.toDouble(), 1e-6))
            wSum += m
        }
        if (wSum < 16.0) return null

        val k = (0.35 / exp(logSum / wSum)).toFloat()
        val lin = FloatArray(n * 3)
        val lArr = FloatArray(n)
        val aArr = FloatArray(n)
        val bArr = FloatArray(n)
        val labOut = FloatArray(3)
        for (i in 0 until n) {
            val r = scene[i * 3] * k
            val g = scene[i * 3 + 1] * k
            val b = scene[i * 3 + 2] * k
            val lr = max(0f, 1.6605f * r - 0.5876f * g - 0.0728f * b)
            val lg = max(0f, -0.1246f * r + 1.1329f * g - 0.0083f * b)
            val lb = max(0f, -0.0182f * r - 0.1006f * g + 1.1187f * b)
            lin[i * 3] = lr
            lin[i * 3 + 1] = lg
            lin[i * 3 + 2] = lb
            lArr[i] = log2(0.2126f * lr + 0.7152f * lg + 0.0722f * lb + 1e-3f)
            toLab(lr, lg, lb, labOut)
            aArr[i] = labOut[1]
            bArr[i] = labOut[2]
        }

        val sArr = FloatArray(n) { smoothstep(0.35f, 0.75f, mask[it]) }
        val blur = Blur(w, h, FloatArray(n) { max(sArr[it], 1e-3f) })

        val bl = Array(BANDS.size) { idx -> blur.masked(lArr, BANDS[idx] * fw) }
        val d = Array(bl.size - 1) { j -> sub(bl[j], bl[j + 1]) }
        val spread = Array(d.size) { j ->
            val v = blur.masked(d[j], 4f * BANDS[j] * fw, squared = true)
            FloatArray(n) { sqrt(max(0f, v[it])) + 0.012f }
        }

        val faceConf = skin.face?.let {
            resizeRegion(it, skin.width, skin.height, fullW.toFloat(), fullH.toFloat(), x0, y0, w, h)
        } ?: sArr
        val isFace = gauss(faceConf, w, h, 0.02f * fw).apply {
            for (i in indices) this[i] = this[i].coerceIn(0f, 1f)
        }
        val solid = FloatArray(n) { if (sArr[it] > 0.5f) 1f else 0f }
        val inner = gauss(minFilter(solid, w, h, ((0.06f * fw).toInt() or 1) / 2), w, h, 0.03f * fw)

        // Per-face head-roll-aware anatomical masks.
        val underEye = FloatArray(n)
        val cheek = FloatArray(n)
        val lines = FloatArray(n)
        for (mesh in meshes) {
            val pt: (Int) -> Pair<Float, Float> = { i -> (mesh[i * 2] * fullW - x0) to (mesh[i * 2 + 1] * fullH - y0) }
            val frame = meshFrame(pt, meshExtentPx(mesh, fullW.toFloat(), fullH.toFloat()))
            maxInto(underEye, meshBelowEyesMask(pt, frame, 0.032f, 0.14f, w, h))
            maxInto(cheek, meshBelowEyesMask(pt, frame, 0.15f, 0.25f, w, h))
            maxInto(lines, meshLinesMask(pt, frame, w, h))
        }
        if (meshes.isEmpty()) for (f in skin.faces) {
            val pt: (FaceShape.Point) -> Pair<Float, Float> = { p -> (p.x * fullW - x0) to (p.y * fullH - y0) }
            val frame = faceFrame(f, pt, faceExtentPx(f, fullW.toFloat(), fullH.toFloat()))
            maxInto(underEye, belowEyesMask(f, pt, frame, 0.032f, 0.14f, w, h))
            maxInto(cheek, belowEyesMask(f, pt, frame, 0.15f, 0.25f, w, h))
            maxInto(lines, linesMaskRotated(f, pt, frame, w, h))
        }

        // Protection mask: preserve sharp dark moles and non-skin-hue tattoo ink.
        val aWide = blur.masked(aArr, COLOUR_BANDS[3] * fw)
        val aFine = gauss(aArr, w, h, 0.004f * fw)
        val moleRaw = FloatArray(n) { i -> smoothstep(0.5f, 0.85f, -(bl[0][i] - bl[2][i])) }
        val mole = gauss(moleRaw, w, h, 0.006f * fw)
        val core = gauss(minFilter(sArr, w, h, (max(3, (0.018f * fw).toInt()) or 1) / 2), w, h, 0.01f * fw)
        val coreKeep = FloatArray(n) { i ->
            val ink = smoothstep(3.0f, 8.0f, aWide[i] - aFine[i])
            val keep = (1f - ink) * (1f - (mole[i] * 2f).coerceIn(0f, 1f))
            core[i].coerceIn(0f, 1f) * keep
        }

        // Lines and edges, against round spots and texture: an outline of an arm, a crease, a strap, a strand of hair
        val fine = structure(blur.masked(lArr, 0.004f * fw), w, h, 0.012f * fw)

        // 1. Blemishes: dark, red or raised spots that stand out of the skin around them, looked for at two sizes. Each one
        // is taken as a whole and filled from the skin around it, except moles; how clearly it stands out says how early
        // the slider reaches it.
        val spotHit = FloatArray(n)
        for ((f0, f1) in SPOT_SCALES) {
            val dSpot = sub(blur.masked(lArr, f0 * fw), blur.masked(lArr, f1 * fw))
            val dA = sub(blur.masked(aArr, f0 * fw), blur.masked(aArr, f1 * fw))
            val spD = blur.masked(dSpot, 6.5f * f1 * fw, squared = true)
            val spA = blur.masked(dA, 9.5f * f1 * fw, squared = true)
            for (i in 0 until n) {
                if (sArr[i] < 0.5f) continue
                val z = dSpot[i] / (sqrt(max(0f, spD[i])) + 0.01f)
                val zr = dA[i] / (sqrt(max(0f, spA[i])) + 0.3f)
                val round = 1f - smoothstep(0.65f, 0.92f, fine.coherence[i])
                spotHit[i] = max(spotHit[i], max(max(-z, zr), 0.87f * z) * round)
            }
        }
        val spots = findSpots(spotHit, w, h, fw)
        val (spotL, spotA, spotB) = fillFromAround(arrayOf(lArr, aArr, bArr), spots.found, sArr, w, h, fw)
        val (spotMask, spotRank) = chooseSpots(spots, spotL, spotA, sArr, isFace, w, h, fw)

        // 2. Skin even: every detail band loses a share of its unevenness. What stands far out of its surroundings
        // (features, the edge of a hard shadow) is form and stays.
        val wide = structure(bl[2], w, h, 0.03f * fw)
        val evenL = FloatArray(n)
        for (i in 0 until n) {
            if (coreKeep[i] <= KEEP_MIN) continue
            val pattern = smoothstep(0.1f, 0.22f, min(spread[0][i], spread[1][i])) // fishnet, stubble, hair: not skin
            val edgeFine = smoothstep(0.4f, 0.75f, fine.coherence[i]) * smoothstep(0.1f, 0.3f, fine.amount[i])
            val edgeWide = smoothstep(0.4f, 0.75f, wide.coherence[i]) * smoothstep(0.1f, 0.3f, wide.amount[i])
            var sum = 0f
            for (j in d.indices) {
                val x = d[j][i]
                val a = abs(x)
                val calm = (1f - smoothstep(2.2f, 4.5f, a / spread[j][i])) * (1f - smoothstep(0.15f, 0.45f, a)) *
                    (1f - (if (j < 2) edgeFine else edgeWide)) * (1f - pattern)
                val inside = if (j < 2) 0.35f + 0.65f * inner[i] else inner[i]
                sum -= x * calm * inside * EVEN_GAIN[j]
            }
            evenL[i] = sum * (0.5f + 0.5f * isFace[i])
        }

        // 3. Redness / colour: patches of colour go, the broad colour of a face (blush, contour, a warm light) stays
        val aBand = Array(COLOUR_BANDS.size) { if (it < 3) blur.masked(aArr, COLOUR_BANDS[it] * fw) else aWide }
        val bBand = Array(COLOUR_BANDS.size) { blur.masked(bArr, COLOUR_BANDS[it] * fw) }
        val bWide = bBand[3]
        val devA = sub(aBand[0], aWide)
        val devB = sub(bBand[0], bWide)
        val spDevA = blur.masked(devA, 0.1f * fw, squared = true)
        val spDevB = blur.masked(devB, 0.1f * fw, squared = true)
        val redA = FloatArray(n)
        val redB = FloatArray(n)
        for (i in 0 until n) {
            if (coreKeep[i] <= KEEP_MIN) continue
            val za = abs(devA[i]) / (sqrt(max(0f, spDevA[i])) + 1.2f)
            val zb = abs(devB[i]) / (sqrt(max(0f, spDevB[i])) + 1.2f)
            val inside = (0.35f + 0.65f * inner[i]) * (0.4f + 0.6f * isFace[i])
            val calmA = (1f - smoothstep(3.2f, 6.0f, za)) * inside
            val calmB = (1f - smoothstep(2.6f, 5.0f, zb)) * inside
            for (j in COLOUR_GAIN.indices) {
                val da = aBand[j][i] - aBand[j + 1][i]
                val db = bBand[j][i] - bBand[j + 1][i]
                redA[i] -= da * calmA * COLOUR_GAIN[j] * (if (da > 0f) 1f else 0.7f)
                redB[i] -= db * calmB * COLOUR_GAIN[j] * 0.7f
            }
        }

        // 4. Under-eyes: a bag is a dark or tinted hollow below a bulge, wider than any detail band. The whole of it goes
        // towards the skin of the cheek right below it, the bulge less than the hollow; the fine creases in it are softened as well.
        val underEyeL = FloatArray(n)
        val underEyeA = FloatArray(n)
        val underEyeB = FloatArray(n)
        val ref = FloatArray(n) { sArr[it] * cheek[it] * (1f - underEye[it]) * (1f - underEye[it]) }
        val refAt = gauss(ref, w, h, BAG_REACH * fw)
        // Two scales, the smaller step of both: by the wide one alone light skin beside a mole or lashes was lifted too, and glowed.
        val toCheek = { x: FloatArray, near: FloatArray ->
            val sum = gauss(FloatArray(n) { x[it] * ref[it] }, w, h, BAG_REACH * fw)
            for (i in 0 until n) {
                sum[i] = if (refAt[i] > 1e-3f) smallerStep(sum[i] / refAt[i] - x[i], sum[i] / refAt[i] - near[i]) else 0f
            }
            sum
        }
        val lowA = blur.masked(aArr, 0.012f * fw)
        val lowB = blur.masked(bArr, 0.012f * fw)
        val cheekL = toCheek(bl[2], bl[1])
        val cheekA = toCheek(lowA, aBand[1])
        val cheekB = toCheek(lowB, bBand[1])
        for (i in 0 until n) {
            if (underEye[i] <= 0f || coreKeep[i] <= KEEP_MIN) continue
            var lift = 0f
            for (j in CREASE_GAIN.indices) lift -= min(d[j][i], 0f) * underEye[i] * CREASE_GAIN[j]
            val l = cheekL[i]
            // Not a deep cast shadow, nor make-up; and only where there is cheek to go by
            val paint = smoothstep(14f, 26f, hypot(cheekA[i], cheekB[i]))
            val share = underEye[i] * (1f - paint) * smoothstep(0.004f, 0.03f, refAt[i])
            lift += l * share * (if (l > 0f) BAG_HOLLOW else BAG_BULGE) * (1f - smoothstep(1.1f, 2.2f, abs(l)))
            underEyeL[i] = lift
            // Lightened skin gets more colourful with it (a and b grow with the cube root of the light): half of that is taken back
            val grown = 0.5f * (2f.pow(lift / 3f) - 1f)
            underEyeA[i] = cheekA[i] * share * BAG_COLOUR - lowA[i] * grown
            underEyeB[i] = cheekB[i] * share * BAG_COLOUR - lowB[i] * grown
        }

        // 5. Anatomical Lines & Wrinkles
        val linesL = FloatArray(n)
        for (j in 0..3) {
            val dj = d[j]
            val sj = spread[j]
            for (i in 0 until n) {
                if (lines[i] > 0f) {
                    val z = dj[i] / sj[i]
                    linesL[i] -= dj[i] * (smoothstep(0.2f, 1.8f, -z) + 0.6f * smoothstep(0.2f, 1.8f, z)) * lines[i] * 0.9f
                }
            }
        }

        // 6. Shine / Oily Hot-Spots
        val shineL = FloatArray(n)
        val shineA = FloatArray(n)
        val shineB = FloatArray(n)
        val lWide = bl[4]
        val lFine = bl[1]
        for (i in 0 until n) {
            if (coreKeep[i] <= KEEP_MIN) continue
            val excessL = lFine[i] - lWide[i]
            if (excessL <= 0.14f) continue
            val chromaLocal = hypot(aArr[i], bArr[i])
            val chromaSurround = hypot(aWide[i], bWide[i])
            val desatRatio = chromaLocal / max(chromaSurround, 2.0f)
            val lGate = smoothstep(0.16f, 0.55f, excessL)
            val cGate = 1f - smoothstep(0.65f, 1.05f, desatRatio)
            val wt = lGate * (0.35f + 0.65f * cGate) * (0.4f + 0.6f * inner[i])
            if (wt <= 1e-3f) continue
            shineL[i] = -excessL * wt * 0.72f
            shineA[i] = (aWide[i] - aArr[i]) * wt * 0.55f
            shineB[i] = (bWide[i] - bArr[i]) * wt * 0.55f
        }

        val fullMask = resize(skinData, skin.width, skin.height, fullW, fullH)
        val template = ShortArray(fullW * fullH * 4)
        for (i in fullMask.indices) template[i * 4] = floatToHalf(fullMask[i])
        return PortraitBasis(
            mapW = fullW, mapH = fullH, x0 = x0, y0 = y0, w = w, h = h,
            template = template, k = k, scene = scene, lin = lin, coreKeep = coreKeep,
            spotMask = spotMask, spotRank = spotRank,
            spotL = spotL, spotA = spotA, spotB = spotB,
            evenL = evenL, redA = redA, redB = redB,
            underEyeL = underEyeL, underEyeA = underEyeA, underEyeB = underEyeB,
            linesL = linesL, shineL = shineL, shineA = shineA, shineB = shineB,
        )
    }

    /**
     * Stage 2: Fast synchronous composition (< 5 ms) of [basis] at modular [weights] into a GPU-ready [RetouchMap].
     */
    fun compose(basis: PortraitBasis, weights: PortraitWeights): RetouchMap {
        val mapW = basis.mapW
        val mapH = basis.mapH
        val out = ByteBuffer.allocateDirect(mapW * mapH * 8).order(ByteOrder.nativeOrder()).asShortBuffer()
        out.put(basis.template).position(0)

        val wb = (weights.blemishes / 100f).coerceIn(0f, 1.5f)
        val we = (weights.skinEven / 100f).coerceIn(0f, 1.5f)
        val wr = (weights.redness / 100f).coerceIn(0f, 1.5f)
        val wu = (weights.underEye / 100f).coerceIn(0f, 1.5f)
        val wl = (weights.lines / 100f).coerceIn(0f, 1.5f)
        val ws = (weights.shine / 100f).coerceIn(0f, 1.5f)
        if (wb == 0f && we == 0f && wr == 0f && wu == 0f && wl == 0f && ws == 0f) {
            return RetouchMap(mapW, mapH, out, 100f)
        }

        val maxEv = 0.85f
        val n = basis.w * basis.h
        val k = basis.k
        val lab = FloatArray(3)
        val rgb1 = FloatArray(3)
        for (i in 0 until n) {
            val c = basis.coreKeep[i]
            if (c <= KEEP_MIN) continue
            val sp = spotWeight(wb, basis.spotMask[i], basis.spotRank[i])
            val rest = 1f - sp // a healed spot has no unevenness of its own left
            val dL = sp * basis.spotL[i] + rest * (we * basis.evenL[i] + wl * basis.linesL[i]) +
                wu * basis.underEyeL[i] + ws * basis.shineL[i]
            val dA = sp * basis.spotA[i] + rest * wr * basis.redA[i] + wu * basis.underEyeA[i] + ws * basis.shineA[i]
            val dB = sp * basis.spotB[i] + rest * wr * basis.redB[i] + wu * basis.underEyeB[i] + ws * basis.shineB[i]
            val el = (dL * c).coerceIn(-maxEv, maxEv)
            val ea = (dA * c).coerceIn(-18f, 18f)
            val eb = (dB * c).coerceIn(-18f, 18f)
            if (abs(el) < 1e-4f && abs(ea) < 1e-3f && abs(eb) < 1e-3f) continue

            val gain = 2f.pow(el)
            val r0 = basis.lin[i * 3]
            val g0 = basis.lin[i * 3 + 1]
            val b0 = basis.lin[i * 3 + 2]
            toLab(r0 * gain, g0 * gain, b0 * gain, lab)
            fromLab(lab[0], lab[1] + ea, lab[2] + eb, rgb1)
            val dr = rgb1[0] - r0
            val dg = rgb1[1] - g0
            val db = rgb1[2] - b0
            val rS = basis.scene[i * 3]
            val gS = basis.scene[i * 3 + 1]
            val bS = basis.scene[i * 3 + 2]
            val nr = rS + (0.6274f * dr + 0.3293f * dg + 0.0433f * db) / k
            val ng = gS + (0.0691f * dr + 0.9195f * dg + 0.0114f * db) / k
            val nb = bS + (0.0164f * dr + 0.088f * dg + 0.8956f * db) / k
            val o = ((basis.y0 + i / basis.w) * mapW + basis.x0 + (i % basis.w)) * 4
            out.put(o + 1, floatToHalf(logRatio(nr, rS)))
            out.put(o + 2, floatToHalf(logRatio(ng, gS)))
            out.put(o + 3, floatToHalf(logRatio(nb, bS)))
        }
        return RetouchMap(mapW, mapH, out, 100f)
    }

    /** Convenience one-shot builder for modular [weights]. */
    fun buildMap(preview: PreviewImage, skin: SkinMask, weights: PortraitWeights): RetouchMap? {
        if (!weights.isActive || !skin.hasSkin) return null
        val basis = analyze(preview, skin) ?: return null
        return compose(basis, weights)
    }

    /** Legacy one-shot builder for a single master [strength] 1..100. */
    fun buildMap(preview: PreviewImage, skin: SkinMask, strength: Float): RetouchMap? {
        val weights = PortraitWeights.fromMaster(strength)
        if (!weights.isActive || !skin.hasSkin) return null
        val basis = analyze(preview, skin) ?: return null
        return compose(basis, weights).withStrength(strength)
    }

    /** How far a spot of [rank] is healed at Blemishes [wb] (0..1): the obvious ones from the start, faint ones last, all at 1. */
    private fun spotWeight(wb: Float, mask: Float, rank: Float): Float {
        if (wb <= 0f || mask <= 0f) return 0f
        return min(1f, mask * wb * smoothstep(0f, 0.35f, 1.35f * wb - (1f - rank)))
    }

    /**
     * Spot k is order[from[k]] .. order[from[k + 1] - 1], pixels; [found] has all spots (0..1), a little larger than found
     * and with a soft edge.
     */
    private class Spots(val order: IntArray, val from: List<Int>, val peak: List<Float>, val found: FloatArray)

    /**
     * The spots in [hit] (how far each pixel stands out, in local spreads): connected pixels over SPOT_MIN that are neither
     * too large nor long and thin.
     */
    private fun findSpots(hit: FloatArray, w: Int, h: Int, fw: Float): Spots {
        val n = w * h
        val found = FloatArray(n)
        val seen = BooleanArray(n)
        val order = IntArray(n)
        val from = mutableListOf(0)
        val peaks = mutableListOf<Float>()
        val maxArea = (SPOT_MAX_SIZE * fw) * (SPOT_MAX_SIZE * fw)
        var first = 0
        for (start in 0 until n) {
            if (seen[start] || hit[start] < SPOT_MIN) continue
            var next = first
            var end = first + 1
            order[first] = start
            seen[start] = true
            var peak = 0f
            var sx = 0.0
            var sy = 0.0
            var sxx = 0.0
            var syy = 0.0
            var sxy = 0.0
            val x0 = start % w
            val y0 = start / w
            while (next < end) {
                val i = order[next++]
                val xi = i % w
                val yi = i / w
                val x = (xi - x0).toDouble()
                val y = (yi - y0).toDouble()
                peak = max(peak, hit[i])
                sx += x
                sy += y
                sxx += x * x
                syy += y * y
                sxy += x * y
                for (k in 0 until 4) {
                    val nx = xi + (if (k == 0) -1 else if (k == 1) 1 else 0)
                    val ny = yi + (if (k == 2) -1 else if (k == 3) 1 else 0)
                    if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue
                    val j = ny * w + nx
                    if (seen[j] || hit[j] < SPOT_MIN) continue
                    seen[j] = true
                    order[end++] = j
                }
            }
            val count = end - first
            if (count > maxArea) continue
            // 1/12: a pixel's own extent, so that a spot of one or two pixels isn't "long"
            val cxx = sxx / count - (sx / count) * (sx / count) + 1.0 / 12
            val cyy = syy / count - (sy / count) * (sy / count) + 1.0 / 12
            val cxy = sxy / count - (sx / count) * (sy / count)
            val root = sqrt((cxx - cyy) * (cxx - cyy) + 4 * cxy * cxy)
            if (cxx + cyy + root > SPOT_MAX_LENGTH * SPOT_MAX_LENGTH * (cxx + cyy - root)) continue
            for (q in first until end) found[order[q]] = 1f
            peaks.add(peak)
            from.add(end)
            first = end
        }
        return Spots(order, from, peaks, growSoft(found, w, h, fw))
    }

    /**
     * Which of the spots Blemishes takes, judged by what healing each would change: not moles, nothing that touches the edge
     * of the skin (nostrils, corners of the eyes, hair), and less off the face. Returns the mask and each spot's rank.
     */
    private fun chooseSpots(
        s: Spots, dL: FloatArray, dA: FloatArray, skin: FloatArray, isFace: FloatArray, w: Int, h: Int, fw: Float,
    ): Pair<FloatArray, FloatArray> {
        val mask = FloatArray(w * h)
        val rank = FloatArray(w * h)
        for (k in s.peak.indices) {
            var l = 0f
            var a = 0f
            var face = 0f
            var inside = 1f
            val count = s.from[k + 1] - s.from[k]
            for (q in s.from[k] until s.from[k + 1]) {
                val i = s.order[q]
                l += dL[i]
                a += dA[i]
                face += isFace[i]
                inside = min(inside, skin[i])
            }
            // A mole is very dark, or dark and brown; a pimple is less dark, and red (healing it takes a* down)
            val dark = l / count
            val brown = smoothstep(-2.5f, -0.5f, a / count)
            val mole = max(smoothstep(0.35f, 0.6f, dark), smoothstep(0.15f, 0.3f, dark) * brown)
            val take = (1f - mole) * smoothstep(0.6f, 0.85f, inside) * (0.4f + 0.6f * face / count)
            val p = smoothstep(SPOT_MIN, SPOT_OBVIOUS, s.peak[k])
            for (q in s.from[k] until s.from[k + 1]) {
                mask[s.order[q]] = take
                rank[s.order[q]] = take * p
            }
        }
        val soft = growSoft(mask, w, h, fw)
        val ranks = growSoft(rank, w, h, fw)
        for (i in ranks.indices) ranks[i] = if (soft[i] > 1e-3f) ranks[i] / soft[i] else 0f
        return soft to ranks
    }

    private fun growSoft(x: FloatArray, w: Int, h: Int, fw: Float): FloatArray =
        gauss(maxFilter(x, w, h, max(1, (0.0035f * fw).roundToInt())), w, h, 0.002f * fw)

    /** What brings each of [xs] to the skin around the spots in [mask], keeping the finest texture; 0 away from them. */
    private fun fillFromAround(
        xs: Array<FloatArray>, mask: FloatArray, skin: FloatArray, w: Int, h: Int, fw: Float,
    ): List<FloatArray> {
        val clean = FloatArray(mask.size) { i -> max(1e-4f, skin[i] * (1f - mask[i]) * (1f - mask[i])) }
        val weight = gauss(clean, w, h, 0.01f * fw)
        return xs.map { x ->
            val sum = gauss(mul(x, clean), w, h, 0.01f * fw)
            val out = gauss(x, w, h, 0.0015f * fw)
            for (i in out.indices) out[i] = if (mask[i] > 1e-3f) sum[i] / weight[i] - out[i] else 0f
            out
        }
    }

    private fun maxFilter(src: FloatArray, w: Int, h: Int, r: Int): FloatArray {
        val low = minFilter(FloatArray(src.size) { -src[it] }, w, h, r)
        for (i in low.indices) low[i] = -low[i]
        return low
    }

    private class Structure(val coherence: FloatArray, val amount: FloatArray)

    /**
     * What the detail of [x] looks like within about [sigma]: coherence 0 (a round spot, texture) .. 1 (a line, an edge),
     * from the structure tensor, and its amount, about how much [x] changes over one sigma.
     */
    private fun structure(x: FloatArray, w: Int, h: Int, sigma: Float): Structure {
        val n = w * h
        val xx = FloatArray(n)
        val yy = FloatArray(n)
        val xy = FloatArray(n)
        for (y in 0 until h) {
            val row = y * w
            val up = max(0, y - 1) * w
            val down = min(h - 1, y + 1) * w
            for (c in 0 until w) {
                val gx = (x[row + min(w - 1, c + 1)] - x[row + max(0, c - 1)]) / 2f
                val gy = (x[down + c] - x[up + c]) / 2f
                xx[row + c] = gx * gx
                yy[row + c] = gy * gy
                xy[row + c] = gx * gy
            }
        }
        val jxx = gauss(xx, w, h, sigma)
        val jyy = gauss(yy, w, h, sigma)
        val jxy = gauss(xy, w, h, sigma)
        for (i in 0 until n) {
            val trace = max(0f, jxx[i] + jyy[i])
            jyy[i] = hypot(jxx[i] - jyy[i], 2f * jxy[i]) / (trace + 1e-9f)
            jxx[i] = sqrt(trace) * sigma
        }
        return Structure(coherence = jyy, amount = jxx)
    }

    private fun log2(x: Float): Float = ln(x) * INV_LN2

    /** IEEE binary16 of [f], rounded to nearest even (no NaN payloads; overflow to infinity). */
    internal fun floatToHalf(f: Float): Short {
        val bits = f.toRawBits()
        val sign = (bits ushr 16) and 0x8000
        val abs = bits and 0x7FFFFFFF
        if (abs >= 0x7F800000) return (sign or 0x7C00 or (if (abs > 0x7F800000) 0x200 else 0)).toShort()
        if (abs >= 0x477FF000) return (sign or 0x7C00).toShort() // rounds past 65504
        if (abs < 0x38800000) { // subnormal half (or zero)
            if (abs < 0x33000000) return sign.toShort()
            val e = abs ushr 23
            val m = (abs and 0x7FFFFF) or 0x800000
            val shift = 126 - e
            val half = m ushr shift
            val rem = m and ((1 shl shift) - 1)
            val mid = 1 shl (shift - 1)
            val rounded = if (rem > mid || (rem == mid && (half and 1) != 0)) half + 1 else half
            return (sign or rounded).toShort()
        }
        val e = (abs ushr 23) - 112
        val m = abs and 0x7FFFFF
        var h = (e shl 10) or (m ushr 13)
        val rem = m and 0x1FFF
        if (rem > 0x1000 || (rem == 0x1000 && (h and 1) != 0)) h++
        return (sign or h).toShort()
    }

    internal fun halfToFloat(h: Short): Float {
        val bits = h.toInt() and 0xFFFF
        val sign = if (bits and 0x8000 != 0) -1f else 1f
        val e = (bits ushr 10) and 0x1F
        val m = bits and 0x3FF
        return when (e) {
            0 -> sign * m * HALF_SUBNORMAL
            31 -> if (m == 0) sign * Float.POSITIVE_INFINITY else Float.NaN
            else -> sign * Float.fromBits(((e + 112) shl 23) or (m shl 13))
        }
    }

    private const val HALF_SUBNORMAL = 5.9604645e-8f // 2^-24

    internal fun encodeHalves(data: FloatArray): ShortBuffer {
        val out = ByteBuffer.allocateDirect(data.size * 2).order(ByteOrder.nativeOrder()).asShortBuffer()
        for (i in data.indices) out.put(i, floatToHalf(data[i]))
        return out
    }

    /** log2(to / from), limited to +-1 EV; 0 where the pixel is (near) black. */
    private fun logRatio(to: Float, from: Float): Float {
        if (from <= 1e-6f) return 0f
        return log2(max(to, from * 0.5f) / from).coerceIn(-1f, 1f)
    }

    // Head-roll-aware face coordinate frames & anatomical regions (work pixels)

    private class FaceFrame(val rx: Float, val ry: Float, val dx: Float, val dy: Float, val fw: Float)

    private fun faceExtentPx(f: FaceShape, w: Float, h: Float): Float {
        var span = f.width * w
        val rOut = f.lowerLidRight.firstOrNull()
        val lOut = f.lowerLidLeft.firstOrNull()
        if (rOut != null && lOut != null) {
            val eyeSpan = hypot((lOut.x - rOut.x) * w, (lOut.y - rOut.y) * h)
            span = max(span, eyeSpan * 1.65f)
        }
        return span
    }

    private fun faceFrame(f: FaceShape, pt: (FaceShape.Point) -> Pair<Float, Float>, fw: Float): FaceFrame {
        val rOut = pt(f.lowerLidRight.firstOrNull() ?: f.glabella)
        val lOut = pt(f.lowerLidLeft.firstOrNull() ?: f.glabella)
        val ex = lOut.first - rOut.first
        val ey = lOut.second - rOut.second
        val eLen = hypot(ex, ey)
        val rx = if (eLen > 1e-3f) ex / eLen else 1f
        val ry = if (eLen > 1e-3f) ey / eLen else 0f
        var dx = -ry
        var dy = rx
        val g = pt(f.glabella)
        val mR = pt(f.marionetteRight)
        val mL = pt(f.marionetteLeft)
        val chinX = (mR.first + mL.first) * 0.5f
        val chinY = (mR.second + mL.second) * 0.5f
        if ((chinX - g.first) * dx + (chinY - g.second) * dy < 0f) {
            dx = -dx
            dy = -dy
        }
        return FaceFrame(rx, ry, dx, dy, fw)
    }

    /** The smaller of two steps in the same direction; none where they disagree. */
    private fun smallerStep(a: Float, b: Float): Float = if (a * b <= 0f) 0f else if (a > 0f) min(a, b) else max(a, b)

    /** The skin below both eyes from [from] to [to] face widths under the lower lids, with soft edges. */
    private fun belowEyesMask(
        f: FaceShape, pt: (FaceShape.Point) -> Pair<Float, Float>, frame: FaceFrame, from: Float, to: Float, w: Int, h: Int,
    ): FloatArray {
        val m = FloatArray(w * h)
        val fw = frame.fw
        for (lid in listOf(f.lowerLidRight, f.lowerLidLeft)) {
            if (lid.isEmpty()) continue
            val pts = lid.map(pt)
            val cx = pts.sumOf { it.first.toDouble() }.toFloat() / pts.size
            val cy = pts.sumOf { it.second.toDouble() }.toFloat() / pts.size
            val top = pts.map { (it.first + frame.dx * from * fw) to (it.second + frame.dy * from * fw) }
            val bottom = pts.map {
                (cx + (it.first - cx) * 1.15f + frame.dx * to * fw) to
                    (cy + (it.second - cy) * 1.15f + frame.dy * to * fw)
            }.reversed()
            fillPolygon(m, w, h, top + bottom)
        }
        return gauss(m, w, h, 0.02f * fw)
    }

    private fun linesMaskRotated(
        f: FaceShape, pt: (FaceShape.Point) -> Pair<Float, Float>, frame: FaceFrame, w: Int, h: Int,
    ): FloatArray {
        val m = FloatArray(w * h)
        val rx = frame.rx
        val ry = frame.ry
        val dx = frame.dx
        val dy = frame.dy
        val fw = frame.fw
        fillCircle(m, w, h, pt(f.glabella), 0.075f * fw)
        val fh = pt(f.forehead)
        fillCapsule(
            m, w, h,
            (fh.first - rx * 0.22f * fw) to (fh.second - ry * 0.22f * fw),
            (fh.first + rx * 0.22f * fw) to (fh.second + ry * 0.22f * fw),
            0.085f * fw,
        )
        val nR = pt(f.nasolabialRight)
        val nL = pt(f.nasolabialLeft)
        fillCapsule(
            m, w, h,
            (nR.first + rx * 0.02f * fw - dx * 0.045f * fw) to (nR.second + ry * 0.02f * fw - dy * 0.045f * fw),
            (nR.first - rx * 0.02f * fw + dx * 0.045f * fw) to (nR.second - ry * 0.02f * fw + dy * 0.045f * fw),
            0.048f * fw,
        )
        fillCapsule(
            m, w, h,
            (nL.first - rx * 0.02f * fw - dx * 0.045f * fw) to (nL.second - ry * 0.02f * fw - dy * 0.045f * fw),
            (nL.first + rx * 0.02f * fw + dx * 0.045f * fw) to (nL.second + ry * 0.02f * fw + dy * 0.045f * fw),
            0.048f * fw,
        )
        f.lowerLidRight.firstOrNull()?.let { rOutPt ->
            val rOut = pt(rOutPt)
            fillCapsule(
                m, w, h,
                (rOut.first - rx * 0.03f * fw) to (rOut.second - ry * 0.03f * fw),
                (rOut.first - rx * 0.11f * fw) to (rOut.second - ry * 0.11f * fw),
                0.042f * fw,
            )
        }
        f.lowerLidLeft.firstOrNull()?.let { lOutPt ->
            val lOut = pt(lOutPt)
            fillCapsule(
                m, w, h,
                (lOut.first + rx * 0.03f * fw) to (lOut.second + ry * 0.03f * fw),
                (lOut.first + rx * 0.11f * fw) to (lOut.second + ry * 0.11f * fw),
                0.042f * fw,
            )
        }
        val mR = pt(f.marionetteRight)
        val mL = pt(f.marionetteLeft)
        fillCapsule(
            m, w, h,
            (mR.first - dx * 0.045f * fw) to (mR.second - dy * 0.045f * fw),
            (mR.first + dx * 0.045f * fw) to (mR.second + dy * 0.045f * fw),
            0.045f * fw,
        )
        fillCapsule(
            m, w, h,
            (mL.first - dx * 0.045f * fw) to (mL.second - dy * 0.045f * fw),
            (mL.first + dx * 0.045f * fw) to (mL.second + dy * 0.045f * fw),
            0.045f * fw,
        )
        return gauss(m, w, h, 0.026f * fw)
    }

    // The same regions from MediaPipe's full mesh: a line-for-line port of web's PortraitRetouch.ts (faceExtentPx,
    // faceFrameFromMesh, belowEyesMask, linesMaskRotated), so Android matches the web (PortraitRetouchParityTest).

    private val RIGHT_LOWER_LID = intArrayOf(33, 7, 163, 144, 145, 153, 154, 155, 133)
    private val LEFT_LOWER_LID = intArrayOf(263, 249, 390, 373, 374, 380, 381, 382, 362)

    /** Face width in pixels of a [w] x [h] image: cheekbone to cheekbone, the mesh's width, or 3/4 of its height. */
    private fun meshExtentPx(f: FloatArray, w: Float, h: Float): Float {
        val dCheek = hypot((f[454 * 2] - f[234 * 2]) * w, (f[454 * 2 + 1] - f[234 * 2 + 1]) * h)
        var minX = Float.POSITIVE_INFINITY
        var maxX = Float.NEGATIVE_INFINITY
        var minY = Float.POSITIVE_INFINITY
        var maxY = Float.NEGATIVE_INFINITY
        var i = 0
        while (i + 1 < f.size) {
            minX = min(minX, f[i] * w)
            maxX = max(maxX, f[i] * w)
            minY = min(minY, f[i + 1] * h)
            maxY = max(maxY, f[i + 1] * h)
            i += 2
        }
        return max(dCheek, max(maxX - minX, (maxY - minY) * 0.75f))
    }

    private fun meshFrame(pt: (Int) -> Pair<Float, Float>, fw: Float): FaceFrame {
        val rOuter = pt(33)
        val lOuter = pt(263)
        val ex = lOuter.first - rOuter.first
        val ey = lOuter.second - rOuter.second
        val eLen = hypot(ex, ey)
        val rx = if (eLen > 1e-3f) ex / eLen else 1f
        val ry = if (eLen > 1e-3f) ey / eLen else 0f
        var dx = -ry
        var dy = rx
        val glab = pt(9)
        val chin = pt(152)
        if ((chin.first - glab.first) * dx + (chin.second - glab.second) * dy < 0f) {
            dx = -dx
            dy = -dy
        }
        return FaceFrame(rx, ry, dx, dy, fw)
    }

    private fun meshBelowEyesMask(
        pt: (Int) -> Pair<Float, Float>, frame: FaceFrame, from: Float, to: Float, w: Int, h: Int,
    ): FloatArray {
        val m = FloatArray(w * h)
        val fw = frame.fw
        for (lid in arrayOf(RIGHT_LOWER_LID, LEFT_LOWER_LID)) {
            val pts = lid.map(pt)
            val cx = pts.fold(0f) { s, p -> s + p.first } / pts.size
            val cy = pts.fold(0f) { s, p -> s + p.second } / pts.size
            val top = pts.map { (it.first + frame.dx * from * fw) to (it.second + frame.dy * from * fw) }
            val bottom = pts.map {
                (cx + (it.first - cx) * 1.15f + frame.dx * to * fw) to
                    (cy + (it.second - cy) * 1.15f + frame.dy * to * fw)
            }.reversed()
            fillPolygon(m, w, h, top + bottom)
        }
        return gauss(m, w, h, 0.02f * fw)
    }

    private fun meshLinesMask(pt: (Int) -> Pair<Float, Float>, frame: FaceFrame, w: Int, h: Int): FloatArray {
        val m = FloatArray(w * h)
        val rx = frame.rx
        val ry = frame.ry
        val dx = frame.dx
        val dy = frame.dy
        val fw = frame.fw
        fun mid(a: Int, b: Int) = ((pt(a).first + pt(b).first) / 2) to ((pt(a).second + pt(b).second) / 2)
        fun toward(a: Int, b: Int, t: Float) =
            (pt(a).first + (pt(b).first - pt(a).first) * t) to (pt(a).second + (pt(b).second - pt(a).second) * t)
        // Glabella (between the brows)
        fillCircle(m, w, h, mid(9, 8), 0.075f * fw)
        // Forehead: a capsule above the brows along the face's right vector
        val fh = toward(151, 9, -0.25f)
        fillCapsule(
            m, w, h,
            (fh.first - rx * 0.22f * fw) to (fh.second - ry * 0.22f * fw),
            (fh.first + rx * 0.22f * fw) to (fh.second + ry * 0.22f * fw),
            0.085f * fw,
        )
        // Nasolabial folds: nose wing to mouth corner
        fillCapsule(m, w, h, pt(205), pt(216), 0.048f * fw)
        fillCapsule(m, w, h, pt(425), pt(436), 0.048f * fw)
        // Crow's feet: outward from the outer eye corners
        val rOut = pt(33)
        val lOut = pt(263)
        fillCapsule(
            m, w, h,
            (rOut.first - rx * 0.03f * fw) to (rOut.second - ry * 0.03f * fw),
            (rOut.first - rx * 0.11f * fw) to (rOut.second - ry * 0.11f * fw),
            0.042f * fw,
        )
        fillCapsule(
            m, w, h,
            (lOut.first + rx * 0.03f * fw) to (lOut.second + ry * 0.03f * fw),
            (lOut.first + rx * 0.11f * fw) to (lOut.second + ry * 0.11f * fw),
            0.042f * fw,
        )
        // Marionette lines: down from the mouth corners
        val mR = pt(57)
        val mL = pt(287)
        fillCapsule(
            m, w, h,
            (mR.first + dx * 0.02f * fw) to (mR.second + dy * 0.02f * fw),
            (mR.first + dx * 0.11f * fw) to (mR.second + dy * 0.11f * fw),
            0.045f * fw,
        )
        fillCapsule(
            m, w, h,
            (mL.first + dx * 0.02f * fw) to (mL.second + dy * 0.02f * fw),
            (mL.first + dx * 0.11f * fw) to (mL.second + dy * 0.11f * fw),
            0.045f * fw,
        )
        return gauss(m, w, h, 0.026f * fw)
    }

    private fun fillCapsule(m: FloatArray, w: Int, h: Int, a: Pair<Float, Float>, b: Pair<Float, Float>, r: Float) {
        if (w <= 0 || h <= 0) return
        val vx = b.first - a.first
        val vy = b.second - a.second
        val len2 = vx * vx + vy * vy
        val r2 = r * r
        val x0 = max(0, floor(min(a.first, b.first) - r).toInt())
        val x1 = min(w - 1, ceil(max(a.first, b.first) + r).toInt())
        val y0 = max(0, floor(min(a.second, b.second) - r).toInt())
        val y1 = min(h - 1, ceil(max(a.second, b.second) + r).toInt())
        if (y0 > y1 || x0 > x1) return
        for (y in y0..y1) {
            for (x in x0..x1) {
                val t = if (len2 > 1e-6f) (((x - a.first) * vx + (y - a.second) * vy) / len2).coerceIn(0f, 1f) else 0f
                val ex = x - (a.first + t * vx)
                val ey = y - (a.second + t * vy)
                if (ex * ex + ey * ey <= r2) m[y * w + x] = 1f
            }
        }
    }

    private fun fillCircle(m: FloatArray, w: Int, h: Int, c: Pair<Float, Float>, r: Float) {
        if (w <= 0 || h <= 0) return
        val r2 = r * r
        val y0 = max(0, floor(c.second - r).toInt())
        val y1 = min(h - 1, ceil(c.second + r).toInt())
        val x0 = max(0, floor(c.first - r).toInt())
        val x1 = min(w - 1, ceil(c.first + r).toInt())
        if (y0 > y1 || x0 > x1) return
        for (y in y0..y1) {
            for (x in x0..x1) {
                val dx = x - c.first
                val dy = y - c.second
                if (dx * dx + dy * dy <= r2) m[y * w + x] = 1f
            }
        }
    }

    internal fun fillPolygon(m: FloatArray, w: Int, h: Int, pts: List<Pair<Float, Float>>, value: Float = 1f) {
        if (pts.isEmpty() || w <= 0 || h <= 0) return
        val minY = pts.minOf { it.second }
        val maxY = pts.maxOf { it.second }
        val y0 = max(0, floor(minY).toInt())
        val y1 = min(h - 1, ceil(maxY).toInt())
        if (y0 > y1) return
        val xs = ArrayList<Float>(pts.size)
        for (y in y0..y1) {
            val py = y + 0.5f
            xs.clear()
            for (i in pts.indices) {
                val (ax, ay) = pts[i]
                val (bx, by) = pts[(i + 1) % pts.size]
                if ((ay <= py) != (by <= py)) xs.add(ax + (py - ay) / (by - ay) * (bx - ax))
            }
            xs.sort()
            var i = 0
            while (i + 1 < xs.size) {
                val from = max(0, ceil(xs[i] - 0.5f).toInt())
                val to = min(w - 1, floor(xs[i + 1] - 0.5f).toInt())
                for (x in from..to) m[y * w + x] = value
                i += 2
            }
        }
    }

    private fun maxInto(a: FloatArray, b: FloatArray) {
        for (i in a.indices) if (b[i] > a[i]) a[i] = b[i]
    }

    private fun sub(a: FloatArray, b: FloatArray) = FloatArray(a.size) { a[it] - b[it] }
    private fun mul(a: FloatArray, b: FloatArray) = FloatArray(a.size) { a[it] * b[it] }

    // Colour: linear sRGB <-> CIE Lab (D65)

    private const val XN = 0.950456f
    private const val ZN = 1.088754f
    private fun labF(t: Float): Float = if (t > 0.008856f) cbrt(t.toDouble()).toFloat() else 7.787f * t + 16f / 116f
    private fun labFInv(f: Float): Float = if (f > 0.206893f) f * f * f else (f - 16f / 116f) / 7.787f

    internal fun toLab(r: Float, g: Float, b: Float, out: FloatArray) {
        val x = (0.412453f * r + 0.35758f * g + 0.180423f * b) / XN
        val y = 0.212671f * r + 0.71516f * g + 0.072169f * b
        val z = (0.019334f * r + 0.119193f * g + 0.950227f * b) / ZN
        val fy = labF(y)
        out[0] = if (y > 0.008856f) 116f * fy - 16f else 903.3f * y
        out[1] = 500f * (labF(x) - fy)
        out[2] = 200f * (fy - labF(z))
    }

    internal fun fromLab(l: Float, a: Float, bb: Float, out: FloatArray) {
        val fy = (l + 16f) / 116f
        val x = labFInv(fy + a / 500f) * XN
        val y = if (l > 7.9996f) fy * fy * fy else l / 903.3f
        val z = labFInv(fy - bb / 200f) * ZN
        out[0] = 3.240479f * x - 1.53715f * y - 0.498535f * z
        out[1] = -0.969256f * x + 1.875991f * y + 0.041556f * z
        out[2] = 0.055648f * x - 0.204043f * y + 1.057311f * z
    }

    // Image helpers

    private data class Box(val x0: Int, val y0: Int, val w: Int, val h: Int)

    private fun skinBox(skin: FloatArray, sw: Int, sh: Int, mapW: Float, mapH: Float, margin: Float): Box? {
        var minX = Int.MAX_VALUE
        var minY = Int.MAX_VALUE
        var maxX = Int.MIN_VALUE
        var maxY = Int.MIN_VALUE
        for (y in 0 until sh) {
            for (x in 0 until sw) {
                if (skin[y * sw + x] >= 0.05f) {
                    if (x < minX) minX = x
                    if (x + 1 > maxX) maxX = x + 1
                    if (y < minY) minY = y
                    if (y + 1 > maxY) maxY = y + 1
                }
            }
        }
        if (minX > maxX) return null
        val fullW = mapW.toInt()
        val fullH = mapH.toInt()
        val sx = mapW / sw
        val sy = mapH / sh
        val x0 = max(0, floor(minX * sx - margin).toInt())
        val y0 = max(0, floor(minY * sy - margin).toInt())
        val x1 = min(fullW, ceil(maxX * sx + margin).toInt())
        val y1 = min(fullH, ceil(maxY * sy + margin).toInt())
        return if (x1 > x0 && y1 > y0) Box(x0, y0, x1 - x0, y1 - y0) else null
    }

    private fun resizeRegion(
        src: FloatArray, sw: Int, sh: Int, fullW: Float, fullH: Float, x0: Int, y0: Int, w: Int, h: Int,
    ): FloatArray {
        val out = FloatArray(w * h)
        val fw = fullW.toInt().toFloat()
        val fh = fullH.toInt().toFloat()
        for (y in 0 until h) {
            val fy = ((y0 + y + 0.5f) * sh / fh - 0.5f).coerceIn(0f, sh - 1f)
            val ya = fy.toInt()
            val yb = min(ya + 1, sh - 1)
            val ty = fy - ya
            for (x in 0 until w) {
                val fx = ((x0 + x + 0.5f) * sw / fw - 0.5f).coerceIn(0f, sw - 1f)
                val xa = fx.toInt()
                val xb = min(xa + 1, sw - 1)
                val tx = fx - xa
                val top = src[ya * sw + xa] * (1f - tx) + src[ya * sw + xb] * tx
                val bottom = src[yb * sw + xa] * (1f - tx) + src[yb * sw + xb] * tx
                out[y * w + x] = top * (1f - ty) + bottom * ty
            }
        }
        return out
    }

    private fun downscale(image: PreviewImage, step: Int, x0: Int, y0: Int, w: Int, h: Int, out: FloatArray) {
        val sw = image.width
        val inv = 1f / (step * step)
        val halves = image.pixels.duplicate().order(ByteOrder.nativeOrder()).asShortBuffer()
        for (y in 0 until h) {
            for (x in 0 until w) {
                var r = 0f
                var g = 0f
                var b = 0f
                for (j in 0 until step) {
                    for (i in 0 until step) {
                        val s = (((y0 + y) * step + j) * sw + (x0 + x) * step + i) * 3
                        r += SceneAnalyzer.halfToFloat(halves.get(s))
                        g += SceneAnalyzer.halfToFloat(halves.get(s + 1))
                        b += SceneAnalyzer.halfToFloat(halves.get(s + 2))
                    }
                }
                val o = (y * w + x) * 3
                out[o] = max(0f, r * inv)
                out[o + 1] = max(0f, g * inv)
                out[o + 2] = max(0f, b * inv)
            }
        }
    }

    internal fun resize(src: FloatArray, sw: Int, sh: Int, dw: Int, dh: Int): FloatArray {
        val out = FloatArray(dw * dh)
        for (y in 0 until dh) {
            val fy = ((y + 0.5f) * sh / dh - 0.5f).coerceIn(0f, sh - 1f)
            val y0 = fy.toInt()
            val y1 = min(y0 + 1, sh - 1)
            val ty = fy - y0
            for (x in 0 until dw) {
                val fx = ((x + 0.5f) * sw / dw - 0.5f).coerceIn(0f, sw - 1f)
                val x0 = fx.toInt()
                val x1 = min(x0 + 1, sw - 1)
                val tx = fx - x0
                val top = src[y0 * sw + x0] * (1f - tx) + src[y0 * sw + x1] * tx
                val bottom = src[y1 * sw + x0] * (1f - tx) + src[y1 * sw + x1] * tx
                out[y * dw + x] = top * (1f - ty) + bottom * ty
            }
        }
        return out
    }

    private class Blur(private val w: Int, private val h: Int, private val weight: FloatArray) {
        /** The weights at half size: they come from a small skin mask, so blurring them there loses nothing. */
        private val half = down2(weight, w, h)
        private val hw = (w + 1) / 2
        private val hh = (h + 1) / 2
        private val large = w >= 32 && h >= 32

        // Only the last two sigmas: the calls that share one come in pairs, and keeping all ~19 blurred weight planes
        // was a large part of the analysis's memory. At half size for the sigmas that are blurred there.
        private val weights = object : LinkedHashMap<Float, FloatArray>(4, 0.75f, true) {
            override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Float, FloatArray>?) = size > 2
        }

        /** [x] blurred by [sigma], or its square with [squared]. */
        fun masked(x: FloatArray, sigma: Float, squared: Boolean = false): FloatArray {
            val num = if (squared) FloatArray(x.size) { x[it] * x[it] * weight[it] } else mul(x, weight)
            if (large && sigma >= HALF_SIZE_SIGMA) {
                val small = gauss(down2(num, w, h), hw, hh, halfSigma(sigma))
                divide(small, weights.getOrPut(sigma) { gauss(half, hw, hh, halfSigma(sigma)) })
                return up2(small, hw, hh, w, h)
            }
            val out = gauss(num, w, h, sigma)
            divide(out, weights.getOrPut(sigma) { up2(gauss(half, hw, hh, halfSigma(sigma)), hw, hh, w, h) })
            return out
        }

        private fun divide(x: FloatArray, by: FloatArray) {
            for (i in x.indices) x[i] /= max(by[i], 1e-4f)
        }
    }

    /** What is left of [sigma] to blur at half size, after the averaging down. */
    private fun halfSigma(sigma: Float): Float = sqrt(max(0f, sigma * sigma - 1f)) / 2f

    internal fun gauss(src: FloatArray, w: Int, h: Int, sigma: Float): FloatArray {
        val s = max(0.4f, sigma)
        if (s >= HALF_SIZE_SIGMA && w >= 32 && h >= 32) {
            val hw = (w + 1) / 2
            val hh = (h + 1) / 2
            return up2(gauss(down2(src, w, h), hw, hh, halfSigma(s)), hw, hh, w, h)
        }
        val a = FloatArray(src.size)
        val b = FloatArray(src.size)
        if (s < 1.6f) {
            val r = ceil(3f * s).toInt()
            val kernel = FloatArray(2 * r + 1)
            var sum = 0f
            for (i in -r..r) {
                kernel[i + r] = exp((-0.5f * i * i / (s * s)).toDouble()).toFloat()
                sum += kernel[i + r]
            }
            for (i in kernel.indices) kernel[i] /= sum
            convolveH(src, b, w, h, kernel)
            convolveV(b, a, w, h, kernel)
            return a
        }
        val acc = DoubleArray(w)
        var from = src
        for (size in boxSizes(s, 3)) {
            val r = (size - 1) / 2
            boxH(from, b, w, h, r)
            boxV(b, a, w, h, r, acc)
            from = a
        }
        return a
    }

    private fun down2(src: FloatArray, w: Int, h: Int): FloatArray {
        val hw = (w + 1) / 2
        val hh = (h + 1) / 2
        val out = FloatArray(hw * hh)
        for (y in 0 until hh) {
            val r0 = 2 * y * w
            val r1 = min(2 * y + 1, h - 1) * w
            for (x in 0 until hw) {
                val c0 = 2 * x
                val c1 = min(2 * x + 1, w - 1)
                out[y * hw + x] = 0.25f * (src[r0 + c0] + src[r0 + c1] + src[r1 + c0] + src[r1 + c1])
            }
        }
        return out
    }

    private fun up2(half: FloatArray, hw: Int, hh: Int, w: Int, h: Int): FloatArray {
        val out = FloatArray(w * h)
        // The two rows of the half picture around this one, at full width; row i lives in rows[i and 1]
        val rows = Array(2) { FloatArray(2 * hw) }
        val held = intArrayOf(-1, -1)
        for (y in 0 until h) {
            val i = y shr 1
            val j = if ((y and 1) != 0) min(i + 1, hh - 1) else max(i - 1, 0)
            if (held[i and 1] != i) widen(half, i * hw, rows[i and 1], hw)
            held[i and 1] = i
            if (held[j and 1] != j) widen(half, j * hw, rows[j and 1], hw)
            held[j and 1] = j
            val a = rows[i and 1]
            val b = rows[j and 1]
            val o = y * w
            for (x in 0 until w) out[o + x] = 0.75f * a[x] + 0.25f * b[x]
        }
        return out
    }

    private fun widen(half: FloatArray, o: Int, to: FloatArray, hw: Int) {
        var before = half[o]
        var here = before
        for (p in 0 until hw) {
            val after = if (p + 1 < hw) half[o + p + 1] else here
            to[2 * p] = 0.75f * here + 0.25f * before
            to[2 * p + 1] = 0.75f * here + 0.25f * after
            before = here
            here = after
        }
    }

    private fun boxSizes(sigma: Float, n: Int): IntArray {
        var wl = floor(sqrt(12.0 * sigma * sigma / n + 1.0)).toInt()
        if (wl % 2 == 0) wl -= 1
        val wu = wl + 2
        val m = ((12f * sigma * sigma - n * wl * wl - 4f * n * wl - 3f * n) / (-4f * wl - 4f)).roundToInt()
        return IntArray(n) { if (it < m) wl else wu }
    }

    private fun convolveH(src: FloatArray, dst: FloatArray, w: Int, h: Int, kernel: FloatArray) {
        val r = (kernel.size - 1) / 2
        for (y in 0 until h) {
            val o = y * w
            for (x in 0 until w) {
                var acc = 0f
                if (x >= r && x + r < w) {
                    for (k in kernel.indices) acc += kernel[k] * src[o + x - r + k]
                } else {
                    for (k in kernel.indices) {
                        val i = (x - r + k).coerceIn(0, w - 1)
                        acc += kernel[k] * src[o + i]
                    }
                }
                dst[o + x] = acc
            }
        }
    }

    private fun convolveV(src: FloatArray, dst: FloatArray, w: Int, h: Int, kernel: FloatArray) {
        val r = (kernel.size - 1) / 2
        for (y in 0 until h) {
            val o = y * w
            dst.fill(0f, o, o + w)
            for (k in kernel.indices) {
                val yy = (y - r + k).coerceIn(0, h - 1)
                val so = yy * w
                val kv = kernel[k]
                for (x in 0 until w) dst[o + x] += kv * src[so + x]
            }
        }
    }

    private fun boxH(src: FloatArray, dst: FloatArray, w: Int, h: Int, r: Int) {
        val inv = 1f / (2 * r + 1)
        val last = w - 1
        for (y in 0 until h) {
            val o = y * w
            var acc = (r + 1) * src[o]
            for (i in 1..r) acc += src[o + min(i, last)]
            for (x in 0 until w) {
                dst[o + x] = acc * inv
                val add = min(x + r + 1, last)
                val rem = max(x - r, 0)
                acc += src[o + add] - src[o + rem]
            }
        }
    }

    private fun boxV(src: FloatArray, dst: FloatArray, w: Int, h: Int, r: Int, acc: DoubleArray) {
        val inv = 1.0 / (2 * r + 1)
        val last = h - 1
        for (x in 0 until w) acc[x] = (r + 1).toDouble() * src[x]
        for (j in 1..r) {
            val so = min(j, last) * w
            for (x in 0 until w) acc[x] += src[so + x]
        }
        for (y in 0 until h) {
            val o = y * w
            val add = min(y + r + 1, last) * w
            val rem = max(y - r, 0) * w
            for (x in 0 until w) {
                dst[o + x] = (acc[x] * inv).toFloat()
                acc[x] += src[add + x].toDouble() - src[rem + x].toDouble()
            }
        }
    }

    /** The smallest value within [r] pixels each way (a square). */
    internal fun minFilter(src: FloatArray, w: Int, h: Int, r: Int): FloatArray {
        if (r <= 0) return src
        val tmp = FloatArray(src.size)
        val out = FloatArray(src.size)
        minH(src, tmp, w, h, r)
        minV(tmp, out, w, h, r)
        return out
    }

    /**
     * van Herk's minimum: in blocks of the window's size, running minima from both ends; every window is the end of one and
     * the start of the next.
     */
    private fun minH(src: FloatArray, dst: FloatArray, w: Int, h: Int, r: Int) {
        val k = 2 * r + 1
        val n = (w + 2 * r + k - 1) / k * k
        val v = FloatArray(n) { Float.POSITIVE_INFINITY }
        val g = FloatArray(n)
        val b = FloatArray(n)
        for (y in 0 until h) {
            val o = y * w
            src.copyInto(v, r, o, o + w)
            var s = 0
            while (s < n) {
                g[s] = v[s]
                for (i in s + 1 until s + k) g[i] = min(g[i - 1], v[i])
                b[s + k - 1] = v[s + k - 1]
                for (i in s + k - 2 downTo s) b[i] = min(b[i + 1], v[i])
                s += k
            }
            for (i in 0 until w) dst[o + i] = min(b[i], g[i + 2 * r])
        }
    }

    /** The same down the columns, whole rows at a time (a column at a time misses the processor's cache on every pixel). */
    private fun minV(src: FloatArray, dst: FloatArray, w: Int, h: Int, r: Int) {
        val k = 2 * r + 1
        // tail: for each row of a block, the minimum from it to the block's end; run: from the next block's start on
        val tail = FloatArray(k * w)
        val run = FloatArray(w)
        for (s in 0 until h step k) {
            // The windows of the rows s until s + k start in the block of rows s - r .. s + r
            for (i in k - 1 downTo 0) {
                val y = s - r + i
                val t = i * w
                val known = y in 0 until h
                if (i == k - 1) {
                    if (known) src.copyInto(tail, t, y * w, y * w + w) else tail.fill(Float.POSITIVE_INFINITY, t, t + w)
                } else if (!known) {
                    tail.copyInto(tail, t, t + w, t + 2 * w)
                } else {
                    val o = y * w
                    for (x in 0 until w) tail[t + x] = min(src[o + x], tail[t + w + x])
                }
            }
            run.fill(Float.POSITIVE_INFINITY)
            for (i in 0 until min(k, h - s)) {
                val next = (s + r + i) * w // the window's last row
                if (i > 0 && s + r + i < h) for (x in 0 until w) run[x] = min(run[x], src[next + x])
                val o = (s + i) * w
                val t = i * w
                for (x in 0 until w) dst[o + x] = min(tail[t + x], run[x])
            }
        }
    }
}
