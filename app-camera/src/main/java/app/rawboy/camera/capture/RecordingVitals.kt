package app.rawboy.camera.capture

import android.content.Context
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import java.util.Locale

/**
 * Logs how a recording holds up every [INTERVAL_MS] (tag `RawBoyVideo`, line `vitals`): frames drawn into the encoder
 * and encoded per second, the encoded bitrate, the thermal status and headroom, and the battery. For long takes
 * (the 4K spike, docs/video-4k30.md): stream logcat to a file and read it back afterwards. Only logs; changes nothing.
 * [tick] is called by the recording's watch loop (main thread, ~5 Hz).
 */
class RecordingVitals(context: Context, private val recorder: VideoRecorder) {
    private val power = context.getSystemService(PowerManager::class.java)
    private val battery = context.getSystemService(BatteryManager::class.java)
    private var lastAt = SystemClock.uptimeMillis()
    private var lastSent = 0
    private var lastEncoded = 0
    private var lastBytes = 0L

    init {
        Log.i(TAG, "vitals: ${recorder.sink.width}x${recorder.sink.height} turns ${recorder.sink.turns}, ${recorder.variant}, ${status()}")
    }

    fun tick() {
        val now = SystemClock.uptimeMillis()
        val ms = now - lastAt
        if (ms < INTERVAL_MS) return
        val sent = recorder.sink.framesSent
        val encoded = recorder.videoFrames
        val bytes = recorder.videoBytes
        val s = ms / 1000f
        Log.i(
            TAG,
            String.format(
                Locale.ROOT, "vitals t=%ds: drawn %.1f fps, encoded %.1f fps, %.1f Mbit/s, %s",
                recorder.elapsedMs / 1000, (sent - lastSent) / s, (encoded - lastEncoded) / s, (bytes - lastBytes) * 8 / s / 1e6f, status(),
            ),
        )
        lastAt = now
        lastSent = sent
        lastEncoded = encoded
        lastBytes = bytes
    }

    private fun status(): String {
        val thermal = runCatching { THERMAL[power.currentThermalStatus] ?: power.currentThermalStatus.toString() }.getOrDefault("?")
        // Headroom: 1.0 = the point where the phone throttles hard (SEVERE); NaN when not available.
        val headroom = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            runCatching { power.getThermalHeadroom(HEADROOM_FORECAST_S) }.getOrDefault(Float.NaN)
        } else Float.NaN
        val level = runCatching { battery.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) }.getOrDefault(-1)
        val charging = runCatching { battery.isCharging }.getOrDefault(false)
        return String.format(Locale.ROOT, "thermal %s headroom(10s) %.2f, battery %d%%%s", thermal, headroom, level, if (charging) " charging" else "")
    }

    private companion object {
        const val TAG = "RawBoyVideo"
        const val INTERVAL_MS = 10_000L
        const val HEADROOM_FORECAST_S = 10
        val THERMAL = mapOf(
            PowerManager.THERMAL_STATUS_NONE to "NONE",
            PowerManager.THERMAL_STATUS_LIGHT to "LIGHT",
            PowerManager.THERMAL_STATUS_MODERATE to "MODERATE",
            PowerManager.THERMAL_STATUS_SEVERE to "SEVERE",
            PowerManager.THERMAL_STATUS_CRITICAL to "CRITICAL",
            PowerManager.THERMAL_STATUS_EMERGENCY to "EMERGENCY",
            PowerManager.THERMAL_STATUS_SHUTDOWN to "SHUTDOWN",
        )
    }
}
