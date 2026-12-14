package app.rawboy.rawvideo

import kotlin.math.max

/**
 * Denoise for RAW video exports (`shaders/video_denoise.frag`, run by [app.rawboy.gl.RawVideoFrameRenderer]): the
 * strength presets and the noise model the shader's thresholds come from. The web video page has the same in
 * `web/src/video/denoise.ts`: keep the two in step, their tests check the same numbers.
 */
object VideoDenoise {
    /** What the export dialog offers. */
    enum class Level(val label: String) {
        OFF("Off"),
        AUTO("Auto"),
        STRONG("Strong"),
    }

    /** The shader's two strengths: the history's largest weight and the spatial filter's radius in noise sigmas. */
    data class Strength(val temporal: Float, val spatial: Float)

    /** Per-channel noise variance of a developed frame: [a] × luminance + [b]. */
    class Model(val a: FloatArray, val b: FloatArray)

    /** Null = off. Auto keeps a still picture's noise at about 40 % (temporal 0.7), Strong at about 30 %. */
    fun strengthOf(level: Level): Strength? = when (level) {
        Level.OFF -> null
        Level.AUTO -> Strength(temporal = 0.7f, spatial = 1f)
        Level.STRONG -> Strength(temporal = 0.85f, spatial = 1.3f)
    }

    /**
     * The sensor's noise for a frame without SENSOR_NOISE_PROFILE (older takes): variance = S·x + O of the 0..1 raw
     * signal, fitted on Pixel 9 Pro DNGs (ISO 22, 483, 1410).
     */
    fun fallbackProfile(iso: Int): FloatArray {
        val i = max(iso, 1).toFloat()
        return floatArrayOf(7.3e-7f * i, 7e-7f + 2.3e-9f * i)
    }

    /** The noise profile to use: the frame's own (S, O) when it has one, else [fallbackProfile]. */
    fun profileOf(profile: FloatArray?, iso: Int): FloatArray {
        if (profile != null && profile.size >= 2 && profile[0] > 0f && profile[0].isFinite() && profile[1].isFinite()) {
            return floatArrayOf(profile[0], max(0f, profile[1]))
        }
        return fallbackProfile(iso)
    }

    private val LUMA = floatArrayOf(0.2627f, 0.678f, 0.0593f)

    /**
     * Per-channel noise variance of the developed frame from the sensor's noise profile [s], [o] (of the 0..1 raw
     * signal), the white balance [wb] (largest 1), the camera → Rec.2020 matrix [rowMajor] (after white balance) and
     * the gain [scale] the frame is developed at. Assumes a grey neighbourhood (each white-balanced channel equal);
     * [binned] = 2×2 binning, where green is the mean of two samples.
     */
    fun model(s: Float, o: Float, wb: FloatArray, rowMajor: FloatArray, scale: Float, binned: Boolean): Model {
        val count = floatArrayOf(1f, if (binned) 2f else 1f, 1f)
        // Luminance of a white-balanced grey of 1 through the matrix: luminance y = scale · g · greyLuma.
        var greyLuma = 0.0
        for (r in 0 until 3) greyLuma += LUMA[r] * (rowMajor[r * 3] + rowMajor[r * 3 + 1] + rowMajor[r * 3 + 2]).toDouble()
        greyLuma = max(greyLuma, 1e-6)
        val a = FloatArray(3)
        val b = FloatArray(3)
        for (r in 0 until 3) {
            var sa = 0.0
            var sb = 0.0
            for (j in 0 until 3) {
                // Raw signal x_j = g / wb_j; the channel's variance S·x_j + O, times (wb_j · m_rj · scale)².
                val k = rowMajor[r * 3 + j].toDouble() * rowMajor[r * 3 + j] / count[j]
                sa += k * wb[j]
                sb += k * wb[j] * wb[j]
            }
            a[r] = (sa * scale * s / greyLuma).toFloat()
            b[r] = (sb * scale * scale * o).toFloat()
        }
        return Model(a, b)
    }
}
