package app.rawboy.auto.analysis

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sqrt

/**
 * Live noise of a camera frame from the sensor's own noise model (Camera2 `SENSOR_NOISE_PROFILE`), for denoise that
 * runs only when the noise needs it (Camera's video; docs/high-iso-denoise.md). Costs nothing per frame on the GPU:
 * the camera reports the model with every capture result.
 *
 * The profile says a photosite's variance at a normalised raw level `x` (0..1 = black..white) is `S·x + O`. RawBoy's
 * colour denoise slider is sized from the noise std in the sqrt domain of the develop's input
 * ([AutoTone.measuredNoiseSettings]: slider = 2600 × std × 2^((exposure + 0.7) / 2)), so [colorDenoise] works that std
 * out at the raw level the develop shows as middle grey and puts it through the same formula.
 */
object LiveNoise {
    /** Display middle grey, after the develop's exposure and its 0.7 EV base lift. */
    private const val GREY = 0.18f

    /**
     * Measured chroma std (`noise.cpp estimateNoise` on a developed raw) per predicted photosite std: the colour matrix
     * amplifies noise, demosaic and binning correlate it. Guessed at 1; fit it on the phone by comparing the gate's
     * log line with a photo's `measured … chroma` line of the same scene (docs/high-iso-denoise.md, step 0).
     */
    const val PROFILE_TO_CHROMA = 1f

    /**
     * Colour denoise slider (0..100) the frame's noise asks for. [s] and [o]: `SENSOR_NOISE_PROFILE` averaged over the
     * CFA channels; [gain]: raw units → develop input (a frame's post-raw boost, 1 = none); [exposureEv]: the develop's
     * exposure. 0 when the camera reports no profile.
     */
    fun colorDenoise(s: Float, o: Float, gain: Float, exposureEv: Float): Float {
        if (!(s > 0f || o > 0f) || !(gain > 0f)) return 0f
        val shown = 2f.pow(exposureEv + AutoTone.BASE_EXPOSURE_EV)
        // The raw level the picture shows as middle grey; never above white.
        val rawGrey = (GREY / (gain * shown)).coerceIn(1e-4f, 1f)
        val sigmaRaw = sqrt(max(s * rawGrey + o, 0f))
        // d sqrt(g x) = sqrt(g) dx / (2 sqrt(x)): the std in the develop input's sqrt domain.
        val sigmaSqrt = sqrt(gain) * sigmaRaw / (2f * sqrt(rawGrey))
        val chroma = sigmaSqrt * PROFILE_TO_CHROMA
        return (AutoTone.COLOR_DENOISE_PER_STD * chroma * sqrt(shown)).coerceIn(0f, 100f)
    }
}

/**
 * Turns [LiveNoise.colorDenoise] readings into a strength that is 0 at low noise and never pumps: the median of the
 * last [windowMs], switched on at [onAt] and off below [offAt] (hysteresis), and moved at most [rampPerSecond] slider
 * units per second. Pure; not thread safe (one caller).
 */
class LiveNoiseGate(
    val onAt: Float = ON_AT,
    val offAt: Float = OFF_AT,
    private val rampPerSecond: Float = RAMP_PER_SECOND,
    private val windowMs: Long = WINDOW_MS,
) {
    private val readings = ArrayDeque<Pair<Long, Float>>()
    private var lastMs = Long.MIN_VALUE

    /** Whether the noise is past the gate now. */
    var active = false
        private set

    /** The strength in force (0..100), as returned by the last [update]. */
    var strength = 0f
        private set

    /** The median reading of the window, as the last [update] saw it. */
    var median = 0f
        private set

    /** Adds a reading taken at [nowMs] and returns the strength to use (0 = off). */
    fun update(reading: Float, nowMs: Long): Float {
        readings.addLast(nowMs to reading.coerceIn(0f, 100f))
        while (readings.size > 1 && nowMs - readings.first().first > windowMs) readings.removeFirst()
        median = readings.map { it.second }.sorted().let { v ->
            if (v.size % 2 == 1) v[v.size / 2] else (v[v.size / 2 - 1] + v[v.size / 2]) / 2f
        }
        active = if (active) median >= offAt else median >= onAt
        val target = if (active) median else 0f
        val dt = if (lastMs == Long.MIN_VALUE) 0f else (nowMs - lastMs).coerceAtLeast(0L) / 1000f
        lastMs = nowMs
        val step = rampPerSecond * dt
        strength = if (abs(target - strength) <= step) target
        else if (target > strength) min(target, strength + step) else max(target, strength - step)
        return strength
    }

    /** Jumps the strength to what the window asks for now (a recording starts: it keeps one strength). */
    fun settle() {
        strength = if (active) median else 0f
    }

    /** Back to off, as for a new lens or session. */
    fun reset() {
        readings.clear()
        lastMs = Long.MIN_VALUE
        active = false
        strength = 0f
        median = 0f
    }

    companion object {
        /**
         * Colour denoise the noise must ask for before anything runs. With the Pixel 9 Pro's DNG noise profiles at 0 EV
         * the reading is ~9 at ISO 22, ~32 at ISO 483 and ~54 at ISO 1410, so 40 switches on near ISO 800. To be fitted
         * on the phone against how the video looks.
         */
        const val ON_AT = 40f
        const val OFF_AT = ON_AT * 0.7f
        const val RAMP_PER_SECOND = 15f
        const val WINDOW_MS = 1000L
    }
}
