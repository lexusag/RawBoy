package app.rawboy.rawvideo

/**
 * The video torch's rules that need no Android (RawBoy Camera's video mode and RawBoy Video; `TorchRulesTest`).
 *
 * The torch is the flash LED held on (Camera2 `FLASH_MODE_TORCH`, which works with `CONTROL_AE_MODE_ON` and with
 * `CONTROL_AE_MODE_OFF`, so in auto and manual exposure alike). It draws about a watt and sits next to the camera
 * module, so on a long take it adds to the heat that already throttles recording: it goes out by itself once the
 * phone is hot ([HOT_STATUS]) or the battery runs low unplugged ([MIN_BATTERY_PCT]), before the recording's own limits
 * (critical heat, 5% battery) would stop the take.
 */
object TorchRules {
    /** `PowerManager.THERMAL_STATUS_SEVERE`: the phone throttles hard from here on. */
    const val HOT_STATUS = 3

    /** Unplugged at or below this battery level (%), the torch goes out (the recording itself stops at 5%). */
    const val MIN_BATTERY_PCT = 10

    /** Why the torch must go out. */
    enum class Off(val message: String) {
        HOT("Phone is hot: torch off"),
        LOW_BATTERY("Battery low: torch off"),
    }

    /**
     * Why the torch must be off now, or null when it may stay on. [thermalStatus] is `PowerManager`'s status (negative
     * = unknown), [batteryPct] the battery's level (negative = unknown).
     */
    fun mustBeOff(thermalStatus: Int, batteryPct: Int, charging: Boolean): Off? = when {
        thermalStatus >= HOT_STATUS -> Off.HOT
        !charging && batteryPct in 0..MIN_BATTERY_PCT -> Off.LOW_BATTERY
        else -> null
    }

    /** Whether a camera has a torch: the flash unit is the logical camera's, so a physical lens of it has one too. */
    fun hasTorch(cameraFlash: Boolean?, lensFlash: Boolean?): Boolean = cameraFlash == true || lensFlash == true
}
