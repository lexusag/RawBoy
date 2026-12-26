package app.rawboy.gimbal

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.util.Log
import androidx.core.content.ContextCompat
import app.rawboy.gimbal.GimbalFollow.Directions
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.util.Locale
import kotlin.math.abs

/**
 * A DJI Osmo Mobile gimbal on Bluetooth: its buttons work the camera ([onEvent]) and it turns to keep a tracked subject
 * in the picture ([see], [unfollow]). The buttons are read
 * only from an Osmo Mobile 7: other models' reports differ.
 *
 * All methods can be called from any thread; [onEvent] comes on the gimbal's own.
 */
class Gimbal(context: Context, private val onEvent: (GimbalEvent) -> Unit) {
    enum class Status { OFF, SEARCHING, CONNECTED }

    private val app = context.applicationContext
    private val prefs = app.getSharedPreferences("gimbal", Context.MODE_PRIVATE)
    private val thread = HandlerThread("RawBoy-gimbal").apply { start() }
    private val handler = Handler(thread.looper)

    private val _status = MutableStateFlow(Status.OFF)
    val status = _status.asStateFlow()

    private val _known = MutableStateFlow(prefs.getString("name", null))

    /** Name of the gimbal connected last, which is the one waited for; null = any nearby. */
    val known = _known.asStateFlow()

    // Only on the gimbal's thread:
    private val link = GimbalLink(app, handler)
    private val parser = Duml.Parser()
    private val handle = OsmoHandle()
    private val follow = GimbalFollow(loadDirections())
    private var type = -1
    /** Whether this connection's reports of the handle are read; null before the first (for the log). */
    private var handleHeard: Boolean? = null
    /** The handle's button bytes last logged. */
    private var buttons = 0
    private var sequence = 0
    /** When a turn was last logged, and the commands Bluetooth didn't take since. */
    private var turnLogged = 0L
    private var refused = 0
    private var moving = false
    /** When the last command went out. */
    private var lastSent = 0L
    /** Every sighting and command in the log: `adb shell setprop log.tag.RawBoyGimbalTrace DEBUG`, then track anew. */
    private var tracing = false
    private var saved = follow.directions

    fun hasPermission(): Boolean =
        PERMISSIONS.all { ContextCompat.checkSelfPermission(app, it) == PackageManager.PERMISSION_GRANTED }

    fun start() {
        handler.post {
            handler.removeCallbacks(letGo)
            if (_status.value != Status.OFF || !hasPermission()) return@post
            _status.value = Status.SEARCHING
            link.start(prefs.getString("address", null))
        }
    }

    /** Lets go of the gimbal; [soon] false waits a little, for a camera that is back in a moment. */
    fun stop(soon: Boolean = true) {
        handler.post {
            halt()
            handler.removeCallbacks(letGo)
            if (soon) letGo.run() else handler.postDelayed(letGo, LINGER_MS)
        }
    }

    /** Forgets the gimbal and what was learned about it, and looks for the nearest one if it was running. */
    fun forget() {
        handler.post {
            val running = _status.value != Status.OFF
            halt()
            letGo.run()
            prefs.edit().clear().apply()
            _known.value = null
            follow.directions = Directions()
            saved = follow.directions
            if (running) start()
        }
    }

    fun close() {
        stop()
        handler.post { thread.quitSafely() }
    }

    /** The tracked subject is at [angles] in a viewfinder frame taken at [at] (System.nanoTime); [changed]: it is another one. */
    fun see(angles: ViewAngles, at: Long, front: Boolean, degrees: Int, changed: Boolean = false) {
        if (_status.value != Status.CONNECTED) return
        handler.post {
            if (!feeling) tracing = Log.isLoggable(TRACE, Log.DEBUG)
            feel(true)
            follow.see(angles, at, front, degrees, changed)
            if (tracing) Log.d(TRACE, "seen at %.1f, %.1f deg%s, %d ms ago".format(
                Locale.ROOT, angles.right, angles.up, if (changed) ", changed" else "", (System.nanoTime() - at) / 1_000_000L,
            ))
        }
    }

    /** Nothing is tracked any more: the gimbal eases to a stop. */
    fun unfollow() {
        if (_status.value == Status.CONNECTED) handler.post {
            follow.stop()
            feel(false)
        }
    }

    private val sensors = app.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private var feeling = false
    private val gyroscope = object : SensorEventListener {
        override fun onSensorChanged(e: SensorEvent) =
            follow.felt(e.values[0] * DEGREES, e.values[1] * DEGREES, e.values[2] * DEGREES, System.nanoTime())

        override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit
    }

    /** The phone's gyroscope is read only while something is followed. */
    private fun feel(on: Boolean) {
        if (on == feeling) return
        feeling = on
        if (on) {
            sensors.getDefaultSensor(Sensor.TYPE_GYROSCOPE)?.let { sensors.registerListener(gyroscope, it, SensorManager.SENSOR_DELAY_GAME, handler) }
        } else {
            sensors.unregisterListener(gyroscope)
        }
    }

    private fun received(f: Duml.Frame) {
        if (f.set != Duml.SET_GIMBAL) return
        when (f.id) {
            Duml.ID_TYPE -> f.payload.firstOrNull()?.let {
                val t = it.toInt() and 0xFF
                if (t != type) {
                    Log.i(TAG, "gimbal type 0x%02X".format(t))
                    prefs.edit().putInt("type", t).apply()
                }
                type = t
            }
            // Another model's bits would mean other buttons.
            Duml.ID_HANDLE -> {
                val ours = type == OsmoHandle.OSMO_MOBILE_7
                if (ours != handleHeard) {
                    handleHeard = ours
                    Log.i(TAG, if (ours) "its buttons are heard" else "its buttons are ignored (type 0x%02X)".format(type and 0xFF))
                }
                logButtons(f.payload)
                if (ours) handle.report(f.payload, SystemClock.uptimeMillis()).forEach(::tell)
            }
        }
    }

    /** The button bytes as they change, to see how the gimbal reports a gesture ([OsmoHandle]). */
    private fun logButtons(p: ByteArray) {
        if (p.size < 7) return
        val now = p.drop(4).joinToString(" ") { "%02X".format(it) }
        val bits = (p[4].toInt() and 0xFF shl 16) or (p[5].toInt() and 0xFF shl 8) or (p[6].toInt() and 0xFF)
        if (bits == buttons) return
        buttons = bits
        Log.d(TAG, "handle $now")
    }

    /** Once a second while it turns: what it is asked for, to tell a gimbal that doesn't obey from one not asked. */
    private fun logTurn(yaw: Float, pitch: Float, sent: Boolean) {
        if (!sent) refused++
        val now = SystemClock.uptimeMillis()
        if (now - turnLogged < TURN_LOG_MS) return
        Log.i(TAG, "turning at %.1f, %.1f deg/s; %d commands not sent; %s".format(Locale.ROOT, yaw, pitch, refused, follow.state()))
        turnLogged = now
        refused = 0
    }

    private fun tell(event: GimbalEvent) {
        Log.i(TAG, "pressed: $event")
        onEvent(event)
    }

    private val tick = object : Runnable {
        override fun run() {
            if (!link.ready) return
            handler.postDelayed(this, TICK_MS)
            handle.tick(SystemClock.uptimeMillis()).forEach(::tell)
            val (yaw, pitch) = follow.speed(System.nanoTime(), handle.stickX, handle.stickY)
            val still = abs(yaw) < MIN_SPEED && abs(pitch) < MIN_SPEED
            // Hardly anything is sent while nothing moves, so the stick and the gimbal's own modes work as ever.
            if (!still) {
                val sent = send(yaw, pitch)
                if (sent) moving = true
                if (tracing) Log.d(TRACE, "asked %.1f, %.1f%s".format(Locale.ROOT, yaw, pitch, if (sent) "" else ", not sent"))
                logTurn(yaw, pitch, sent)
            } else if (moving || SystemClock.uptimeMillis() - lastSent > KEEP_AWAKE_MS && handle.stickX == 0f && handle.stickY == 0f) {
                if (send(0f, 0f)) moving = false
            }
            if (follow.directions != saved) saveDirections()
        }
    }

    private val letGo = Runnable {
        if (_status.value == Status.OFF) return@Runnable
        handler.removeCallbacks(tick)
        handle.letGo().forEach(onEvent)
        link.stop()
        _status.value = Status.OFF
    }

    init {
        link.onReady = { address, name ->
            parser.reset()
            handle.reset()
            handleHeard = null
            // The gimbal says what it is in its own time: until then it is what it was, or its buttons would do nothing.
            type = if (address == prefs.getString("address", null)) prefs.getInt("type", -1) else -1
            moving = false
            if (address != prefs.getString("address", null)) {
                // Another gimbal may turn the other way.
                follow.directions = Directions()
                saved = follow.directions
                prefs.edit().clear().putString("address", address).putString("name", name).apply()
            }
            Log.i(TAG, "ready, type 0x%02X".format(type and 0xFF))
            _known.value = name
            _status.value = Status.CONNECTED
            handler.removeCallbacks(tick)
            handler.post(tick)
        }
        link.onLost = {
            handler.removeCallbacks(tick)
            handle.letGo().forEach(onEvent)
            follow.stop()
            feel(false)
            _status.value = Status.SEARCHING
        }
        link.onData = { data -> parser.feed(data).forEach(::received) }
    }

    private fun halt() {
        follow.stop()
        feel(false)
        if (link.ready) send(0f, 0f)
        moving = false
    }

    private fun send(yaw: Float, pitch: Float): Boolean {
        sequence = (sequence + 1) and 0xFFFF
        val sent = link.write(Duml.speed(yaw, pitch, COMMAND_SECONDS, sequence))
        if (sent) lastSent = SystemClock.uptimeMillis()
        return sent
    }

    private fun loadDirections() = Directions(
        prefs.getBoolean("panReversed", false), prefs.getBoolean("tiltReversed", false),
        prefs.getBoolean("panKnown", false), prefs.getBoolean("tiltKnown", false),
    )

    private fun saveDirections() {
        val d = follow.directions
        saved = d
        Log.i(TAG, "directions: $d")
        prefs.edit()
            .putBoolean("panReversed", d.panReversed).putBoolean("tiltReversed", d.tiltReversed)
            .putBoolean("panKnown", d.panKnown).putBoolean("tiltKnown", d.tiltKnown)
            .apply()
    }

    companion object {
        private const val TAG = "RawBoyGimbal"
        private const val TRACE = "RawBoyGimbalTrace"
        private const val TICK_MS = (GimbalFollow.TICK * 1000f).toLong()
        /** Longer than a few ticks: a lost command doesn't stop a turn, a hung app does. */
        private const val COMMAND_SECONDS = 0.2f
        /** The gimbal switches itself off after 3 min 10 s without a command, even while it holds a subject that sits still. */
        private const val KEEP_AWAKE_MS = 60_000L
        private const val TURN_LOG_MS = 1_000L
        private const val MIN_SPEED = 0.05f
        private val DEGREES = Math.toDegrees(1.0).toFloat()
        private const val LINGER_MS = 5_000L

        /** Before Android 12, finding a Bluetooth device takes location access. */
        val PERMISSIONS: List<String> =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                listOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
            } else {
                listOf(Manifest.permission.ACCESS_FINE_LOCATION)
            }
    }
}
