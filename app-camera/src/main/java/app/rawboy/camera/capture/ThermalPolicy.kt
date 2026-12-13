package app.rawboy.camera.capture

/**
 * How hot the phone is, from nothing to "the system is about to shut down", on the scale iOS's Camera uses
 * (`ios/Camera/capture/ThermalPolicy.swift`). Android's readings map onto it with [fromStatus] and [fromHeadroom].
 */
enum class ThermalLevel { NOMINAL, FAIR, SERIOUS, CRITICAL, SHUTDOWN }

/** What photo mode does at the current level (a recording has its own rules: [ThermalLadder]). */
data class ThermalActions(val level: ThermalLevel = ThermalLevel.NOMINAL) {
    /** The screen draws the viewfinder at most 24 times a second; capture is untouched. */
    val previewFps24: Boolean get() = level >= ThermalLevel.CRITICAL

    /** The photo viewfinder leaves out grain, halation and bloom (photos are developed with all of them). */
    val lightPreview: Boolean get() = level >= ThermalLevel.CRITICAL

    /** The heat pill over the viewfinder. */
    val indicator: Boolean get() = level >= ThermalLevel.CRITICAL

    /** Shots wait as DNGs instead of being developed, while the camera is on screen: the GPU and CPU get to cool. */
    val pauseDevelop: Boolean get() = level >= ThermalLevel.CRITICAL
}

sealed interface ThermalEvent {
    /** The level went up to this one. */
    data class Raised(val level: ThermalLevel) : ThermalEvent

    /** The level came down to this one (after the cool-down). */
    data class Cooled(val level: ThermalLevel) : ThermalEvent
}

/**
 * The photo-mode heat rules, pure (JVM-tested): the monitor feeds it the two readings and the time. A port of iOS's
 * `ThermalPolicy` without its recording rules, which Android's [ThermalLadder] already covers.
 *
 * - The level follows the hotter of the two readings up at once, and comes down only after the readings have stayed
 *   lower for [COOLDOWN_MS] (so a phone hovering around a threshold doesn't flip the viewfinder back and forth).
 * - `SERIOUS`: nothing shows, the picture stays as it is (a warm phone is normal use; iOS the same since #671).
 *   `CRITICAL`: lighter, slower viewfinder, the pill, and shots stop being developed while the camera is on screen; the DNGs are safe and develop once it cools down or the camera is left.
 */
class ThermalPolicy {
    var level = ThermalLevel.NOMINAL
        private set
    private var status = ThermalLevel.NOMINAL
    private var forecast = ThermalLevel.NOMINAL
    private var lowerSince: Long? = null

    val actions: ThermalActions get() = ThermalActions(level)

    /** The latest readings: the phone's thermal status and the headroom forecast, each already on the scale. */
    fun set(status: ThermalLevel, forecast: ThermalLevel) {
        this.status = status
        this.forecast = forecast
    }

    /** True while a reading is above nominal or the level hasn't settled: the monitor keeps ticking quickly. */
    val needsTicks: Boolean get() = level > ThermalLevel.NOMINAL || maxOf(status, forecast) > ThermalLevel.NOMINAL

    /** Moves the level for the readings and the time ([nowMs], monotonic); returns what changed. */
    fun evaluate(nowMs: Long): List<ThermalEvent> {
        val raw = maxOf(status, forecast)
        val since = lowerSince
        return when {
            raw > level -> {
                level = raw
                lowerSince = null
                listOf(ThermalEvent.Raised(raw))
            }
            raw < level && since == null -> {
                lowerSince = nowMs
                emptyList()
            }
            raw < level && since != null && nowMs - since >= COOLDOWN_MS -> {
                level = raw
                lowerSince = null
                listOf(ThermalEvent.Cooled(raw))
            }
            raw < level -> emptyList()
            else -> {
                lowerSince = null
                emptyList()
            }
        }
    }

    companion object {
        const val COOLDOWN_MS = 10_000L

        /**
         * `PowerManager.THERMAL_STATUS_*` on the scale. LIGHT and MODERATE change nothing (a Pixel reaches MODERATE in
         * ordinary camera use); SEVERE is iOS's serious, CRITICAL its critical, EMERGENCY and SHUTDOWN its shutdown.
         */
        fun fromStatus(status: Int): ThermalLevel = when {
            status >= STATUS_EMERGENCY -> ThermalLevel.SHUTDOWN
            status >= ThermalLadder.STATUS_CRITICAL -> ThermalLevel.CRITICAL
            status >= ThermalLadder.STATUS_SEVERE -> ThermalLevel.SERIOUS
            status >= ThermalLadder.STATUS_LIGHT -> ThermalLevel.FAIR
            else -> ThermalLevel.NOMINAL
        }

        /**
         * `PowerManager.getThermalHeadroom` (1.0 = severe throttling) on the scale: a forecast past [ThermalLadder]'s
         * severe threshold lightens the viewfinder before the status says SEVERE, as iOS's camera system pressure does.
         * It never pauses the develop: the forecast swings with load. NaN (unsupported, or asked too often) is nominal.
         */
        fun fromHeadroom(headroom: Float): ThermalLevel = when {
            !headroom.isFinite() -> ThermalLevel.NOMINAL
            headroom >= ThermalLadder.HEADROOM_SEVERE -> ThermalLevel.SERIOUS
            headroom >= ThermalLadder.HEADROOM_MODERATE -> ThermalLevel.FAIR
            else -> ThermalLevel.NOMINAL
        }

        /** `PowerManager.THERMAL_STATUS_EMERGENCY` (SHUTDOWN is 6). */
        const val STATUS_EMERGENCY = 5
    }
}
