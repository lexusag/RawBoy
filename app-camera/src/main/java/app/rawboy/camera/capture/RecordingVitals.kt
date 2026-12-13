package app.rawboy.camera.capture

import android.content.Context
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import app.rawboy.gl.GpuStats
import app.rawboy.gl.VideoDropStats
import java.io.File
import java.util.Locale
import java.util.concurrent.Executors

/** What [RecordingVitals] reads from a recording, whichever path records it. */
interface VitalsSource {
    val name: String
    /** The first line's description: size, rate, depth, path. */
    val header: String
    /** Frames drawn into (or queued for) the encoder so far. */
    val framesSent: Int
    val framesEncoded: Int
    val bytesWritten: Long
    val elapsedMs: Long
}

/** The ISP path's [VideoRecorder]. */
private class IspVitals(private val r: VideoRecorder) : VitalsSource {
    override val name: String get() = r.name
    override val header: String
        get() = "${r.sink.width}x${r.sink.height}@${r.fps}fps ${if (r.isTenBit) "10-bit" else "8-bit"} turns ${r.sink.turns}, ${r.variant}"
    override val framesSent: Int get() = r.sink.framesSent
    override val framesEncoded: Int get() = r.videoFrames
    override val bytesWritten: Long get() = r.videoBytes
    override val elapsedMs: Long get() = r.elapsedMs
}

/**
 * Logs how a recording holds up every [INTERVAL_MS] (tag `RawBoyVideo`, line `vitals`): frames drawn into the encoder
 * and encoded per second, the encoded bitrate, the thermal status and headroom, the battery, dropped frames, and GPU ms
 * per stage. Kept in `files/video-vitals.txt` (the last [KEEP_LINES]), written on a background thread so the main
 * thread never blocks on disk I/O, and included in the device report. Also evaluates [ThermalLadder] every
 * [THERMAL_CHECK_MS] so long takes shed display heat or stop cleanly before the OS kills the camera.
 */
class RecordingVitals(private val context: Context, private val recorder: VitalsSource) {
    constructor(context: Context, recorder: VideoRecorder) : this(context, IspVitals(recorder))

    private val file = fileOf(context)
    private val power = context.getSystemService(PowerManager::class.java)
    private val battery = context.getSystemService(BatteryManager::class.java)
    private var lastAt = SystemClock.uptimeMillis()
    private var lastThermalAt = 0L
    private var lastAction = ThermalLadder.Action()

    /** The last headroom read: Android answers NaN to a second read within a second, so it is read once per check. */
    private var lastHeadroom = Float.NaN
    private var lastSent = 0
    private var lastEncoded = 0
    private var lastBytes = 0L

    init {
        GpuStats.last = null
        VideoDropStats.last = null
        record("vitals ${recorder.name}: ${recorder.header}, ${statusText()}")
    }

    /** Evaluates [ThermalLadder] at most every [THERMAL_CHECK_MS] and logs vitals every [INTERVAL_MS]. */
    fun tick(): ThermalLadder.Action {
        val now = SystemClock.uptimeMillis()
        if (now - lastThermalAt >= THERMAL_CHECK_MS) {
            lastThermalAt = now
            val thermal = runCatching { power.currentThermalStatus }.getOrDefault(ThermalLadder.STATUS_NONE)
            val headroom = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                runCatching { power.getThermalHeadroom(HEADROOM_FORECAST_S) }.getOrDefault(Float.NaN)
            } else Float.NaN
            lastHeadroom = headroom
            val level = runCatching { battery.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) }.getOrDefault(-1)
            val charging = runCatching { battery.isCharging }.getOrDefault(false)
            val freeBytes = VideoRecorder.availableStorageBytes(context)
            lastAction = ThermalLadder.evaluate(thermal, headroom, level, charging, freeBytes)
        }
        val ms = now - lastAt
        if (ms >= INTERVAL_MS) {
            val sent = recorder.framesSent
            val encoded = recorder.framesEncoded
            val bytes = recorder.bytesWritten
            val s = ms / 1000f
            val drops = VideoDropStats.last?.let { "; drops: $it" } ?: ""
            val gpu = GpuStats.last?.let { "; $it" } ?: ""
            record(
                String.format(
                    Locale.ROOT, "vitals t=%ds: drawn %.1f fps, encoded %.1f fps, %.1f Mbit/s, %s",
                    recorder.elapsedMs / 1000, (sent - lastSent) / s, (encoded - lastEncoded) / s, (bytes - lastBytes) * 8 / s / 1e6f, statusText(),
                ) + drops + gpu,
            )
            lastAt = now
            lastSent = sent
            lastEncoded = encoded
            lastBytes = bytes
        }
        return lastAction
    }

    /** Logs [line] and appends it to [file] on a background thread (never blocks the main thread). */
    private fun record(line: String) {
        Log.i(TAG, line)
        val stamped = "${java.text.SimpleDateFormat("MM-dd HH:mm:ss", Locale.ROOT).format(java.util.Date())} $line"
        io.execute {
            runCatching {
                val old = if (file.exists()) file.readLines() else emptyList()
                file.writeText((old.takeLast(KEEP_LINES - 1) + stamped).joinToString("\n", postfix = "\n"))
            }.onFailure { Log.w(TAG, "vitals file", it) }
        }
    }

    private fun statusText(): String {
        val thermal = runCatching { THERMAL[power.currentThermalStatus] ?: power.currentThermalStatus.toString() }.getOrDefault("?")
        // Headroom: 1.0 = the point where the phone throttles hard (SEVERE); NaN when not available.
        val headroom = lastHeadroom
        val level = runCatching { battery.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) }.getOrDefault(-1)
        val charging = runCatching { battery.isCharging }.getOrDefault(false)
        return String.format(Locale.ROOT, "thermal %s headroom(10s) %.2f, battery %d%%%s", thermal, headroom, level, if (charging) " charging" else "")
    }

    companion object {
        private const val TAG = "RawBoyVideo"
        private const val KEEP_LINES = 400
        private val io = Executors.newSingleThreadExecutor { r -> Thread(r, "RawBoy-vitals").apply { isDaemon = true } }

        private fun fileOf(context: Context) = File(context.filesDir, "video-vitals.txt")

        /** The kept vitals lines, oldest first (the device report's), or none. */
        fun history(context: Context): List<String> = runCatching { fileOf(context).takeIf { it.exists() }?.readLines() }.getOrNull().orEmpty()

        private const val INTERVAL_MS = 10_000L
        private const val THERMAL_CHECK_MS = 5_000L
        private const val HEADROOM_FORECAST_S = 10
        private val THERMAL = mapOf(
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
