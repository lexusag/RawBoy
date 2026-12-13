package app.rawboy.camera.capture

import android.content.Context
import android.os.Build
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * Feeds [ThermalPolicy] from what Android reports about heat while the camera is in front: the thermal status
 * (`PowerManager.addThermalStatusListener`) and the 10 s headroom forecast (`getThermalHeadroom`, Android 11+, polled:
 * it has no listener). Ticks every [WARM_TICK_MS] while warm (the cool-down is timed), every [COOL_TICK_MS] otherwise
 * (only the forecast needs it). Main thread: the listener runs on the main executor. Android's counterpart of iOS's
 * `ThermalMonitor`.
 */
class ThermalMonitor(context: Context, private val scope: CoroutineScope) {
    private val app = context.applicationContext
    private val power = app.getSystemService(PowerManager::class.java)

    var policy = ThermalPolicy()
        private set

    /** Called with the new actions and the events, whenever there are events. */
    var onChange: ((ThermalActions, List<ThermalEvent>) -> Unit)? = null

    /** Debug builds: a level forced on top of the readings (the hotter one wins); set before [start]. */
    var fakeLevel: ThermalLevel? = null

    private var status = ThermalLevel.NOMINAL
    private var forecast = ThermalLevel.NOMINAL
    private var ticker: Job? = null
    private var running = false

    private val listener = PowerManager.OnThermalStatusChangedListener { s ->
        if (!running) return@OnThermalStatusChangedListener
        status = ThermalPolicy.fromStatus(s)
        update()
    }

    fun start() {
        if (running || power == null) return
        running = true
        runCatching { power.addThermalStatusListener(ContextCompat.getMainExecutor(app), listener) }
            .onFailure { Log.w(TAG, "thermal listener", it) }
        status = ThermalPolicy.fromStatus(runCatching { power.currentThermalStatus }.getOrDefault(ThermalLadder.STATUS_NONE))
        readForecast()
        update()
        ticker = scope.launch {
            while (isActive) {
                delay(if (policy.needsTicks) WARM_TICK_MS else COOL_TICK_MS)
                readForecast()
                update()
            }
        }
    }

    /**
     * Stops watching and emits nothing. The policy starts over: its cool-down means nothing across a background period,
     * and the next [start] reads the real state and reports it (a phone that cooled down meanwhile reports no event,
     * so the owner applies [ThermalActions] from the level, not only from events).
     */
    fun stop() {
        if (!running) return
        running = false
        runCatching { power?.removeThermalStatusListener(listener) }
        ticker?.cancel()
        ticker = null
        status = ThermalLevel.NOMINAL
        forecast = ThermalLevel.NOMINAL
        policy = ThermalPolicy()
    }

    private fun readForecast() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || power == null) return
        // NaN when unsupported or asked more than about once a second: nominal.
        forecast = ThermalPolicy.fromHeadroom(runCatching { power.getThermalHeadroom(HEADROOM_FORECAST_S) }.getOrDefault(Float.NaN))
    }

    private fun update() {
        if (!running) return
        val forced = fakeLevel
        policy.set(if (forced != null) maxOf(status, forced) else status, forecast)
        val events = policy.evaluate(SystemClock.uptimeMillis())
        if (events.isNotEmpty()) {
            Log.i(TAG, "thermal: ${policy.level} ($events; status $status, forecast $forecast)")
            onChange?.invoke(policy.actions, events)
        }
    }

    private companion object {
        const val TAG = "RawBoyCamera"
        const val WARM_TICK_MS = 1_000L
        const val COOL_TICK_MS = 5_000L
        const val HEADROOM_FORECAST_S = 10
    }
}
