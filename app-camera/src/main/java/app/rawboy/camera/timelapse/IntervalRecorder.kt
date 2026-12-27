package app.rawboy.camera.timelapse

import android.app.Application
import android.content.Context
import android.os.BatteryManager
import android.os.ParcelFileDescriptor
import android.os.PowerManager
import android.os.SystemClock
import android.system.ErrnoException
import android.system.OsConstants
import android.util.Log
import android.view.accessibility.AccessibilityManager
import app.rawboy.camera.capture.ThermalLadder
import app.rawboy.raw.DngJxlNative
import kotlin.coroutines.cancellation.CancellationException
import kotlin.math.max
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException

/** What a series needs from the camera. */
class IntervalCamera(
    /** Writes a frame into the file; the exposure it was taken at. */
    val capture: suspend (File) -> ExposureRamp.Exposure,
    /** How far the scene meters from the camera's own aim now, EV; null while nothing is metered. */
    val offset: () -> Double?,
    val expose: (ExposureRamp.Exposure) -> Unit,
    /** The exposure held at the start and the lens's ranges. */
    val start: ExposureRamp.Exposure,
    val isoRange: ClosedRange<Double>,
    val secondsRange: ClosedRange<Double>,
)

/**
 * Shoots a timelapse series: a frame at every slot ([IntervalClock]), each written into the package on its own before the next one
 * is due, so whatever ends the series (space, heat, a call, a crash) costs no frame that was taken. Owned by the camera's view
 * model, which holds the exposure, white balance and focus for it and tells it when the camera goes away. Main thread. Port of
 * iOS `IntervalRecorder.swift`.
 */
class IntervalRecorder(private val app: Application, private val scope: CoroutineScope) {
    /** A series under way; times are [now]'s. */
    data class Run(
        val id: String,
        val planned: Int?,
        val step: Int,
        val format: IntervalFormat,
        val bytesPerFrame: Long,
        val start: Double,
        val nextAt: Double,
        val taken: Int = 0,
        val bytes: Long = 0,
    ) {
        val clipSeconds: Int get() = IntervalForecast.clipSeconds(taken)

        /** Seconds until the last planned frame; null until stopped. */
        fun left(now: Double): Int? = planned?.let { max(0, (start + it.toDouble() * step - now).roundToInt()) }

        /** 0..1 of the planned series. */
        val done: Float? get() = planned?.let { (taken.toFloat() / max(1, it)).coerceAtMost(1f) }
    }

    val store = storeOf(app)
    private val prefs = app.getSharedPreferences("interval", Context.MODE_PRIVATE)

    /** How long exports take here. */
    val pace = paceOf(app)

    private val _settings = MutableStateFlow(IntervalSettings.parse(prefs.getString(SETTINGS, null)))
    val settings = _settings.asStateFlow()
    private val _run = MutableStateFlow<Run?>(null)
    val run = _run.asStateFlow()
    private val _dark = MutableStateFlow(false)

    /** The screen has gone black to keep the phone cool; the series goes on. */
    val dark = _dark.asStateFlow()
    private val _free = MutableStateFlow<Long?>(null)

    /** Bytes free on the phone; null before the first reading. */
    val free = _free.asStateFlow()

    /** The note under the smooth exposure switch: what it will do. */
    val smoothHint = MutableStateFlow(false)
    val asksToStop = MutableStateFlow(false)

    /** The series is over and its manifest is on disk (null: not one frame was taken). */
    var onEnd: (TimelapseManifest?, IntervalEnd) -> Unit = { _, _ -> }

    /** The first frame is on disk: its develop, size and cover. */
    var onFirstFrame: (File, String) -> Unit = { _, _ -> }

    private var manifest: TimelapseManifest? = null
    private var job: Job? = null
    private var darkJob: Job? = null

    /** When the screen goes dark ([now]'s time). */
    var darkAt = 0.0
        private set

    /** Seconds the last frame took to be packed ([DngJxlNative.compress]). */
    private var packing = 0.0

    fun change(edit: (IntervalSettings) -> IntervalSettings) {
        val next = edit(_settings.value)
        if (next == _settings.value) return
        _settings.value = next
        prefs.edit().putString(SETTINGS, next.toJson().toString()).apply()
    }

    fun toggleSmooth() {
        change { it.copy(smooth = !it.smooth) }
        smoothHint.value = _settings.value.smooth
    }

    suspend fun refreshFree() {
        _free.value = withContext(Dispatchers.IO) { freeBytes() }
    }

    /** The space as it is right now, for the press of the shutter. */
    fun checkFree() {
        _free.value = freeBytes()
    }

    private fun freeBytes(): Long = app.noBackupFilesDir.usableSpace

    /** Begins a series; the camera holds its exposure, white balance and focus already. Throws when the package can't be made. */
    fun start(camera: IntervalCamera, smooth: Boolean) {
        if (_run.value != null) return
        val s = _settings.value
        val m = store.create(TimelapseManifest.Series(s.step, s.frames ?: 0, s.format, smooth))
        live = m.id
        manifest = m
        smoothHint.value = false
        val t0 = now()
        val first = Run(m.id, s.frames, s.step, s.format, s.bytesPerFrame(s.format), t0, t0)
        _run.value = first
        packing = 0.0
        keepLight()
        Log.i(TAG, "series ${m.id}: every ${s.step} s, ${s.frames ?: 0} frames, ${s.format.id}, smooth $smooth")
        job = scope.launch(Dispatchers.Main.immediate) { loop(first, camera, smooth) }
    }

    /** Ends the series now. A frame still being taken is let go; those on disk stay. */
    fun stop(end: IntervalEnd) {
        val run = _run.value ?: return
        val m = manifest ?: return
        change { it.copy(smooth = false) }
        _run.value = null
        manifest = null
        live = null
        darkJob?.cancel()
        darkJob = null
        _dark.value = false
        asksToStop.value = false
        Log.i(TAG, "series ${run.id} ended: ${end.id}, ${run.taken} frames, ${run.bytes} bytes")
        val ending = job
        job = null
        if (run.taken == 0) {
            store.delete(run.id)
            onEnd(null, end)
            ending?.cancel()
            return
        }
        val done = m.copy(
            state = TimelapseManifest.State.READY, frameCount = run.taken, bytes = run.bytes,
            series = m.series?.copy(ended = end),
        )
        // An unwritable manifest (no space at all) stays `recording`: the next start finds the frames (removeUnfinished).
        runCatching { store.save(done) }.onFailure { Log.w(TAG, "series manifest", it) }
        change { it.copy(frameBytes = it.frameBytes + (run.format to run.bytes / run.taken)) }
        onEnd(done, end)
        ending?.cancel()
    }

    /** What the first frame said about the series: its develop as shot and its size. */
    fun describe(id: String, edit: (TimelapseManifest) -> TimelapseManifest) {
        val m = manifest
        runCatching {
            if (m != null && m.id == id) {
                val next = edit(m)
                manifest = next
                store.save(next)
            } else {
                // The series was over before its first frame was developed.
                store.update(id, edit)
            }
        }.onFailure { Log.w(TAG, "series $id", it) }
    }

    private suspend fun loop(first: Run, camera: IntervalCamera, smooth: Boolean) {
        val me = kotlin.coroutines.coroutineContext
        val clock = IntervalClock(first.step.toDouble(), first.planned)
        val ramp = if (smooth) ExposureRamp(camera.start, camera.isoRange, camera.secondsRange, first.step.toDouble()) else null
        val folder = store.framesDir(first.id)
        var slot = -1
        var n = 0
        var failures = 0
        var nextGuard = first.start
        while (true) {
            slot = clock.next(slot, now() - first.start) ?: break
            val due = first.start + clock.time(slot)
            _run.value = _run.value?.copy(nextAt = due)
            // The room is looked at while waiting, never between a slot and its frame.
            if (now() >= nextGuard) {
                nextGuard = now() + GUARD_SECONDS
                refreshFree()
                me.ensureActive()
                refusal(app, (_free.value ?: Long.MAX_VALUE) - first.bytesPerFrame)?.let { return stop(it) }
            }
            val wait = due - now()
            if (wait > 0) delay((wait * 1000).toLong())
            me.ensureActive()
            val target = ramp?.targetEv ?: 0.0
            val file = File(folder, IntervalFrame.fileName(n, first.format))
            val part = File(folder, file.name + ".part")
            try {
                // Not broken off halfway: the camera has to get its picture back whatever happens to the series.
                val exposure = withContext(NonCancellable) { camera.capture(part) }
                me.ensureActive()
                val frame = IntervalFrame(
                    n, clock.time(slot),
                    ev = if (ramp == null) 0.0 else ExposureRamp.correctionEv(target, exposure, camera.start),
                )
                val bytes = withContext(Dispatchers.IO) { keep(part, file, frame, first, due) }
                me.ensureActive()
                n++
                failures = 0
                _run.value = _run.value?.let { it.copy(taken = n, bytes = it.bytes + bytes) }
                if (n == 1) onFirstFrame(file, first.id)
            } catch (e: CancellationException) {
                part.delete()
                throw e
            } catch (e: Exception) {
                part.delete()
                me.ensureActive()
                if (isFull(e)) return stop(IntervalEnd.SPACE)
                failures++
                Log.w(TAG, "series slot $slot", e)
                // One missed frame is not the end of a night; a camera that gave three no more is gone.
                if (failures >= 3) return stop(IntervalEnd.INTERRUPTED)
            }
            val offset = camera.offset()
            if (ramp != null && offset != null) {
                val before = ramp.targetEv
                val exposure = ramp.advance(offset)
                if (ramp.targetEv != before) camera.expose(exposure)
            }
        }
        stop(IntervalEnd.DONE)
    }

    /** Packs and names a frame just taken, and notes it; its bytes. IO thread. */
    private fun keep(part: File, file: File, frame: IntervalFrame, run: Run, due: Double): Long {
        // Android's own DNGs are uncompressed. Only while the next slot leaves the time: a bigger file beats a missing frame.
        if (run.format.isRaw && now() - due + packing * 1.2 < run.step) {
            val began = now()
            runCatching {
                ParcelFileDescriptor.open(part, ParcelFileDescriptor.MODE_READ_WRITE).use { DngJxlNative.compress(it.fd) }
            }.onFailure {
                if (isFull(it)) throw it
                Log.w(TAG, "series frame ${frame.n} stays unpacked", it)
            }
            packing = now() - began
        } else {
            // Tried again after a while: one slow moment shouldn't cost twice the room for the whole night.
            packing *= 0.8
        }
        val light = if (run.format.isRaw) null else SeriesLight.of(part)
        val bytes = part.length()
        if (bytes == 0L || !part.renameTo(file)) throw IOException("frame ${frame.n} could not be kept")
        store.log(frame.copy(light = light, bytes = bytes), run.id)
        return bytes
    }

    /** A touch, or the start: the screen is lit, and goes black again after [DARK_AFTER] seconds. */
    fun keepLight() {
        if (_run.value == null) return
        _dark.value = false
        darkAt = now() + DARK_AFTER
        darkJob?.cancel()
        darkJob = scope.launch(Dispatchers.Main.immediate) {
            while (true) {
                delay(DARK_AFTER * 1000L)
                // Not under TalkBack, which needs the controls, nor under the question.
                val reader = app.getSystemService(AccessibilityManager::class.java)?.isTouchExplorationEnabled == true
                if (!asksToStop.value && !reader) break
                darkAt = now() + DARK_AFTER
            }
            _dark.value = true
        }
    }

    companion object {
        private const val TAG = "RawBoyInterval"
        private const val SETTINGS = "settings"
        private const val GUARD_SECONDS = 5.0

        /** The black screen comes this many seconds after the start or the last touch. */
        const val DARK_AFTER = 10

        /** The series being shot now, which nothing else may touch ([TimelapseStore.removeUnfinished]). */
        @Volatile
        var live: String? = null
            private set

        fun storeOf(context: Context) = TimelapseStore(File(context.noBackupFilesDir, "timelapses"))

        fun paceOf(context: Context): SeriesPace {
            val prefs = context.getSharedPreferences("interval", Context.MODE_PRIVATE)
            return SeriesPace({ k -> if (prefs.contains(k)) prefs.getFloat(k, 0f) else null }, { k, v -> prefs.edit().putFloat(k, v).apply() })
        }

        /** Seconds since the phone started. */
        fun now(): Double = SystemClock.elapsedRealtime() / 1000.0

        /** Why no series can run with [freeBytes] left, on this phone as hot and as charged as it is; null: it can. */
        fun refusal(context: Context, freeBytes: Long): IntervalEnd? {
            if (freeBytes < TimelapseLimits.FREE_FLOOR) return IntervalEnd.SPACE
            val status = runCatching { context.getSystemService(PowerManager::class.java).currentThermalStatus }.getOrDefault(0)
            if (status >= ThermalLadder.STATUS_CRITICAL) return IntervalEnd.HEAT
            val battery = context.getSystemService(BatteryManager::class.java)
            val level = runCatching { battery.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) }.getOrDefault(-1)
            val charging = runCatching { battery.isCharging }.getOrDefault(false)
            return if (level in 1..ThermalLadder.MIN_BATTERY_PCT && !charging) IntervalEnd.BATTERY else null
        }

        /** No room left on the phone. */
        internal fun isFull(e: Throwable): Boolean = generateSequence(e) { it.cause }.take(5).any {
            (it as? ErrnoException)?.errno == OsConstants.ENOSPC || it.message?.contains("ENOSPC") == true
        }
    }
}
