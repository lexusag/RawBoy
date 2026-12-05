package app.rawboy.video.capture

import android.content.Context
import android.os.PowerManager

/** Tracks Android's [PowerManager] thermal status so sustained RAW writes warn and stop cleanly on CRITICAL. */
class ThermalMonitor(
    context: Context,
    private val onStatus: (Level) -> Unit,
) {
    enum class Level(val label: String, val isWarning: Boolean, val shouldStop: Boolean) {
        COOL("Cool", false, false),
        LIGHT("Warm", false, false),
        MODERATE("Warm+", false, false),
        SEVERE("Hot", true, false),
        CRITICAL("Thermal Limit", true, true),
    }

    private val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
    private val listener = PowerManager.OnThermalStatusChangedListener { status ->
        onStatus(fromAndroid(status))
    }

    fun current(): Level = fromAndroid(pm.currentThermalStatus)

    fun start() {
        onStatus(current())
        runCatching { pm.addThermalStatusListener(listener) }
    }

    fun stop() {
        runCatching { pm.removeThermalStatusListener(listener) }
    }

    private fun fromAndroid(status: Int): Level = when {
        status >= PowerManager.THERMAL_STATUS_CRITICAL -> Level.CRITICAL
        status >= PowerManager.THERMAL_STATUS_SEVERE -> Level.SEVERE
        status >= PowerManager.THERMAL_STATUS_MODERATE -> Level.MODERATE
        status >= PowerManager.THERMAL_STATUS_LIGHT -> Level.LIGHT
        else -> Level.COOL
    }
}
