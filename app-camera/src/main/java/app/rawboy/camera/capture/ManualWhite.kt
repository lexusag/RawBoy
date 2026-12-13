package app.rawboy.camera.capture

import kotlin.math.roundToInt

/**
 * White balance set by hand on the WB scale (port of iOS `ManualWhite.swift`): a colour temperature in RawBoy's own
 * kelvin (`WhiteBalance`, the same as the readout and Pro's slider), with the tint the automatic white balance had when
 * the hand took over. Android leaves the camera's AWB running and develops the frames and the shot's raw at this white
 * instead of the as-shot one, so the viewfinder, the photo and the DNG opened in RawBoy agree.
 */
data class ManualWhite private constructor(val kelvin: Float, val tint: Float) {
    companion object {
        /** The WB scale's range and step (K). */
        const val MIN_KELVIN = 2000f
        const val MAX_KELVIN = 10_000f
        const val STEP = 100f

        operator fun invoke(kelvin: Float, tint: Float): ManualWhite = ManualWhite(snap(kelvin), if (tint.isFinite()) tint else 0f)

        /** [kelvin] on the scale's steps within its range. */
        fun snap(kelvin: Float): Float {
            val k = if (kelvin.isFinite()) kelvin.coerceIn(MIN_KELVIN, MAX_KELVIN) else 5000f
            return (k / STEP).roundToInt() * STEP
        }
    }
}
