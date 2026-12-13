package app.rawboy.camera.capture

import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * What the info readout (shutter, ISO, kelvin) and the viewfinder's one lock chip show (port of iOS `InfoReadout.swift`,
 * design pages 15 and 07). Pure, so the rules are tested without a camera.
 */
data class InfoReadout(
    val focusLocked: Boolean = false,
    val tracking: Boolean = false,
    val aeLocked: Boolean = false,
    val manualExposure: Boolean = false,
    val whiteBalanceHeld: Boolean = false,
    /** The Exposure setting (EV), 0 = the camera's own. */
    val exposureEv: Float = 0f,
) {
    /** The one chip at the viewfinder's top. */
    enum class Chip { TRACKING, AE_AF_LOCK, AF_LOCK }

    /** ISO and shutter are held: AE LOCK, or set by hand. */
    val exposureHeld: Boolean get() = aeLocked || manualExposure

    /** Exposure is off zero. */
    val evHeld: Boolean get() = exposureEv != 0f

    /** A value is held: the readout's ✕, which goes back to auto. */
    val held: Boolean get() = exposureHeld || whiteBalanceHeld || evHeld

    /**
     * The one chip: the focus lock (AE/AF LOCK when AE LOCK is on too). A held exposure or white balance needs none:
     * the readout, always on screen, says it.
     */
    val chip: Chip?
        get() = when {
            !focusLocked -> null
            tracking -> Chip.TRACKING
            aeLocked -> Chip.AE_AF_LOCK
            else -> Chip.AF_LOCK
        }

    companion object {
        /** Exposure as cameras show it, from third stops: 0, +⅓, −1⅓, +3. The one format for every place it is shown. */
        fun evText(thirds: Int): String {
            if (thirds == 0) return "0"
            val whole = abs(thirds) / 3
            val fraction = arrayOf("", "⅓", "⅔")[abs(thirds) % 3]
            return (if (thirds > 0) "+" else "−") + (if (whole > 0) "$whole" else "") + fraction
        }

        /** A shutter speed as cameras write it: 1/125 under 0.3 s, else seconds with a double prime (0.5", 1", 2"). */
        fun shutterText(exposureNs: Long): String {
            if (exposureNs <= 0L) return "—"
            val seconds = exposureNs / 1e9
            if (seconds < 0.3) return "1/${(1 / seconds).roundToInt().coerceAtLeast(1)}"
            val tenths = (seconds * 10).roundToInt()
            return (if (tenths % 10 == 0) "${tenths / 10}" else "${tenths / 10}.${tenths % 10}") + "\""
        }

        /** A colour temperature as the camera shows it: to the nearest 50 K. */
        fun kelvinText(kelvin: Float): String = "${(kelvin / 50f).roundToInt() * 50}K"
    }
}
