package app.rawboy.video.capture

import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager

/**
 * Tracks Android's [PowerManager] thermal status so sustained RAW writes warn and stop cleanly on CRITICAL, and reads
 * the phone's temperature every [POLL_MS] for the capture screen: the battery's sensor (the only temperature Android
 * gives apps in °C) and the thermal headroom (API 30+: 1.0 = the phone starts throttling hard).
 */
class ThermalMonitor(
    private val context: Context,
    private val onStatus: (Level) -> Unit,
    private val onTemperature: (Reading) -> Unit = {},
) {
    enum class Level(val label: String, val isWarning: Boolean, val shouldStop: Boolean) {
        COOL("Cool", false, false),
        LIGHT("Warm", false, false),
        MODERATE("Warm+", false, false),
        SEVERE("Hot", true, false),
        CRITICAL("Thermal Limit", true, true),
    }

    /** One temperature reading: battery °C (NaN if unknown) and thermal headroom (NaN if unknown). */
    data class Reading(val batteryC: Float, val headroom: Float)

    private val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
    private val listener = PowerManager.OnThermalStatusChangedListener { status ->
        onStatus(fromAndroid(status))
    }
    private val handler = Handler(Looper.getMainLooper())
    private val poll = object : Runnable {
        override fun run() {
            onTemperature(read())
            handler.postDelayed(this, POLL_MS)
        }
    }

    fun current(): Level = fromAndroid(pm.currentThermalStatus)

    fun start() {
        onStatus(current())
        runCatching { pm.addThermalStatusListener(listener) }
        handler.removeCallbacks(poll)
        handler.post(poll)
    }

    fun stop() {
        runCatching { pm.removeThermalStatusListener(listener) }
        handler.removeCallbacks(poll)
    }

    /** Battery temperature from the sticky battery broadcast (tenths of a degree), and the thermal headroom. */
    fun read(): Reading {
        val battery = runCatching {
            context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
                ?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE)
                ?.takeIf { it != Int.MIN_VALUE }
                ?.let { it / 10f }
        }.getOrNull() ?: Float.NaN
        // Forecast 10 s ahead; NaN when the phone doesn't support it (or is asked more than once a second).
        val headroom = if (Build.VERSION.SDK_INT >= 30) runCatching { pm.getThermalHeadroom(10) }.getOrDefault(Float.NaN) else Float.NaN
        return Reading(battery, headroom)
    }

    private fun fromAndroid(status: Int): Level = when {
        status >= PowerManager.THERMAL_STATUS_CRITICAL -> Level.CRITICAL
        status >= PowerManager.THERMAL_STATUS_SEVERE -> Level.SEVERE
        status >= PowerManager.THERMAL_STATUS_MODERATE -> Level.MODERATE
        status >= PowerManager.THERMAL_STATUS_LIGHT -> Level.LIGHT
        else -> Level.COOL
    }

    companion object {
        /** Every 2 s: the headroom API answers NaN when asked more than about once a second. */
        const val POLL_MS = 2_000L
    }
}
