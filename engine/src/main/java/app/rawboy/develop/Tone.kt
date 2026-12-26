package app.rawboy.develop

import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.cbrt
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt

/** What a levels setting or a curve works on; [key] is its name in the files. [LUMA] is OKLab's lightness: colours keep their hue and most of their colour. */
enum class ToneChannel(val key: String) {
    RGB("rgb"),
    LUMA("luma"),
    RED("red"),
    GREEN("green"),
    BLUE("blue"),

    /** OKLab's a (green to magenta) and b (blue to yellow). They have curves, no levels. */
    LAB_A("a"),
    LAB_B("b");

    val isColor: Boolean get() = this == LAB_A || this == LAB_B

    /** A curve without edits. That of a and b has a point on grey ([Tone.GREY]), which only moves up and down. */
    val identity: List<CurvePoint> get() = if (isColor) COLOR_IDENTITY else ToneCurves.IDENTITY

    companion object {
        private val COLOR_IDENTITY = listOf(CurvePoint(0f, 0f), CurvePoint(Tone.GREY, Tone.GREY), CurvePoint(1f, 1f))

        /** What Levels are shown for. */
        val LEVELS = listOf(RGB, LUMA, RED, GREEN, BLUE)
        val RGB_CURVES = listOf(RGB, RED, GREEN, BLUE)

        /** [LUMA] is Lab's L. */
        val LAB_CURVES = listOf(LUMA, LAB_A, LAB_B)
    }
}

/**
 * Levels of one channel on the 0..255 scale: what becomes black and white, the middle as a gamma (over 1 = lighter), and the
 * darkest and lightest value that come out.
 */
data class LevelsSetting(
    val black: Float = 0f,
    val mid: Float = 1f,
    val white: Float = 255f,
    val outBlack: Float = 0f,
    val outWhite: Float = 255f,
) {
    /** [x] and the result are 0..1. */
    fun apply(x: Float): Float {
        val t = ((x * 255f - black) / max(white - black, 1f)).coerceIn(0f, 1f)
        return (outBlack + (if (mid == 1f) t else t.pow(1f / mid)) * (outWhite - outBlack)) / 255f
    }

    /** The input value that comes out half way (where the middle handle stands). */
    val middle: Float get() = black + 0.5f.pow(mid) * (white - black)

    /** The gamma that puts [middle] at [value]. */
    fun midAt(value: Float): Float {
        val t = ((value - black) / max(white - black, 1f)).coerceIn(0.0005f, 0.9995f)
        return (ln(t) / ln(0.5f)).coerceIn(MID_RANGE.start, MID_RANGE.endInclusive)
    }

    internal fun toJson() = JSONArray(listOf(black, mid, white, outBlack, outWhite).map { Masks.num(it) })

    companion object {
        val NONE = LevelsSetting()
        val MID_RANGE = 0.1f..9.99f

        /** Closest black and white may come. */
        const val MIN_GAP = 2f

        internal fun parse(json: Any?): LevelsSetting? {
            val a = json as? JSONArray ?: return null
            if (a.length() != 5) return null
            val v = (0 until 5).map { (a.opt(it) as? Number)?.toFloat()?.takeIf(Float::isFinite) ?: return null }
            fun byte(f: Float) = f.coerceIn(0f, 255f)
            return LevelsSetting(byte(v[0]), v[1].coerceIn(MID_RANGE.start, MID_RANGE.endInclusive), byte(v[2]), byte(v[3]), byte(v[4]))
                .takeIf { it.white - it.black >= MIN_GAP && it.outWhite >= it.outBlack }
        }
    }
}

/**
 * Levels and curves of RawBoy Camera's photo editor (port of Swift's Tone.swift): after the film or LUT, before the effects, on the
 * finished picture's own values. Levels come first, then the curves; in each the RGB setting, the channels' own, then the
 * lightness, and after the curves' lightness those of OKLab's a and b. Rendered through a fine table ([ToneTable],
 * shaders/tone.glsl) by the editor's version of the develop shader ([app.rawboy.gl.Shaders]).
 * [DevelopParams.curves] is the older set, through 33 points, which Pro, Desktop and the web have.
 */
data class Tone(
    private val levels: List<LevelsSetting> = NO_LEVELS,
    private val curves: List<List<CurvePoint>> = NO_CURVES,
) {
    fun levels(c: ToneChannel): LevelsSetting = levels[c.ordinal]

    /** Points as in [ToneCurves], whose rules (order, gaps, the curve between them) hold here too. */
    fun curve(c: ToneChannel): List<CurvePoint> = curves[c.ordinal]

    fun with(c: ToneChannel, setting: LevelsSetting) = copy(levels = levels.toMutableList().also { it[c.ordinal] = setting })

    fun with(c: ToneChannel, points: List<CurvePoint>) = copy(curves = curves.toMutableList().also { it[c.ordinal] = points })

    val isIdentity: Boolean get() = this == NONE

    /** The curves of a and b are used: a version of the app without them would show another picture. */
    val hasLab: Boolean get() = listOf(ToneChannel.LAB_A, ToneChannel.LAB_B).any { !ToneCurves.isIdentity(curve(it)) }

    /**
     * What has been done to the picture by the time [c]'s levels, or its curve, get it: RGB comes first, then the channels, then
     * the lightness, then a and b together.
     */
    fun before(c: ToneChannel, inCurves: Boolean): Tone {
        val done = when (c) {
            ToneChannel.RGB -> emptyList()
            ToneChannel.RED, ToneChannel.GREEN, ToneChannel.BLUE -> listOf(ToneChannel.RGB)
            ToneChannel.LUMA -> ToneChannel.RGB_CURVES
            ToneChannel.LAB_A, ToneChannel.LAB_B -> ToneChannel.LEVELS
        }
        var t = NONE
        for (d in if (inCurves) ToneChannel.entries else done) t = t.with(d, levels(d))
        if (inCurves) for (d in done) t = t.with(d, curve(d))
        return t
    }

    /** Only what is set: {"levels": {"rgb": [black, mid, white, outBlack, outWhite]}, "curves": {"luma": [[x, y], ...]}}. */
    fun toJson(): JSONObject {
        val l = JSONObject()
        val c = JSONObject()
        for (ch in ToneChannel.entries) {
            if (levels(ch) != LevelsSetting.NONE) l.put(ch.key, levels(ch).toJson())
            if (curve(ch) != ch.identity) c.put(ch.key, JSONArray(curve(ch).map { JSONArray(listOf(Masks.num(it.x), Masks.num(it.y))) }))
        }
        return JSONObject().apply {
            if (l.length() > 0) put("levels", l)
            if (c.length() > 0) put("curves", c)
        }
    }

    companion object {
        /** Where grey is on the curves of a and b, whose 0..1 stands for -[LAB_RANGE]..[LAB_RANGE] (LAB_RANGE in shaders/tone.glsl). */
        const val GREY = 0.5f

        /** 100 % of a and b, as CSS has it. */
        const val LAB_RANGE = 0.4f

        private val NO_LEVELS = List(ToneChannel.entries.size) { LevelsSetting.NONE }
        private val NO_CURVES = ToneChannel.entries.map { it.identity }
        val NONE = Tone()

        /** The place of an a or b on its curve. */
        internal fun place(ab: Float): Float = (ab / (2f * LAB_RANGE) + GREY).coerceIn(0f, 1f)

        /** Channels that are missing or malformed stay as they are without edits. */
        fun parse(value: Any?): Tone {
            val o = value as? JSONObject ?: return NONE
            val l = o.optJSONObject("levels")
            val c = o.optJSONObject("curves")
            var t = NONE
            for (ch in ToneChannel.entries) {
                if (!ch.isColor) LevelsSetting.parse(l?.opt(ch.key))?.let { t = t.with(ch, it) }
                val v = c?.opt(ch.key) ?: continue
                val read = ToneCurves.parse(JSONObject().put("rgb", v))?.rgb ?: continue
                // Without its point on grey a curve of a or b is no curve of ours.
                if (!ch.isColor || read.any { it.x == GREY }) t = t.with(ch, read)
            }
            return t
        }
    }
}

/** A [Tone] worked out for the shader: `uToneTable`'s rows and `uToneParts`. An object of its own, so that a texture is made once for it. */
class ToneTable private constructor(
    /** RGBA, [SIZE] x [ROWS]: the channels' values, then the lightness's; in the last row a's and b's moves. */
    internal val data: FloatArray,
    internal val parts: FloatArray,
) {
    companion object {
        /** TONE_SIZE in shaders/tone.glsl. */
        const val SIZE = 1024

        /** Rows of one Tone (TONE_ROWS): levels, curves, what the curves of a and b add. */
        const val ROWS = 3

        private val kept = ArrayDeque<Pair<Tone, ToneTable>>()

        /** The table of [tone], kept from the last draws (of a photo's layers a drag changes one); null when it changes nothing. */
        fun of(tone: Tone): ToneTable? {
            if (tone.isIdentity) return null
            synchronized(kept) { kept.firstOrNull { it.first == tone }?.let { return it.second } }
            val made = make(tone) ?: return null
            synchronized(kept) {
                kept.addFirst(tone to made)
                if (kept.size > 2 * Masks.MAX_LAYERS) kept.removeLast()
            }
            return made
        }

        private fun make(tone: Tone): ToneTable? {
            val color = listOf(ToneChannel.RED, ToneChannel.GREEN, ToneChannel.BLUE)
            val straight = { p: List<CurvePoint> -> ToneCurves.isIdentity(p) }
            val levels = (color + ToneChannel.RGB).any { tone.levels(it) != LevelsSetting.NONE }
            val curves = (color + ToneChannel.RGB).any { !straight(tone.curve(it)) }
            val lightLevels = tone.levels(ToneChannel.LUMA) != LevelsSetting.NONE
            val lightCurve = !straight(tone.curve(ToneChannel.LUMA))
            val labs = listOf(ToneChannel.LAB_A, ToneChannel.LAB_B)
            val bent = labs.map { !straight(tone.curve(it)) }
            val lab = bent.any { it }
            fun on(b: Boolean) = if (b) 1f else 0f
            // Without lightness levels between them the channels' two steps are one, and so one lookup.
            val one = !lightLevels
            // The lightness's curve is worked out together with those of a and b.
            val last = on(lightCurve) + 2f * on(lab)
            val parts = if (one) {
                floatArrayOf(on(levels || curves), on(lightCurve && !lab), 0f, if (lab) last else 0f)
            } else {
                floatArrayOf(on(levels), 1f, on(curves), last)
            }
            if (parts.all { it == 0f }) return null

            fun curve(c: ToneChannel): (Float) -> Float {
                val p = tone.curve(c)
                val m = ToneCurves.tangents(p)
                return { ToneCurves.evaluate(p, it, m) }
            }
            val all = curve(ToneChannel.RGB)
            val own = color.map(::curve)
            val light = curve(ToneChannel.LUMA)
            val ab = labs.map(::curve)
            val allLevels = tone.levels(ToneChannel.RGB)
            val ownLevels = color.map(tone::levels)
            val lightLevel = tone.levels(ToneChannel.LUMA)
            val out = FloatArray(SIZE * ROWS * 4)
            for (i in 0 until SIZE) {
                val x = i / (SIZE - 1f)
                val leveled = if (levels) allLevels.apply(x) else x
                val curved = if (curves) all(x) else x
                val row = i * 4
                val next = (SIZE + i) * 4
                for (k in 0 until 3) {
                    val l = if (levels) ownLevels[k].apply(leveled) else x
                    out[row + k] = if (one && curves) own[k](all(l)) else l
                    out[next + k] = if (curves) own[k](curved) else x
                }
                out[row + 3] = if (one) light(x) else lightLevel.apply(x)
                out[next + 3] = light(x)
                for (k in 0 until 2) if (bent[k]) out[(2 * SIZE + i) * 4 + k] = ab[k](x) - x
            }
            return ToneTable(out, parts)
        }
    }
}

/** A small finished picture whose values can be read: for the graphs' histogram and the curve's dropper. [argb]: rows from the top. */
class TonePicture(val width: Int, val height: Int, private val argb: IntArray) {
    internal val size: Int get() = argb.size
    internal fun at(i: Int): Int = argb[i]

    /** The value (0..1) [c] has around a place given in fractions of the picture: the mean of 5 x 5 pixels, so that noise doesn't pick it. */
    fun value(c: ToneChannel, x: Float, y: Float): Float {
        val cx = (x * width).toInt().coerceIn(0, width - 1)
        val cy = (y * height).toInt().coerceIn(0, height - 1)
        var r = 0f
        var g = 0f
        var b = 0f
        var n = 0
        for (j in max(cy - 2, 0)..min(cy + 2, height - 1)) {
            for (i in max(cx - 2, 0)..min(cx + 2, width - 1)) {
                val v = argb[j * width + i]
                r += (v shr 16) and 0xff
                g += (v shr 8) and 0xff
                b += v and 0xff
                n++
            }
        }
        r /= n
        g /= n
        b /= n
        fun lab() = ToneHistogram.lab(r.roundToInt(), g.roundToInt(), b.roundToInt())
        return when (c) {
            ToneChannel.RGB -> (r + g + b) / 765f
            ToneChannel.LUMA -> lab()[0] / 255f
            ToneChannel.RED -> r / 255f
            ToneChannel.GREEN -> g / 255f
            ToneChannel.BLUE -> b / 255f
            ToneChannel.LAB_A -> Tone.place(lab()[1])
            ToneChannel.LAB_B -> Tone.place(lab()[2])
        }
    }
}

/**
 * How a finished picture's values are spread, for the Levels and Curve graphs: [BINS] per channel, the lightness as the grey that is
 * as light, RGB as all three together, and OKLab's a and b on their curves' scale. Made from the picture without the tone itself,
 * which is what the graph's lower edge stands for.
 */
class ToneHistogram(picture: TonePicture) {
    private val counts = ToneChannel.entries.map { IntArray(if (it.isColor) LAB_BINS else BINS) }

    init {
        val red = this[ToneChannel.RED]
        val green = this[ToneChannel.GREEN]
        val blue = this[ToneChannel.BLUE]
        for (i in 0 until picture.size) {
            val v = picture.at(i)
            val r = (v shr 16) and 0xff
            val g = (v shr 8) and 0xff
            val b = v and 0xff
            red[r]++
            green[g]++
            blue[b]++
            val lab = lab(r, g, b)
            this[ToneChannel.LUMA][lab[0].roundToInt().coerceIn(0, 255)]++
            this[ToneChannel.LAB_A][(Tone.place(lab[1]) * (LAB_BINS - 1)).roundToInt()]++
            this[ToneChannel.LAB_B][(Tone.place(lab[2]) * (LAB_BINS - 1)).roundToInt()]++
        }
        for (i in 0 until BINS) this[ToneChannel.RGB][i] = red[i] + green[i] + blue[i]
    }

    operator fun get(c: ToneChannel): IntArray = counts[c.ordinal]

    /** The values [share] of the pixels lie under and over (0..255). */
    private fun ends(c: ToneChannel, share: Double): IntRange {
        val a = this[c]
        val cut = (a.sum() * share).toInt()
        var low = 0
        var high = BINS - 1
        var n = a[0]
        while (low < high && n <= cut) n += a[++low]
        n = a[high]
        while (high > low && n <= cut) n += a[--high]
        return low..high
    }

    /**
     * AUTO: black and white where the picture's own values begin and end, a thousandth of the pixels left out at each. RGB takes the
     * darkest and the lightest of the three channels, so none of them is cut and no colour shifts. null: too little to stretch.
     */
    fun auto(c: ToneChannel): LevelsSetting? {
        val e = (if (c == ToneChannel.RGB) listOf(ToneChannel.RED, ToneChannel.GREEN, ToneChannel.BLUE) else listOf(c)).map { ends(it, 0.001) }
        val low = e.minOf { it.first }
        val high = e.maxOf { it.last }
        return if (high - low < 24) null else LevelsSetting(black = low.toFloat(), white = high.toFloat())
    }

    companion object {
        const val BINS = 256

        /** Of a and b: a graph shows two fifths of them at a time, and grey has a bin of its own, the middle one. */
        const val LAB_BINS = 641

        private val LINEAR = FloatArray(256) { decode(it / 255f) }
        private fun decode(v: Float): Float = if (v <= 0.04045f) v / 12.92f else ((v + 0.055f) / 1.055f).pow(2.4f)
        private fun encode(v: Float): Float = if (v <= 0.0031308f) v * 12.92f else 1.055f * v.pow(1f / 2.4f) - 0.055f

        /**
         * The lightness of an encoded sRGB colour as the encoded grey that is as light (0..255), then OKLab's a and b.
         * The matrices are SRGB_TO_LMS and OKLab's of shaders/tone.glsl.
         */
        internal fun lab(r: Int, g: Int, b: Int): FloatArray {
            if (r == g && g == b) return floatArrayOf(r.toFloat(), 0f, 0f)
            val lr = LINEAR[r]
            val lg = LINEAR[g]
            val lb = LINEAR[b]
            val x = cbrt(0.41222147f * lr + 0.53633254f * lg + 0.05144599f * lb)
            val y = cbrt(0.21190350f * lr + 0.68069955f * lg + 0.10739696f * lb)
            val z = cbrt(0.08830246f * lr + 0.28171884f * lg + 0.62997870f * lb)
            val l = 0.2104542553f * x + 0.7936177850f * y - 0.0040720403f * z
            return floatArrayOf(
                encode(l * l * l) * 255f,
                1.9779984951f * x - 2.4285922050f * y + 0.4505937099f * z,
                0.0259040371f * x + 0.7827717662f * y - 0.8086758033f * z,
            )
        }
    }
}
