package app.rawboy.export

import kotlin.math.PI
import kotlin.math.atan2
import kotlin.math.cbrt
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin

/**
 * Auto frame colour for the Pentax / Contax 645 imprint: the complement (or, with `match`, the same) of the picture's dominant hue, on the whole
 * spectrum, as a linear RGB for [Pentax645Frame]'s LED (see docs/camera-auto-frame-colour.md).
 *
 * Keep in step with `ios/Engine/app/rawboy/export/FrameColorPicker.swift`.
 */
object FrameColorPicker {
    private const val BINS = 36
    private const val MIN_L = 0.12f
    private const val MAX_L = 0.95f
    private const val MIN_CHROMA = 0.02f
    private const val MIN_SHARE = 0.03f
    private const val MIN_CONFIDENCE = 0.015f
    private const val CENTRE_FLOOR = 0.4f
    private const val LED_L = 0.75f
    private const val LED_L_BLUE = 0.80f
    private const val LED_C = 0.17f

    /**
     * [rgb] = interleaved display-encoded sRGB, 0..1, [width] × [height] (a small developed copy of the photo).
     * [match] = the picture's own dominant hue instead of its complement.
     * Returns the LED's linear RGB (largest channel 1), or null when the picture has no clear colour (use the chosen one).
     */
    fun pick(rgb: FloatArray, width: Int, height: Int, match: Boolean = false): Triple<Float, Float, Float>? {
        val total = width * height
        if (total <= 0 || rgb.size < total * 3) return null
        val hist = FloatArray(BINS)
        var kept = 0
        var chromaSum = 0.0
        for (y in 0 until height) {
            // Centre weight: cos² falloff from the middle, never below CENTRE_FLOOR.
            val dy = (y + 0.5f) / height - 0.5f
            for (x in 0 until width) {
                val i = (y * width + x) * 3
                val lab = oklab(rgb[i], rgb[i + 1], rgb[i + 2])
                val l = lab[0]
                val c = hypot(lab[1], lab[2])
                if (l < MIN_L || l > MAX_L || c < MIN_CHROMA) continue
                val dx = (x + 0.5f) / width - 0.5f
                val r = min(1f, hypot(dx, dy) * 1.4142135f)
                val cw = cos(r * PI.toFloat() / 2).let { it * it }
                val centre = CENTRE_FLOOR + (1f - CENTRE_FLOOR) * cw
                var hue = atan2(lab[2], lab[1]) * 180f / PI.toFloat()
                if (hue < 0) hue += 360f
                hist[min(BINS - 1, (hue / (360f / BINS)).toInt())] += c * c * centre
                kept++
                chromaSum += c
            }
        }
        if (kept < total * MIN_SHARE) return null

        val smooth = FloatArray(BINS) { hist[(it + BINS - 1) % BINS] + 2 * hist[it] + hist[(it + 1) % BINS] }
        var peak = 0
        for (b in 1 until BINS) if (smooth[b] > smooth[peak]) peak = b
        val all = hist.sum()
        if (all <= 0f) return null
        var near = 0f
        for (d in -4..4) near += hist[(peak + d + BINS) % BINS] // ±45° around the peak bin
        val confidence = near / all * (chromaSum / kept).toFloat()
        if (confidence < MIN_CONFIDENCE) return null

        // Refine the peak with its neighbours (centre of mass of the three smoothed bins), then the complement.
        val prev = smooth[(peak + BINS - 1) % BINS]
        val next = smooth[(peak + 1) % BINS]
        val denom = prev + smooth[peak] + next
        val offset = if (denom > 0f) (next - prev) / denom else 0f
        val peakHue = (peak + 0.5f + offset) * (360f / BINS)
        return ledColor((peakHue + if (match) 0f else 180f) % 360f)
    }

    /** The LED colour for [hueDeg] (Oklch hue): fixed lightness and chroma like the stock LEDs, gamut-clipped, max channel 1. */
    fun ledColor(hueDeg: Float): Triple<Float, Float, Float> {
        val l = if (hueDeg in 230f..290f) LED_L_BLUE else LED_L
        val h = hueDeg * PI.toFloat() / 180f
        var c = LED_C
        var lin = fromOklab(l, c * cos(h), c * sin(h))
        var tries = 0
        while ((lin.min() < 0f) && tries < 40) {
            c *= 0.93f
            lin = fromOklab(l, c * cos(h), c * sin(h))
            tries++
        }
        val r = max(0f, lin[0]); val g = max(0f, lin[1]); val b = max(0f, lin[2])
        val m = max(r, max(g, b)).coerceAtLeast(1e-4f)
        return Triple(r / m, g / m, b / m)
    }

    private fun toLinear(v: Float): Float {
        val x = v.coerceIn(0f, 1f)
        return if (x <= 0.04045f) x / 12.92f else ((x + 0.055f) / 1.055f).pow(2.4f)
    }

    private fun oklab(r8: Float, g8: Float, b8: Float): FloatArray {
        val r = toLinear(r8); val g = toLinear(g8); val b = toLinear(b8)
        val l = cbrt(0.4122214708f * r + 0.5363325363f * g + 0.0514459929f * b)
        val m = cbrt(0.2119034982f * r + 0.6806995451f * g + 0.1073969566f * b)
        val s = cbrt(0.0883024619f * r + 0.2817188376f * g + 0.6299787005f * b)
        return floatArrayOf(
            0.2104542553f * l + 0.7936177850f * m - 0.0040720468f * s,
            1.9779984951f * l - 2.4285922050f * m + 0.4505937099f * s,
            0.0259040371f * l + 0.7827717662f * m - 0.8086757660f * s,
        )
    }

    private fun fromOklab(l: Float, a: Float, b: Float): FloatArray {
        val l_ = l + 0.3963377774f * a + 0.2158037573f * b
        val m_ = l - 0.1055613458f * a - 0.0638541728f * b
        val s_ = l - 0.0894841775f * a - 1.2914855480f * b
        val l3 = l_ * l_ * l_; val m3 = m_ * m_ * m_; val s3 = s_ * s_ * s_
        return floatArrayOf(
            4.0767416621f * l3 - 3.3077115913f * m3 + 0.2309699292f * s3,
            -1.2684380046f * l3 + 2.6097574011f * m3 - 0.3413193965f * s3,
            -0.0041960863f * l3 - 0.7034186147f * m3 + 1.7076147010f * s3,
        )
    }
}
