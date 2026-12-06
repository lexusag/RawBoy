package app.rawboy.auto.analysis

import app.rawboy.gl.PreviewImage
import app.rawboy.retouch.SkinMask
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.atan2
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

/**
 * What the auto decisions need to know about a photo. Luminances are linear scene
 * light as decoded (1.0 = sensor clip, as-shot white balance); percentiles are log2.
 */
class SceneStats(
    /** Centre-weighted geometric mean luminance. */
    val key: Float,
    val p1: Float,
    val p5: Float,
    val p50: Float,
    val p98: Float,
    val p99: Float,
    /** Fraction of pixels with any channel at sensor clip. */
    val clipped: Float,
    /** Mean saturation of the display-encoded image, 0..1. */
    val chroma: Float,
    /** Share of the frame that is clearly (saturation > 0.15) green/blue, and warm (red to yellow). */
    val greenBlue: Float,
    val warm: Float,
    /** Share of the frame covered by a face (0 = none found). */
    val faceArea: Float,
    /** Mean linear luminance of skin, 0 if there is none. */
    val skinLuminance: Float,
    val iso: Float,
    /** log2-luminance histogram, [SceneAnalyzer.BINS_PER_EV] bins per EV from [SceneAnalyzer.MIN_LOG]. */
    private val histogram: IntArray,
    /** Share of the frame that reads as bright blue sky (hue 185..255 deg, sat > 0.15, display brightness > 0.25). */
    val blueSky: Float = 0f,
    /**
     * Share of the upper half of the frame that reads as grey overcast sky: low saturation (<= 0.12) and mid-bright
     * display value (0.40..0.90), so white walls' highlights, clipped sky and dark scenes do not count.
     */
    val greySky: Float = 0f,
) {
    /** p99 - p1 in EV. */
    val dynamicRange: Float get() = p99 - p1
    val hasFace: Boolean get() = faceArea > 0f

    /** Fraction of pixels whose log2 luminance is at least [log2Luminance]. */
    fun fractionAbove(log2Luminance: Float): Float {
        val from = SceneAnalyzer.bin(log2Luminance)
        var count = 0L
        var total = 0L
        for (i in histogram.indices) {
            total += histogram[i]
            if (i >= from) count += histogram[i]
        }
        return if (total > 0) count.toFloat() / total else 0f
    }
}

/** Reads the 512 px whole-image copy on the CPU; cheap (~260k pixels). */
object SceneAnalyzer {
    const val MIN_LOG = -20f
    const val MAX_LOG = 1f
    const val BINS_PER_EV = 16
    private const val BINS = ((MAX_LOG - MIN_LOG) * BINS_PER_EV).toInt() + 1

    internal fun bin(log2Luminance: Float): Int = ((log2Luminance.coerceIn(MIN_LOG, MAX_LOG) - MIN_LOG) * BINS_PER_EV).toInt()

    // Rec.2020 luminance weights.
    private const val KR = 0.2627f
    private const val KG = 0.6780f
    private const val KB = 0.0593f

    private const val INV_LN2 = 1.4426950408889634
    private const val SQRT3_HALF = 0.8660254f
    private const val RAD_TO_DEG = 57.29577951308232

    // Bright blue-sky classification in display-encoded (gamma 2.2) opponent hue space:
    // excludes foliage greens (< 185 deg), purples (> 255 deg), grey/overcast clouds (sat <= 0.15) and dark blues (hi <= 0.25).
    internal const val BLUE_SKY_MIN_SAT = 0.15f
    internal const val BLUE_SKY_MIN_BRIGHTNESS = 0.25f
    internal const val BLUE_SKY_HUE_MIN = 185f
    internal const val BLUE_SKY_HUE_MAX = 255f

    // Grey overcast sky: unsaturated, mid-bright, counted over the upper half of the frame only.
    internal const val GREY_SKY_MAX_SAT = 0.12f
    internal const val GREY_SKY_MIN_BRIGHTNESS = 0.40f
    internal const val GREY_SKY_MAX_BRIGHTNESS = 0.90f

    /**
     * IEEE-754 binary16 -> binary32 lookup for non-negative half floats (0x0000..0x7FFF, 128 KB).
     * Built lazily once; replaces ~600k per-pixel Half.toFloat + pow calls per frame on older CPUs.
     */
    private val halfPosFloat: FloatArray by lazy(LazyThreadSafetyMode.PUBLICATION) {
        FloatArray(32768) { decodePositiveHalf(it) }
    }

    /** Gamma-2.2 display encoding (v^(1/2.2)) for every non-negative half float (128 KB). */
    private val halfPosGamma22: FloatArray by lazy(LazyThreadSafetyMode.PUBLICATION) {
        val hf = halfPosFloat
        FloatArray(32768) { i ->
            val v = hf[i]
            if (v > 0f) v.pow(1f / 2.2f) else 0f
        }
    }

    /** Decodes any signed IEEE-754 binary16 [h] via the 32K LUT. */
    internal fun halfToFloat(h: Short): Float {
        val bits = h.toInt()
        val v = halfPosFloat[bits and 0x7FFF]
        return if (bits < 0) -v else v
    }

    internal fun decodePositiveHalf(bits: Int): Float {
        val e = (bits ushr 10) and 0x1F
        val m = bits and 0x3FF
        return when (e) {
            0 -> {
                if (m == 0) {
                    0f
                } else {
                    var mant = m
                    var exp = 113
                    while ((mant and 0x400) == 0) {
                        mant = mant shl 1
                        exp--
                    }
                    Float.fromBits((exp shl 23) or ((mant and 0x3FF) shl 13))
                }
            }
            31 -> if (m == 0) Float.POSITIVE_INFINITY else Float.NaN
            else -> Float.fromBits(((e + 112) shl 23) or (m shl 13))
        }
    }

    /**
     * [meter]: meter only that box ([MeterArea.Centre], a tap's [MeterArea.Spot]): `key` and `p98` (which set
     * exposure) come from it, uniformly weighted; the other stats stay whole-frame. Null: the centre-weighted whole frame.
     */
    fun analyze(base: PreviewImage, skin: SkinMask?, iso: Float, meter: MeterArea? = null): SceneStats {
        val w = base.width
        val h = base.height
        val px = base.pixels.duplicate().order(ByteOrder.nativeOrder()).asShortBuffer()
        px.position(0)
        val halfFloat = halfPosFloat
        val halfGamma = halfPosGamma22
        val row = ShortArray(w * 3)
        val histogram = IntArray(BINS)
        var weightedLog = 0.0
        var weightSum = 0.0
        var clipped = 0
        var chromaSum = 0.0
        var greenBlue = 0
        var blueSky = 0
        var greySky = 0
        var warm = 0
        var skinSum = 0.0
        var skinCount = 0
        // The metered box.
        val centreHistogram = if (meter != null) IntArray(BINS) else null
        var centreLog = 0.0
        var centreCount = 0
        val (cx0, cx1, cy0, cy1) = meter?.box(w, h) ?: intArrayOf(0, w, 0, h)
        val cx = (w - 1) / 2f
        val cy = (h - 1) / 2f
        val hasSkin = skin != null && skin.hasSkin
        val skinW = skin?.width ?: 0
        val skinH = skin?.height ?: 0
        val skinData = if (hasSkin) skin.data else null

        for (y in 0 until h) {
            px.get(row)
            val dy = (y - cy) / cy
            val dy2 = dy * dy
            val inY = centreHistogram != null && y in cy0 until cy1
            val myOffset = if (hasSkin) min(skinH - 1, y * skinH / h) * skinW else 0
            var i = 0
            for (x in 0 until w) {
                val hr = row[i].toInt()
                val hg = row[i + 1].toInt()
                val hb = row[i + 2].toInt()
                i += 3
                val r = if (hr > 0) halfFloat[hr] else 0f
                val g = if (hg > 0) halfFloat[hg] else 0f
                val b = if (hb > 0) halfFloat[hb] else 0f
                val lum = max(KR * r + KG * g + KB * b, 1e-6f)
                val logLum = log2(lum)
                val logBin = bin(logLum)
                histogram[logBin]++

                // Centre-weighted metering: the middle counts 2.5x the corners.
                val dx = (x - cx) / cx
                val weight = 1.0 + 1.5 * max(0f, 1f - (dx * dx + dy2) * 0.5f)
                weightedLog += weight * logLum
                weightSum += weight
                if (inY && x in cx0 until cx1) {
                    centreHistogram[logBin]++
                    centreLog += logLum
                    centreCount++
                }
                if (max(r, max(g, b)) >= 0.98f) clipped++

                // Colour judged on a display-like encoding, where saturation means what it looks like.
                val er = if (hr > 0) halfGamma[hr] else 0f
                val eg = if (hg > 0) halfGamma[hg] else 0f
                val eb = if (hb > 0) halfGamma[hb] else 0f
                val hi = max(er, max(eg, eb))
                val lo = min(er, min(eg, eb))
                val sat = if (hi > 1e-4f) (hi - lo) / hi else 0f
                chromaSum += sat
                if (y < h / 2 && sat <= GREY_SKY_MAX_SAT && hi in GREY_SKY_MIN_BRIGHTNESS..GREY_SKY_MAX_BRIGHTNESS) greySky++
                if (sat > BLUE_SKY_MIN_SAT && hi > 0.1f) {
                    val hue = hueDegrees(er, eg, eb)
                    when (hue) {
                        in 75f..260f -> {
                            greenBlue++
                            if (hi > BLUE_SKY_MIN_BRIGHTNESS && hue in BLUE_SKY_HUE_MIN..BLUE_SKY_HUE_MAX) blueSky++
                        }
                        in 0f..60f, in 330f..360f -> warm++
                    }
                }

                if (skinData != null) {
                    val mx = min(skinW - 1, x * skinW / w)
                    if (skinData.get(myOffset + mx) > 0.5f) {
                        skinSum += lum
                        skinCount++
                    }
                }
            }
        }

        val n = w * h
        fun percentile(p: Float, hist: IntArray = histogram, count: Int = n): Float {
            val target = p * count
            var acc = 0
            for (bin in 0 until BINS) {
                acc += hist[bin]
                if (acc >= target) return MIN_LOG + (bin + 0.5f) / BINS_PER_EV
            }
            return MAX_LOG
        }
        val metered = centreHistogram != null && centreCount > 0
        val faceArea = if (skin != null && skin.faceDiameterPx > 0f) {
            val radius = skin.faceDiameterPx / 2f
            (PI.toFloat() * radius * radius / (base.fullWidth.toFloat() * base.fullHeight)).coerceIn(0f, 1f)
        } else {
            0f
        }
        return SceneStats(
            key = 2.0.pow(if (metered) centreLog / centreCount else weightedLog / weightSum).toFloat(),
            p1 = percentile(0.01f),
            p5 = percentile(0.05f),
            p50 = percentile(0.50f),
            p98 = if (metered) percentile(0.98f, centreHistogram, centreCount) else percentile(0.98f),
            p99 = percentile(0.99f),
            clipped = clipped.toFloat() / n,
            chroma = (chromaSum / n).toFloat(),
            greenBlue = greenBlue.toFloat() / n,
            warm = warm.toFloat() / n,
            faceArea = faceArea,
            skinLuminance = if (skinCount > 0) (skinSum / skinCount).toFloat() else 0f,
            iso = iso,
            histogram = histogram,
            blueSky = blueSky.toFloat() / n,
            greySky = greySky.toFloat() / (w * (h / 2)).coerceAtLeast(1),
        )
    }

    /** Whether linear Rec.2020 ([r], [g], [b]) reads as grey overcast sky under [analyze]'s pixel rules. */
    internal fun isGreySky(r: Float, g: Float, b: Float): Boolean {
        val er = r.coerceAtLeast(0f).pow(1 / 2.2f)
        val eg = g.coerceAtLeast(0f).pow(1 / 2.2f)
        val eb = b.coerceAtLeast(0f).pow(1 / 2.2f)
        val hi = max(er, max(eg, eb))
        val lo = min(er, min(eg, eb))
        val sat = if (hi > 1e-4f) (hi - lo) / hi else 0f
        return sat <= GREY_SKY_MAX_SAT && hi in GREY_SKY_MIN_BRIGHTNESS..GREY_SKY_MAX_BRIGHTNESS
    }

    /** Whether linear Rec.2020 ([r], [g], [b]) reads as bright blue sky under [analyze]'s pixel rules. */
    internal fun isBlueSky(r: Float, g: Float, b: Float): Boolean {
        val er = r.coerceAtLeast(0f).pow(1 / 2.2f)
        val eg = g.coerceAtLeast(0f).pow(1 / 2.2f)
        val eb = b.coerceAtLeast(0f).pow(1 / 2.2f)
        val hi = max(er, max(eg, eb))
        val lo = min(er, min(eg, eb))
        val sat = if (hi > 1e-4f) (hi - lo) / hi else 0f
        return sat > BLUE_SKY_MIN_SAT && hi > BLUE_SKY_MIN_BRIGHTNESS && hueDegrees(er, eg, eb) in BLUE_SKY_HUE_MIN..BLUE_SKY_HUE_MAX
    }

    private fun log2(v: Float): Float = (ln(v.toDouble()) * INV_LN2).toFloat()

    private fun hueDegrees(r: Float, g: Float, b: Float): Float {
        // Hue angle in an opponent space (like HSV hue, but smooth).
        val a = r - (g + b) * 0.5f
        val bb = (g - b) * SQRT3_HALF
        val deg = (atan2(bb.toDouble(), a.toDouble()) * RAD_TO_DEG).toFloat()
        return if (deg < 0f) deg + 360f else deg
    }
}
