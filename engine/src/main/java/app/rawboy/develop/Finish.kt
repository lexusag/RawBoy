package app.rawboy.develop

import org.json.JSONObject
import kotlin.math.pow

/**
 * The last step of RawBoy Camera's photo editor (port of Swift's Finish.swift): a light grade of the finished picture, over the film,
 * the levels and curves, the light leaks and the effects. It works on the picture's own values, on a photo without a film and on a
 * JPEG just the same. Rendered through a fine table ([FinishTable], shaders/finish.glsl) by the editor's version of the shader.
 *
 * [exposure]: EV around the middle; black stays black and white stays white. [contrast], [warmth], [saturation]: -100..100.
 * [tone]: its own curve; the levels are left alone. [on]: the eye, off keeps the values and leaves the picture as it is without them.
 */
data class Finish(
    val exposure: Float = 0f,
    val contrast: Float = 0f,
    val warmth: Float = 0f,
    val saturation: Float = 0f,
    val tone: Tone = Tone.NONE,
    val on: Boolean = true,
) {
    /** Nothing is set. Switched off with nothing set is no edit either: see [tidy]. */
    val isEmpty: Boolean get() = exposure == 0f && contrast == 0f && warmth == 0f && saturation == 0f && tone.isIdentity

    /** Without an eye that is off over nothing. */
    val tidy: Finish get() = if (isEmpty) NONE else this

    /** Only what is set. */
    fun toJson(): JSONObject = JSONObject().apply {
        for ((k, v) in listOf("exposure" to exposure, "contrast" to contrast, "warmth" to warmth, "saturation" to saturation)) {
            if (v != 0f) put(k, Masks.num(v))
        }
        if (!tone.isIdentity) put("tone", tone.toJson())
        if (!on && length() > 0) put("off", true)
    }

    /** Linear gains of red, green and blue in the darks. */
    internal fun gains(): FloatArray {
        val r = 2f.pow(warmth / 100f * WARMTH_STOPS)
        val b = 2f.pow(-warmth / 100f * WARMTH_STOPS)
        val g = (1f - 0.2289746f * r - 0.0792869f * b) / 0.6917385f // the luminance of Display P3, as on iOS
        val e = 2f.pow(exposure)
        return floatArrayOf(r * e, g * e, b * e)
    }

    /** An encoded value of a channel with [gain] and the contrast. As light grows the gain fades: white stays where it is, nothing is cut. */
    internal fun channel(x: Float, gain: Float): Float {
        var v = x.coerceIn(0f, 1f)
        if (gain != 1f) {
            val l = decode(v)
            v = encode(gain * l / (1f + (gain - 1f) * l))
        }
        if (contrast == 0f) return v
        // Each half bends towards its own end; the middle gets the slope 2^(contrast / 100).
        val s = 2f.pow(contrast / 100f)
        fun half(t: Float) = t / (t + s * (1f - t))
        return if (v < 0.5f) half(2f * v) / 2f else 1f - half(2f * (1f - v)) / 2f
    }

    companion object {
        val NONE = Finish()
        val EXPOSURE_RANGE = -2f..2f

        /** How many stops red goes up, and blue down, at full warmth; then all three so that a grey keeps its light. */
        private const val WARMTH_STOPS = 0.35f

        private fun decode(v: Float): Float = if (v <= 0.04045f) v / 12.92f else ((v + 0.055f) / 1.055f).pow(2.4f)
        private fun encode(v: Float): Float = if (v <= 0.0031308f) v * 12.92f else 1.055f * v.pow(1f / 2.4f) - 0.055f

        /** Values that are missing or malformed stay unset. */
        fun parse(value: Any?): Finish {
            val o = value as? JSONObject ?: return NONE
            fun number(k: String, limit: Float) = (o.opt(k) as? Number)?.toFloat()?.takeIf { it.isFinite() }?.coerceIn(-limit, limit) ?: 0f
            return Finish(
                number("exposure", EXPOSURE_RANGE.endInclusive), number("contrast", 100f), number("warmth", 100f), number("saturation", 100f),
                Tone.parse(o.opt("tone")), on = o.opt("off") != true,
            ).tidy
        }
    }
}

/** A [Finish] worked out for the shader: `uFinishTable` and `uFinishParts`. An object of its own, so that a texture is made once for it. */
class FinishTable private constructor(
    /** RGBA, [ToneTable.SIZE] x [ROWS]: the channels' values, then the lightness's; in the last row a's and b's moves. */
    internal val data: FloatArray,
    /** The first row is there; how much the saturation changes (-1..1); the curve of the channels; the curve of the lightness (+ 2: those of a and b). */
    internal val parts: FloatArray,
) {
    companion object {
        /** Light and warmth, the curve, what the curves of a and b add. */
        const val ROWS = 3

        @Volatile
        private var last: Pair<Finish, FinishTable>? = null

        /** null when [finish] changes nothing. */
        fun of(finish: Finish): FinishTable? {
            if (!finish.on || finish.isEmpty) return null
            last?.let { if (it.first == finish) return it.second }
            return make(finish)?.also { last = finish to it }
        }

        private fun make(finish: Finish): FinishTable? {
            val curves = ToneTable.of(finish.tone)
            val basic = finish.exposure != 0f || finish.contrast != 0f || finish.warmth != 0f
            // A tone without levels has its whole curve in the first row (ToneTable).
            val parts = floatArrayOf(
                if (basic) 1f else 0f, finish.saturation / 100f, curves?.parts?.get(0) ?: 0f, curves?.let { it.parts[1] + it.parts[3] } ?: 0f,
            )
            if (parts.all { it == 0f }) return null
            val gains = finish.gains()
            val n = ToneTable.SIZE
            val out = FloatArray(n * ROWS * 4)
            for (i in 0 until n) {
                val x = i / (n - 1f)
                for (k in 0 until 3) out[i * 4 + k] = if (basic) finish.channel(x, gains[k]) else x
                out[i * 4 + 3] = x
                for (k in 0 until 4) out[(n + i) * 4 + k] = curves?.data?.get(i * 4 + k) ?: x
                for (k in 0 until 2) out[(2 * n + i) * 4 + k] = curves?.data?.get((2 * n + i) * 4 + k) ?: 0f
            }
            return FinishTable(out, parts)
        }
    }
}
