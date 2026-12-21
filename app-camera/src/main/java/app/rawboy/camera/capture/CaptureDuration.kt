package app.rawboy.camera.capture

import kotlin.math.roundToInt

/**
 * Real capture duration for the shutter button's badge, calculated from the planned frame count
 * (1, 4, or 8) and the per-frame shutter speed ([exposureNs]).
 */
object CaptureDuration {
    /** Visual tone for the shutter badge and ring: white for a single frame, amber for a merged burst (4 or 8). */
    enum class BadgeTone {
        WHITE,
        AMBER,
    }

    /** White for 1 frame; amber for multi-frame merges (4 or 8 frames). */
    fun toneFor(frames: Int): BadgeTone = if (frames > 1) BadgeTone.AMBER else BadgeTone.WHITE

    /** Total exposure time in seconds for [frames] frames at [exposureNs] nanoseconds each. */
    fun totalSeconds(frames: Int, exposureNs: Long): Double {
        if (frames <= 0 || exposureNs <= 0L) return 0.0
        return frames.toDouble() * (exposureNs.toDouble() / 1_000_000_000.0)
    }

    /**
     * Compact numeric string in seconds (without the `"s"` unit, so callers can wrap it with `tr("%ss", value)`).
     *
     * - `< 0.095 s`: two decimals, floored at `"0.01"` (e.g. `"0.01"`, `"0.03"`, `"0.07"`).
     * - `0.095 ..< 9.95 s`: tenths, dropping `".0"` on whole seconds (e.g. `"0.1"`, `"0.5"`, `"1"`, `"1.3"`, `"4"`).
     * - `>= 9.95 s`: whole seconds (e.g. `"10"`, `"12"`).
     */
    fun formatSecondsValue(seconds: Double): String {
        if (!seconds.isFinite() || seconds <= 0.0) return "0.01"
        if (seconds < 0.095) {
            val centis = (seconds * 100.0).roundToInt().coerceIn(1, 9)
            return "0.0$centis"
        }
        if (seconds < 9.95) {
            val tenths = (seconds * 10.0).roundToInt()
            val whole = tenths / 10
            val frac = tenths % 10
            return if (whole >= 1 && frac == 0) "$whole" else "$whole.$frac"
        }
        return "${seconds.roundToInt()}"
    }

    /** Formatted duration value for [frames] frames at [exposureNs], or null when exposure is unknown. */
    fun formatValue(frames: Int, exposureNs: Long?): String? {
        if (frames <= 0 || exposureNs == null || exposureNs <= 0L) return null
        return formatSecondsValue(totalSeconds(frames, exposureNs))
    }

    /**
     * Remaining capture duration value while a burst is actively shooting ([captured] of [total] frames taken),
     * or null when exposure is unknown.
     */
    fun remainingValue(captured: Int, total: Int, exposureNs: Long?): String? {
        if (total <= 0 || exposureNs == null || exposureNs <= 0L) return null
        val left = (total - captured).coerceIn(1, total)
        return formatSecondsValue(totalSeconds(left, exposureNs))
    }
}
