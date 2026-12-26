package app.rawboy.camera

import android.app.ActivityManager
import android.app.Application
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.res.Configuration
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.os.Process
import android.provider.MediaStore
import android.system.Os
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import app.rawboy.auto.AutoAnalysis
import app.rawboy.camera.capture.DualPixelFrame
import app.rawboy.camera.edit.BakedEffect
import app.rawboy.camera.edit.CaptureRecipe
import app.rawboy.camera.edit.PhotoEditStore
import app.rawboy.camera.i18n.tr
import app.rawboy.camera.depth.AiDepth
import app.rawboy.camera.depth.DualPixelCalibrations
import app.rawboy.camera.debug.DebugProbe
import app.rawboy.camera.report.TuningData
import app.rawboy.camera.platform.CameraPlatform
import app.rawboy.camera.platform.PreviewLevel
import app.rawboy.auto.analysis.MeterArea
import app.rawboy.auto.analysis.SceneLight
import app.rawboy.develop.FilmLeaks
import app.rawboy.develop.Masks
import app.rawboy.export.DateStamp
import app.rawboy.export.DepthMap
import app.rawboy.export.DngDepth
import app.rawboy.export.ExportFormat
import app.rawboy.export.HeicSupport
import app.rawboy.export.ExportGpu
import app.rawboy.export.ExportSettings
import app.rawboy.export.Exporter
import app.rawboy.export.JpegEncoder
import app.rawboy.export.MediaStoreOutput
import app.rawboy.export.FilmFrameStyle
import app.rawboy.export.Pentax645Field
import app.rawboy.export.Pentax645Frame
import app.rawboy.export.Pentax645Info
import app.rawboy.export.PhotoFrame
import app.rawboy.export.PreviewOrientation
import app.rawboy.film.FilmData
import app.rawboy.film.FilmStocks
import app.rawboy.gl.ShaderParams
import app.rawboy.lens.LensTransform
import app.rawboy.lens.FrameAspect
import app.rawboy.lut.LutData
import app.rawboy.lut.LutLoader
import app.rawboy.raw.DngJxlNative
import app.rawboy.raw.RawImage
import app.rawboy.session.RenderContext
import app.rawboy.retouch.DualPixelDepth
import app.rawboy.retouch.DualPixelMetric
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.flow.updateAndGet
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.max
import kotlin.math.pow
import kotlin.math.roundToInt

/** A captured raw waiting to be developed, with the controls as they were at the shutter. */
internal data class Shot(
    val id: Long,
    val dng: Uri,
    val name: String,
    val temporary: File?,
    val settings: CameraSettings,
    /** The phone's platform profile the raw was captured with; the shot develops with it. */
    val platform: CameraPlatform,
    /** The viewfinder's scene key at the shutter, for calibrating [CameraSettings.previewScale]. */
    val viewfinderKey: Float?,
    /** Sensor ISO from the capture, in case the DNG lacks it. */
    val iso: Float,
    /** Sensor exposure time in nanoseconds from the capture result (0 = unknown, falls back to DNG EXIF). */
    val exposureNs: Long = 0L,
    /** Post-raw sensitivity boost multiplier from the capture result (1 = none), for scene recognition light level. */
    val postRawBoost: Float = 1f,
    /** The camera's face detection saw a face at the shutter (or can't tell): run skin detection. */
    val mayHaveFace: Boolean = true,
    /** Flash shot: the guide it was exposed with, for calibrating [CameraSettings.flashGuides]. */
    val flashGuide: Float? = null,
    /** The flash shot's lens reported a focus distance (which of the lens's guides [flashGuide] is). */
    val flashDistanceKnown: Boolean = true,
    /** Where the photo is metered, in the photo's own (level) orientation. */
    val meter: MeterArea = CameraViewModel.METER_CENTRE,
    /** A merged burst: frames the raw is worth ([app.rawboy.camera.capture.Still.effectiveFrames]); 1 = one frame. */
    val effectiveFrames: Float = 1f,
    /** Extra linear highlight headroom (EV) written into DNG BaselineExposure by a highlight-bracketed burst; 0 = native. */
    val highlightHeadroomEv: Float = 0f,
    /** Whether the lens captured this raw in its maximum-resolution sensor mode, for per-mode calibration. */
    val hiRes: Boolean = false,
    /** AE compensation (EV) the raw was shot with, from Brightness (CameraController.setExposureBias). */
    val compensationEv: Float = 0f,
    /** Debug note on whether the burst merge ran, saved in the JPEG's ImageDescription (and the DNG's). */
    val description: String = "",
    /** Capture timestamp (ms since epoch), used when [PhotoFrame.DATE_STAMP] is selected. */
    val timeMs: Long = System.currentTimeMillis(),
    /** 1-based daily frame counter, used when [PhotoFrame.PENTAX_645] is selected. */
    val frameNumber: Int = 0,
    /** The camera that shot it (the stand-alone or physical camera's id), for per-camera sensor numbers; null if unknown. */
    val cameraId: String? = null,
    /** Hardware depth map captured alongside the raw, if available. */
    val hardwareDepth: DepthMap? = null,
    /** The sensor's dual-pixel frame captured alongside the raw ([app.rawboy.camera.DepthSource.DUAL_PIXEL]), if any. */
    val dualPixel: DualPixelFrame? = null,
    /** The lens's focus distance at the shutter in dioptres (`LENS_FOCUS_DISTANCE`), for millimetre depth; null if unknown. */
    val focusDiopters: Float? = null,
    /** The DNG is still marked IS_PENDING in MediaStore until preview embedding finishes (or fails). */
    val dngPending: Boolean = false,
    /** Tiny viewfinder thumbnail used to update [_lastShot] immediately in Pure RAW mode without decoding the DNG. */
    val pureRawThumbnail: Bitmap? = null,
    /** Auto-develop exposure (EV) held while AE/WB lock is active; null when unlocked (normal auto metering). */
    val lockedExposureEv: Float? = null,
    /** White balance held by hand or locked at the shutter (the develop's white in place of the as-shot one); null = auto. */
    val manualWhite: app.rawboy.camera.capture.ManualWhite? = null,
    /** Per-lens digital zoom factor at the shutter (>= 1): crops the developed JPEG/preview while keeping DNG full-sensor. */
    val digitalZoom: Float = 1f,
)

/** A finished shot and the sequence number assigned at its shutter, so lock screen launches hide earlier ones. */
internal class SavedShot(val id: Long, val shot: LastShot, val dngUri: Uri? = null)

internal sealed interface Calibration {
    class PreviewScale(val lensKey: String, val scale: Float) : Calibration
    class FlashGuide(val key: String, val guide: Float) : Calibration
}

/**
 * Application-scoped queue that develops captured raws into JPEGs, in two overlapping stages: the CPU decode and
 * analysis of a shot ([prepare], on `RawBoy-decode`) runs while the shot before it is developed on the GPU and
 * encoded ([finish], on `RawBoy-develop`). At most two shots are open at once; the lossy JPEG XL DNG re-save has a
 * queue of its own ([compressExecutor]) so it never holds up the next JPEG.
 *
 * Kept outside [CameraViewModel] (with [SaveService] holding the process and CPU awake while [pending] > 0) so locking
 * the phone immediately after shooting — which finishes the lock screen camera and clears its ViewModel — never
 * cancels a capture or develop still in progress.
 */
internal object ShotSaver {
    private const val TAG = "RawBoyCamera"

    /** Flash raws are aimed this far under the auto develop's target (it lifts them back; see [calibrateFlash]). */
    private const val FLASH_LIFT_EV = 0.5f
    private const val MIN_FLASH_GUIDE = 1e-2f
    private const val MAX_FLASH_GUIDE = 1e4f

    /** In-camera portrait bokeh blur strength (`0..1` of [Masks.MAX_LENS_BLUR]) applied from the depth map. */
    private const val PORTRAIT_BLUR = 0.20f

    /** In-camera portrait blur edge softness (`0..1`, the slider's 50): how gradually the blur starts at a subject's edge. */
    private const val PORTRAIT_EDGE = 0.5f
    private const val PORTRAIT_BOKEH_SOURCE_DIMENSION = 1536

    /** Nice value of the decode and develop threads: normal priority so OpenMP / GPU develop keeps the big cores. */
    private const val DEVELOP_THREAD_PRIORITY = 0

    /** A develop slower than this logs the memory state (normal is ~1 s). */
    private const val SLOW_DEVELOP_MS = 8_000L

    /**
     * The lossy JPEG XL DNG re-save runs in the background (little cores): the JPEGs come first, and the kept DNG is
     * already complete (uncompressed) until it is replaced.
     */
    private const val COMPRESS_THREAD_PRIORITY = Process.THREAD_PRIORITY_BACKGROUND

    /** Main-thread scope that outlives individual camera activities, for in-flight captures. */
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private val nextId = AtomicLong(0)
    val latestId: Long get() = nextId.get()

    /** Shots being captured or developed ("Saving N…"). */
    private val _pending = MutableStateFlow(0)
    val pending = _pending.asStateFlow()

    private val _lastShot = MutableStateFlow<SavedShot?>(null)
    val lastShot = _lastShot.asStateFlow()

    private val _calibrations = MutableSharedFlow<Calibration>(extraBufferCapacity = 8)
    val calibrations = _calibrations.asSharedFlow()

    private val _errors = MutableSharedFlow<String>(extraBufferCapacity = 4)
    val errors = _errors.asSharedFlow()

    private val activeViews = AtomicInteger(0)

    /**
     * Loaded LUTs and film stocks, kept while memory allows (swiping through looks would re-parse them under a cap
     * smaller than the bundle); cleared on memory trim.
     */
    private val luts = HashMap<String, LutData>()
    private val films = HashMap<String, FilmData>()
    private val lutLock = Mutex()

    private val shots = Channel<Pair<Application, Shot>>(Channel.UNLIMITED)

    /**
     * Decoded shots handed from [prepare] to [finish]. Rendezvous: a decoded shot waits here (open) until the develop
     * stage takes it, and the decode stage starts no other shot meanwhile, so at most two shots are open at once.
     */
    private val prepared = Channel<Prepared>(Channel.RENDEZVOUS)

    /** Shots handed to (or being handed to) the develop stage and not finished yet. */
    private val inDevelop = MutableStateFlow(0)

    /** Bursts being captured and merged ([beginMerge]): the decode stage doesn't start a second open shot meanwhile. */
    private val merges = MutableStateFlow(0)

    private fun stageThread(name: String, priority: Int) = Executors.newSingleThreadExecutor { r ->
        Thread({
            Process.setThreadPriority(priority)
            r.run()
        }, name)
    }

    /**
     * Shots decode on one thread and develop on another (it keeps the export GL context between shots). (Not
     * THREAD_PRIORITY_BACKGROUND: that moves a thread to the little cores.) Threads they start for decoding (LibRaw's
     * OpenMP, parallel rows) inherit the priority.
     */
    private val decodeDispatcher = stageThread("RawBoy-decode", DEVELOP_THREAD_PRIORITY).asCoroutineDispatcher()
    private val developExecutor = stageThread("RawBoy-develop", DEVELOP_THREAD_PRIORITY)
    private val developDispatcher = developExecutor.asCoroutineDispatcher()
    private val compressExecutor = stageThread("RawBoy-dng", COMPRESS_THREAD_PRIORITY)

    /**
     * Used only on the develop thread, at the GPU priority the platform asks for
     * ([app.rawboy.camera.platform.StillProfile.lowPriorityDevelop], normal while the viewfinder is from RAW); each
     * makes its context on first use, so one of them usually stays empty.
     */
    private val exportGpuLow = ExportGpu(lowPriority = true)
    private val exportGpuNormal = ExportGpu(lowPriority = false)

    /**
     * Normal priority while the viewfinder is built from RAW: its per-frame raw upload kept the GPU busy enough that
     * low-priority develops starved (Pixel 9 Pro, 2026-11-22: 55 s and 198 s against 4-6 s), as on a hot Adreno
     * (the Qualcomm layer's note).
     */
    private fun exportGpu(shot: Shot): ExportGpu {
        val rawViewfinder = shot.settings.rawViewfinder && shot.platform.preview.rawViewfinder
        return if (shot.platform.still.lowPriorityDevelop && !rawViewfinder) exportGpuLow else exportGpuNormal
    }

    /** A shot decoded and analysed by [prepare], ready for [finish]; owns [image] until [finish] closes it. */
    private class Prepared(
        val app: Application,
        val shot: Shot,
        val image: RawImage,
        val shader: ShaderParams,
        val export: ExportSettings,
        val rawKey: Float,
        val autoEv: Float,
        val started: Long,
        /** How it was shot, for the gallery's editor: of the raw, or of the finished JPEG when that is all that is kept. */
        val recipe: CaptureRecipe,
    ) {
        /** The developed photo reached the gallery: a later failure doesn't need the raw rescued. */
        @Volatile var photoSaved = false
    }

    init {
        val queue = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        // Decode stage: one shot at a time (each needs a full-resolution decode).
        queue.launch {
            for ((app, shot) in shots) {
                val p = try {
                    // Street mode burst pacing: pause heavy CPU decode briefly while the user is actively shooting,
                    // resuming immediately once they pause or lock the phone.
                    awaitStreetPacing()
                    awaitThermalHold()
                    // A second open shot only when there's memory for it: not while a burst merges, nor when the
                    // system is low on memory. Otherwise wait for the shot in develop, as when shots never overlapped.
                    if (inDevelop.value > 0) {
                        if (merges.value > 0) merges.first { it == 0 }
                        if (lowOnMemory(app)) {
                            Log.d(TAG, "${shot.name}: memory tight (${memoryNote(app)}), decoding after the develop")
                            inDevelop.first { it == 0 }
                        }
                    }
                    withContext(decodeDispatcher) { prepare(app, shot) }
                } catch (e: Throwable) {
                    if (shot.dngPending) withContext(Dispatchers.IO) { publishDng(app, shot.dng) }
                    failed(app, shot, e, rescue = true)
                    shotDone(shot)
                    continue
                }
                inDevelop.update { it + 1 }
                prepared.send(p)
            }
        }
        // Develop stage: GPU develop + JPEG, then the shot's bookkeeping.
        queue.launch {
            for (p in prepared) {
                try {
                    finish(p)
                } catch (e: Throwable) {
                    if (p.shot.dngPending) withContext(Dispatchers.IO) { publishDng(p.app, p.shot.dng) }
                    failed(p.app, p.shot, e, rescue = !p.photoSaved)
                } finally {
                    runCatching { p.image.close() }
                    inDevelop.update { it - 1 }
                    shotDone(p.shot)
                }
            }
        }
    }

    /** Free memory under which a second open shot (another full-resolution decode) isn't started: it would swap. */
    private const val TIGHT_AVAIL_BYTES = 2_500L * 1024 * 1024

    /** After the system asked apps to trim (running low or worse), shots stay one at a time for this long. */
    private const val TRIM_MEMORY_HOLD_MS = 60_000L

    @Volatile private var trimmedUntil = 0L
    private var trimRegistered = false

    /** Listens for the system's low-memory signals: drops the GPU when idle, and serialises shots for a while. */
    private fun registerTrim(app: Application) {
        if (trimRegistered) return
        trimRegistered = true
        app.registerComponentCallbacks(object : ComponentCallbacks2 {
            override fun onTrimMemory(level: Int) {
                if (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW) {
                    trimmedUntil = System.currentTimeMillis() + TRIM_MEMORY_HOLD_MS
                    Log.d(TAG, "onTrimMemory $level (${memoryNote(app)})")
                    if (_pending.value == 0) {
                        releaseGpuIfIdle()
                        scope.launch { lutLock.withLock { luts.clear(); films.clear() } }
                        scope.launch(decodeDispatcher) { if (_pending.value == 0) AiDepth.release() }
                    }
                }
            }

            override fun onConfigurationChanged(newConfig: Configuration) {}

            @Deprecated("Replaced by onTrimMemory")
            override fun onLowMemory() {
                trimmedUntil = System.currentTimeMillis() + TRIM_MEMORY_HOLD_MS
                if (_pending.value == 0) {
                    releaseGpuIfIdle()
                    scope.launch { lutLock.withLock { luts.clear(); films.clear() } }
                    scope.launch(decodeDispatcher) { if (_pending.value == 0) AiDepth.release() }
                }
            }
        })
    }

    private fun memoryInfo(app: Context): ActivityManager.MemoryInfo? = runCatching {
        ActivityManager.MemoryInfo().also { app.getSystemService(ActivityManager::class.java).getMemoryInfo(it) }
    }.getOrNull()

    /**
     * Memory is short enough that a second full-resolution shot open at once would likely swap (a save once spent
     * 62-70 s in the GPU develop, normally ~1.1 s, with ~2 GB of 16 GB free): the system says low, free memory is
     * under [TIGHT_AVAIL_BYTES], or it recently asked apps to trim.
     */
    private fun lowOnMemory(app: Context): Boolean {
        if (System.currentTimeMillis() < trimmedUntil) return true
        val info = memoryInfo(app) ?: return false
        return info.lowMemory || info.availMem < TIGHT_AVAIL_BYTES
    }

    /** One-line memory state for the logs, to correlate slow saves with memory pressure. */
    private fun memoryNote(app: Context): String {
        val i = memoryInfo(app) ?: return "memory unknown"
        val mb = 1024 * 1024
        return "avail ${i.availMem / mb} of ${i.totalMem / mb} MB, low=${i.lowMemory} (threshold ${i.threshold / mb} MB), " +
            "native heap ${android.os.Debug.getNativeHeapAllocatedSize() / mb} MB"
    }

    /**
     * A shot's develop failed. With RAW off its raw exists only as [Shot.temporary], which [shotDone] deletes: when
     * [rescue], it is first kept and saved to the gallery as it is ([UnsavedShots]), so the shot is never lost.
     */
    private suspend fun failed(app: Context, shot: Shot, e: Throwable, rescue: Boolean) {
        Log.w(TAG, "develop ${shot.name}", e)
        val reason = if (e is OutOfMemoryError) tr("not enough memory") else e.message ?: e.javaClass.simpleName
        val temporary = shot.temporary
        val rescued = if (rescue && temporary != null) {
            withContext(Dispatchers.IO + NonCancellable) {
                runCatching { UnsavedShots.rescue(app, temporary, shot.name) }
                    .onFailure { Log.w(TAG, "rescue ${shot.name}", it) }
                    .getOrNull()
            }
        } else null
        _errors.tryEmit(
            when (rescued) {
                true -> if (temporary?.extension == "jpg") {
                    tr("Could not develop %s: %s. The phone's JPEG is saved.", shot.name, reason)
                } else {
                    tr("Could not develop %s: %s. Its raw is saved in RAW.", shot.name, reason)
                }
                false -> tr("Could not save %s: %s. It is kept: tap Retry.", shot.name, reason)
                null -> "Could not save ${shot.name}: $reason"
            },
        )
    }

    /** A shot has left the queue (saved or failed): its temporary raw goes, and the GPU is released when all are done. */
    private fun shotDone(shot: Shot) {
        shot.temporary?.delete()
        val left = _pending.updateAndGet { (it - 1).coerceAtLeast(0) }
        if (left == 0 && activeViews.get() == 0) releaseGpuIfIdle()
    }

    /** A burst capture started: until [endMerge], a second shot isn't decoded while one develops (memory). */
    fun beginMerge() {
        merges.update { it + 1 }
    }

    fun endMerge() {
        merges.update { (it - 1).coerceAtLeast(0) }
    }

    private const val STREET_PACE_MS = 900L
    private val streetHoldUntil = AtomicLong(0L)

    /** Defers heavy CPU decode briefly while the user is actively firing Street shots so viewfinder & shutter stay smooth. */
    fun noteStreetCapture() {
        streetHoldUntil.set(android.os.SystemClock.uptimeMillis() + STREET_PACE_MS)
    }

    /** Clears Street shoot pacing (e.g. camera paused / screen locked) so queued shots develop at full speed right away. */
    fun flushStreetPacing() {
        streetHoldUntil.set(0L)
    }

    /**
     * The phone is too hot ([app.rawboy.camera.capture.ThermalActions.pauseDevelop]): while the camera is on screen,
     * queued shots wait as DNGs instead of being decoded and developed. A shot already decoded still finishes.
     */
    private val thermalHold = MutableStateFlow(false)

    /** Sets the heat hold (main thread). Lifting it with shots waiting renews [SaveService] while the app is in front. */
    fun setThermalHold(app: Context, on: Boolean) {
        if (thermalHold.value == on) return
        thermalHold.value = on
        Log.i(TAG, "thermal hold ${if (on) "on" else "off"}, ${_pending.value} pending")
        // The short service may have timed out while shots waited: started again, the develop keeps its process.
        if (!on && _pending.value > 0) SaveService.start(app)
    }

    private suspend fun awaitThermalHold() {
        while (thermalHold.value && onScreen) {
            kotlinx.coroutines.withTimeoutOrNull(THERMAL_HOLD_CHECK_MS) { thermalHold.first { !it } }
        }
    }

    private const val THERMAL_HOLD_CHECK_MS = 1_000L

    private suspend fun awaitStreetPacing() {
        while (true) {
            val left = streetHoldUntil.get() - android.os.SystemClock.uptimeMillis()
            if (left <= 0L || activeViews.get() <= 0) return
            kotlinx.coroutines.delay(left.coerceAtMost(150L))
        }
    }

    fun attachView() {
        activeViews.incrementAndGet()
    }

    /** The camera is on screen (resumed): background work such as the DNG re-save keeps to the little cores. */
    @Volatile
    var onScreen = false

    fun detachView() {
        if (activeViews.decrementAndGet() <= 0 && _pending.value == 0) releaseGpuIfIdle()
    }

    /** Marks a shot started at the shutter (while the activity is in front, so [SaveService] can start) and returns its id. */
    fun beginCapture(app: Context): Long {
        val id = nextId.incrementAndGet()
        _pending.update { it + 1 }
        SaveService.start(app)
        return id
    }

    /** Balances [beginCapture] when a capture fails before queuing a [Shot]. */
    fun cancelCapture() {
        val left = _pending.updateAndGet { (it - 1).coerceAtLeast(0) }
        if (left == 0 && activeViews.get() == 0) releaseGpuIfIdle()
    }

    fun enqueue(app: Application, shot: Shot) {
        registerTrim(app)
        if (shot.settings.pureRaw) {
            // Pure RAW: no standalone JPEG and no embedded preview -> skip analysis and GPU develop.
            if (shot.temporary == null) scope.launch { remember(app, shot.name, undevelopedRecipe(shot)) }
            shot.pureRawThumbnail?.let { _lastShot.value = SavedShot(shot.id, LastShot(shot.dng, it)) }
            if (shot.settings.saveDepth) {
                val hardware = shot.hardwareDepth
                if (hardware != null) {
                    val focused = (shot.meter as? MeterArea.Spot)?.let { hardware.withFocus(hardware.sampleUv(it.x, it.y)) } ?: hardware
                    compressExecutor.execute {
                        try {
                            writeDepthToDng(app, shot.dng, focused)
                            if (shot.settings.lossyDng && shot.temporary == null) {
                                finishDng(app, shot, lossyJxl = true, previewJpeg = null)
                            }
                        } finally {
                            shotDone(shot)
                        }
                    }
                } else {
                    scope.launch(decodeDispatcher) {
                        try {
                            val depth = RawImage.open(
                                app, shot.dng, decodeExtraBlack(shot), decodeBlackFix(shot),
                            ).use { img ->
                                val base = img.createPreview(512)
                                depthOf(app, shot, base, img.width, img.height)
                            }
                            if (depth != null) writeDepthToDng(app, shot.dng, depth)
                        } catch (t: Throwable) {
                            Log.w(TAG, "${shot.name}: pure RAW depth failed", t)
                        } finally {
                            if (shot.settings.lossyDng && shot.temporary == null) {
                                compressExecutor.execute {
                                    try {
                                        finishDng(app, shot, lossyJxl = true, previewJpeg = null)
                                    } finally {
                                        shotDone(shot)
                                    }
                                }
                            } else {
                                shotDone(shot)
                            }
                        }
                    }
                }
            } else if (shot.settings.lossyDng && shot.temporary == null) {
                compressExecutor.execute {
                    try {
                        finishDng(app, shot, lossyJxl = true, previewJpeg = null)
                    } finally {
                        shotDone(shot)
                    }
                }
            } else {
                Log.d(TAG, "${shot.name}: pure RAW saved (no develop)")
                shotDone(shot)
            }
            return
        }
        shots.trySend(app to shot)
    }

    suspend fun loadLut(app: Context, id: String): LutData = lutLock.withLock {
        luts[id] ?: withContext(Dispatchers.IO) { LutLoader.load(app, id) }.also { luts[id] = it }
    }

    /** A film stock's two LUTs, loaded once (shares the LUT lock: loads are large and synchronized anyway). */
    suspend fun loadFilm(app: Context, id: String): FilmData = lutLock.withLock {
        films[id] ?: withContext(Dispatchers.IO) {
            val stock = FilmStocks.byId(app, id) ?: throw IllegalArgumentException("Unknown film stock $id")
            FilmStocks.load(app, stock)
        }.also { films[id] = it }
    }

    private fun releaseGpuIfIdle() {
        // The export GL context belongs to the develop thread: release it there once all queued work has drained.
        developExecutor.execute {
            if (_pending.value == 0 && activeViews.get() <= 0) {
                exportGpuLow.close()
                exportGpuNormal.close()
            }
        }
    }

    /**
     * Decode stage: raw -> auto analysis -> the shot's develop (auto develop + look), as RawBoy Auto develops a photo.
     * On the decode thread. The returned [Prepared] owns the open image.
     */
    /**
     * The shot's depth map for Settings › Save depth map: the camera's own depth frame ([DepthSource.SENSOR]), depth from
     * the dual-pixel frame ([DepthSource.DUAL_PIXEL]), or the AI estimate from the photo ([DepthSource.AI], and whenever
     * the chosen stream brought no frame). Focused where the shot was metered (a tap), else where the source puts it
     * (the middle; the dual-pixel focus plane; the person the AI found). [width]/[height]: the decoded photo, upright.
     */
    private fun depthOf(
        app: Application,
        shot: Shot,
        base: app.rawboy.gl.PreviewImage,
        width: Int,
        height: Int,
        personMask: FloatArray? = null,
    ): DepthMap? {
        val start = System.nanoTime()
        var source = "AI"
        val map = shot.hardwareDepth?.also { source = "sensor" } ?: shot.dualPixel?.let { f ->
            DebugProbe.dumpDualPixel(app, shot.name, f)
            val sensorAspect = if (f.exifOrientation in 5..8) height.toFloat() / width else width.toFloat() / height
            val m = DualPixelDepth.measure(f.bytes, f.width, f.height, f.rowStride, f.format) ?: return@let null
            // A calibrated lens: distances in millimetres, the AI estimate's shape at the dual pixel's scale.
            val calibration = shot.cameraId?.let { DualPixelCalibrations.get(app, it) }
            val focus = shot.focusDiopters
            val metric = if (calibration != null && focus != null && focus > 0f) {
                AiDepth.estimate(app, base, personMask)?.let { ai -> DualPixelMetric.millimetres(m, ai, calibration, focus, f.exifOrientation) }
            } else {
                null
            }
            source = if (metric != null) "dual pixel + AI, mm (focus ${"%.2f".format(focus)} D)" else "dual pixel"
            metric ?: DualPixelDepth.toMap(m, sensorAspect, f.exifOrientation)
        } ?: AiDepth.estimate(app, base, personMask) ?: return null
        Log.d(TAG, "${shot.name}: depth from $source ${map.width}x${map.height} in ${(System.nanoTime() - start) / 1_000_000} ms")
        val tap = (shot.meter as? MeterArea.Spot)?.let { map.sampleUv(it.x, it.y) }
        return if (tap == null) map else map.withFocus(tap)
    }

    private fun decodeExtraBlack(shot: Shot): Float =
        if (shot.highlightHeadroomEv > 0f) {
            shot.platform.still.extraBlack / Math.pow(2.0, shot.highlightHeadroomEv.toDouble()).toFloat()
        } else {
            shot.platform.still.extraBlack
        }

    /**
     * Highlight-extended 16-bit DNGs already carry an exact integer 256-DN black pedestal, so native-range
     * [BlackFix] offsets/pedestals do not apply.
     */
    private fun decodeBlackFix(shot: Shot): app.rawboy.raw.BlackFix =
        if (shot.highlightHeadroomEv > 0f) app.rawboy.raw.BlackFix(clipPlateau = shot.platform.still.clipPlateau)
        else ShotDevelop.blackFix(shot.platform.still, shot.cameraId, shot.iso, merged = shot.effectiveFrames > 1f)

    private suspend fun prepare(app: Application, shot: Shot): Prepared {
        val s = shot.settings
        val started = System.nanoTime()
        val decodeStart = System.nanoTime()
        Log.d(TAG, "${shot.name}: decode starts, ${memoryNote(app)}")
        // The ISP's black beyond the DNG's, so the photo's shadows match the viewfinder (StillProfile.extraBlack), and how
        // the DNG's own black is taken off (StillProfile.exactBlack, blackPedestal, blackOffsets).
        val img = RawImage.open(app, shot.dng, decodeExtraBlack(shot), decodeBlackFix(shot))
        try {
            val decodeMs = ms(decodeStart)
            val analysisStart = System.nanoTime()
            val noiseScale = ShotDevelop.noiseIsoScale(shot.platform.noise, s.front, shot.effectiveFrames)
            // The phone's auto exposure already metered the raw (Camera2 AE on the same box, its post-raw boost in
            // the DNG's BaselineExposure): keep it, but lift it where the AE protected a highlight and took the
            // scene down (AutoTone.PHONE_KEY). Re-metering it to Auto's camera-raw target pulled ordinary rooms 1-2 EV
            // darker than the phone's camera. Flash shots are exposed manually (AE off), so they are metered here,
            // which also calibrates the flash guide.
            val a = AutoAnalysis.analyze(
                app, img, shot.name, noiseScale, shot.iso, detectSkin = shot.mayHaveFace, meter = shot.meter,
                phoneAe = shot.flashGuide == null, captureEv = shot.compensationEv, splitLuma = false,
                includePerson = s.saveDepth,
            )
            val analysisMs = ms(analysisStart)
            val rawNote = "lens ${s.lensKey(shot.hiRes)} key ${a.stats.key} iso ${shot.iso} frames ${shot.effectiveFrames} " +
                "make ${img.make} exposure ${a.autoBase.exposure}"
            DebugProbe.dump(app, "${shot.id}-raw", a.base, rawNote)
            TuningData.saveRaw(app, shot.id, a.base, rawNote)
            val exposureSeconds = if (shot.exposureNs > 0L) shot.exposureNs / 1e9f
            else img.shotInfo.exposureTime.takeIf { it.isFinite() && it > 0.0 }?.toFloat() ?: 0f
            val sceneLight = SceneLight(exposureSeconds, shot.postRawBoost, shot.compensationEv)
            // A lens without RAW: the phone's JPEG, already exposed and cleaned by the phone (ShotDevelop.lookedDisplaySource).
            val displaySource = img.displayReferred
            val autoBase = if (displaySource) a.autoBase
            else ShotDevelop.withWhite(
                ShotDevelop.autoBase(a.autoBase, a.stats, sceneLight, shot.flashGuide != null, shot.lockedExposureEv),
                shot.manualWhite,
            )
            val looked = if (displaySource) ShotDevelop.lookedDisplaySource(s, autoBase, a.stats.hasFace, shot.platform, shot.compensationEv)
            else ShotDevelop.looked(s, autoBase, a.stats.hasFace, shot.platform)
            val noise = img.measureNoise()
            val floors = ShotDevelop.floors(a.stats, noiseScale, noise)
            // The JPEG's crop: the digital zoom's centre crop, then the chosen frame shape inside it (the DNG stays whole).
            val crop = FrameAspect.cropEdges(s.frameAspect, img.width, img.height, shot.digitalZoom)
            val cropped = crop.left > 0f || crop.top > 0f || crop.right < 1f || crop.bottom < 1f
            val aspect = a.base.width.toFloat() / a.base.height.coerceAtLeast(1) *
                (crop.right - crop.left) / (crop.bottom - crop.top).coerceAtLeast(1e-3f)
            val filmLeaks = if (s.randomLightLeak && CameraSettingsStore.nextLightLeak(app, s.randomLightLeakRate)) {
                // Drawn for the cropped picture's shape, then laid into the crop, so edge leaks stay on its edges.
                val leak = FilmLeaks.randomForCamera(aspect = aspect, seed = FilmLeaks.newSeed(), shortSideSprockets = s.shortSideSprockets)
                listOf(FilmLeaks.fitToCrop(leak, crop.left, crop.top, crop.right, crop.bottom))
            } else {
                emptyList()
            }
            val baseParams = (if (displaySource) looked else ShotDevelop.floored(looked, floors)).copy(filmLeaks = filmLeaks)
            val params = if (cropped) {
                baseParams.copy(cropLeft = crop.left, cropTop = crop.top, cropRight = crop.right, cropBottom = crop.bottom)
            } else {
                baseParams
            }
            Log.d(TAG, "${shot.name}: noise ISO ${a.stats.iso} x $noiseScale (frames ${shot.effectiveFrames}), measured luma " +
                "${noise.luma} chroma ${noise.chroma}${if (noise.measured) "" else " (unmeasured)"} -> denoise ${params.denoise}, colour " +
                "${params.colorDenoise}, sharpening ${params.sharpening}; key ${a.stats.key}, exposure ${params.exposure}")
            val lut = params.lut?.let { loadLut(app, it) }
            val film = params.film?.let { loadFilm(app, it) }
            val depthMap = if (s.saveDepth) {
                depthOf(app, shot, a.base, img.width, img.height, a.skin?.person)?.also { if (s.keepDng) writeDepthToDng(app, shot.dng, it) }
            } else {
                null
            }
            val portraitActive = s.saveDepth && s.depthPortrait && depthMap != null
            val bokehSource = if (portraitActive) {
                img.createPreview(PORTRAIT_BOKEH_SOURCE_DIMENSION)
            } else {
                null
            }
            val depthBlurPx = if (portraitActive) {
                PORTRAIT_BLUR * Masks.MAX_LENS_BLUR * max(img.width, img.height)
            } else {
                0f
            }
            val shader = ShaderParams.from(
                params, a.defaults, lut, LensTransform(img.lens, params), a.base, a.bloom, a.skin,
                CameraViewModel.grainSizeScale(s), CameraViewModel.grainStrength(s), film = film,
                bokehSource = bokehSource, depthMap = depthMap, depthBlurPx = depthBlurPx,
                depthFocus = depthMap?.focusDepth ?: 0.2f, depthFalloff = 0.5f, depthEdge = PORTRAIT_EDGE,
            )
            val export = ExportSettings(
                // HEIC only with a hardware encoder (a setting restored on another phone falls back to JPEG).
                format = if (s.saveHeic && HeicSupport.available) ExportFormat.HEIC else ExportFormat.JPEG,
                jpegQuality = s.jpegQuality,
                jpegEncoder = JpegEncoder.JPEGLI,
                maxLongSide = s.maxLongSide,
                downscaleSharpen = CameraSettings.SMALL_SHARPEN,
                hdrGainMap = s.hdrGainMap,
                description = shot.description,
                dateStamp = if (s.photoFrame == PhotoFrame.DATE_STAMP) DateStamp.format(shot.timeMs, s.dateStampFormat) else "",
                dateStampStyle = s.dateStampStyle,
                pentax645 = if (s.photoFrame == PhotoFrame.PENTAX_645 || s.photoFrame == PhotoFrame.CONTAX_645) {
                    val info = img.shotInfo
                    val fields = s.pentax645Fields
                    val focalMm = info.focalLength35mm.takeIf { it.isFinite() && it > 0 } ?: info.focalLength
                    val isoVal = info.iso.takeIf { it.isFinite() && it > 0 } ?: shot.iso.toDouble()
                    val mode = when {
                        s.monoMode -> "BW"
                        s.filmMode -> "FILM"
                        else -> "LOOK"
                    }
                    Pentax645Info(
                        frameNumber = if (Pentax645Field.FRAME_NUMBER in fields) shot.frameNumber else null,
                        mode = if (Pentax645Field.MODE in fields) mode else null,
                        exposureTime = if (Pentax645Field.SHUTTER in fields) info.exposureTime else null,
                        fNumber = if (Pentax645Field.APERTURE in fields) info.fNumber else null,
                        compensationEv = if (Pentax645Field.EXPOSURE_COMP in fields) s.exposureEv else null,
                        spotMetered = if (Pentax645Field.METERING in fields) shot.meter is MeterArea.Spot else null,
                        focalLengthMm = if (Pentax645Field.FOCAL_LENGTH in fields) focalMm else null,
                        iso = if (Pentax645Field.ISO in fields) isoVal else null,
                        date = if (Pentax645Field.DATE in fields) Pentax645Frame.formatDate(shot.timeMs, s.dateStampFormat) else null,
                        time = if (Pentax645Field.TIME in fields) Pentax645Frame.formatTime(shot.timeMs, s.timeStampFormat) else null,
                        flipped = s.pentax645Flip,
                        fieldOrder = s.pentax645Order.map { it.key },
                        color = s.frameColor,
                        autoColor = s.frameColorAuto,
                        matchColor = s.frameColorMatch,
                        style = if (s.photoFrame == PhotoFrame.CONTAX_645) FilmFrameStyle.CONTAX_645 else FilmFrameStyle.PENTAX_645,
                    )
                } else {
                    null
                },
                monochromeImprint = s.monoMode,
            )
            Log.d(TAG, "${shot.name}: decode $decodeMs ms, analysis $analysisMs ms")
            val pick = CaptureRecipe.Pick.of(s)
            val recipe = if (s.keepDng && shot.temporary == null && !displaySource) {
                val shotParams = if (!portraitActive) params else params.copy(
                    depthBlur = PORTRAIT_BLUR * 100f, depthFalloff = 50f, depthEdge = PORTRAIT_EDGE * 100f,
                    depthFocus = ((depthMap?.focusDepth ?: 0.2f) * 100f).roundToInt().toFloat(),
                )
                val free = ShotDevelop.autoBase(a.autoBase, a.stats, sceneLight, shot.flashGuide != null, null)
                CaptureRecipe(
                    pick, RenderContext(decodeExtraBlack(shot), decodeBlackFix(shot)),
                    CaptureRecipe.sceneOf(shotParams, autoBase, free, a.stats.hasFace, floors),
                )
            } else {
                CaptureRecipe(pick, baked = BakedEffect.of(params))
            }
            return Prepared(app, shot, img, shader, export, a.stats.key, a.autoBase.exposure, started, recipe)
        } catch (t: Throwable) {
            img.close()
            throw t
        }
    }

    /** Develop stage: GPU develop + JPEG / DNG preview of a [prepare]d shot, then calibration, thumbnail and DNG rewrite. */
    private suspend fun finish(p: Prepared) {
        val shot = p.shot
        val s = shot.settings
        val app = p.app
        val waitMs = ms(p.started)
        if (p.recipe.baked == null) remember(app, shot.name, p.recipe)
        var previewJpeg: ByteArray? = null
        val previewMaxLongSide = s.rawPreview.maxLongSide
        val previewExport = if (s.embedDngPreview) {
            p.export.copy(
                format = ExportFormat.JPEG,
                jpegQuality = CameraSettings.RAW_PREVIEW_QUALITY,
                maxLongSide = previewMaxLongSide,
                hdrGainMap = false,
            )
        } else null

        if (s.saveJpeg) {
            val saved = withContext(developDispatcher) {
                val exportStart = System.nanoTime()
                // Stacked: the cover takes the DNG's own stem (with its counter), so the pair always matches.
                val stackStem = if (s.stacked && shot.temporary == null) StackedNames.stemOf(shot.name) else null
                val sourceName = if (stackStem != null) "$stackStem.dng" else shot.name
                val naming = if (stackStem != null) StackedNames.COVER_NAMING else CameraViewModel.JPEG_NAMING
                Exporter(app).exportFile(p.image, shot.dng, sourceName, p.shader, p.export, naming, exportGpu(shot)) {}
                    .also {
                        val took = ms(exportStart)
                        Log.d(TAG, "${shot.name}: develop + JPEG $took ms")
                        if (took > SLOW_DEVELOP_MS) Log.w(TAG, "${shot.name}: slow develop, ${memoryNote(app)}")
                    }
            }
            p.photoSaved = true
            if (p.recipe.baked != null) remember(app, saved.name, p.recipe)
            Log.d(TAG, "saved ${saved.name} in ${ms(p.started)} ms (develop started after $waitMs ms)")
            if (previewExport != null) {
                // If the standalone JPEG is smaller than the requested embedded preview (e.g. 3000 px JPEG with 12 MP
                // preview), render the preview directly on the GPU; otherwise derive the Q85 preview from the saved JPEG
                // on the CPU to avoid a second GPU develop pass.
                val jpegMaxLongSide = s.maxLongSide
                val jpegSmallerThanPreview = jpegMaxLongSide != null && previewMaxLongSide != null && previewMaxLongSide > jpegMaxLongSide
                val dngOrientation = p.image.lens.orientation
                // A HEIC photo isn't decoded again for it: a second develop is quicker than a HEVC decode on most phones.
                previewJpeg = if (jpegSmallerThanPreview || p.export.format == ExportFormat.HEIC) {
                    withContext(developDispatcher) {
                        Exporter(app).exportJpegBytes(p.image, p.shader, previewExport, exportGpu(shot), dngOrientation = dngOrientation)
                    }
                } else {
                    withContext(Dispatchers.IO) {
                        makePreviewJpeg(app, saved.uri, previewMaxLongSide, CameraSettings.RAW_PREVIEW_QUALITY, dngOrientation = dngOrientation)
                    }
                }
            }
            withContext(Dispatchers.IO) { thumbnail(app, saved.uri) }?.let {
                val keptDng = if (s.keepDng && shot.temporary == null) shot.dng else null
                _lastShot.value = SavedShot(shot.id, LastShot(saved.uri, it), dngUri = keptDng)
            }
        } else if (previewExport != null) {
            val dngOrientation = p.image.lens.orientation
            previewJpeg = withContext(developDispatcher) {
                val exportStart = System.nanoTime()
                Exporter(app).exportJpegBytes(p.image, p.shader, previewExport, exportGpu(shot), dngOrientation = dngOrientation)
                    .also {
                        val took = ms(exportStart)
                        Log.d(TAG, "${shot.name}: develop + DNG preview (${it.size / 1024} KB) $took ms")
                        if (took > SLOW_DEVELOP_MS) Log.w(TAG, "${shot.name}: slow develop, ${memoryNote(app)}")
                    }
            }
            Log.d(TAG, "prepared DNG preview for ${shot.name} in ${ms(p.started)} ms (develop started after $waitMs ms)")
            withContext(Dispatchers.IO) { thumbnailFromBytes(previewJpeg, exifOrientation = dngOrientation) }?.let {
                _lastShot.value = SavedShot(shot.id, LastShot(shot.dng, it))
            }
        }

        val key = s.lensKey(shot.hiRes)
        shot.viewfinderKey?.let { calibrate(app, shot.platform.calibrationSlot, shot.platform.preview.level, p.rawKey, it, key, s.previewScale(shot.hiRes)) }
        shot.flashGuide?.let { calibrateFlash(app, shot.platform.calibrationSlot, p.autoEv, it, CameraSettings.flashGuideKey(key, shot.flashDistanceKnown)) }

        // Embed the developed preview and/or shrink the kept DNG to lossy JPEG XL in one DNG SDK pass, on its own
        // queue so the next shot's develop doesn't wait for it. Counts as pending so SaveService stays up until done.
        if (s.keepDng && shot.temporary == null) {
            val needRewrite = previewJpeg != null || s.lossyDng
            if (needRewrite) {
                val previewBytes = previewJpeg
                _pending.update { it + 1 }
                compressExecutor.execute {
                    try {
                        finishDng(app, shot, lossyJxl = s.lossyDng, previewJpeg = previewBytes)
                    } finally {
                        if (shot.dngPending) publishDng(app, shot.dng)
                        val left = _pending.updateAndGet { (it - 1).coerceAtLeast(0) }
                        if (left == 0 && activeViews.get() == 0) releaseGpuIfIdle()
                    }
                }
            } else if (shot.dngPending) {
                withContext(Dispatchers.IO) { publishDng(app, shot.dng) }
            }
        }
    }

    /** Keeps how a photo was shot for the gallery's editor. Without it the photo is as good, so a failure only leaves a log line. */
    private suspend fun remember(app: Application, name: String, recipe: CaptureRecipe) = withContext(Dispatchers.IO) {
        runCatching { PhotoEditStore.get(app).putRecipe(PhotoEditStore.key(name), recipe) }
            .onFailure { Log.w(TAG, "$name: record of the shot", it) }
    }

    /** A Pure RAW isn't developed: what the camera knew about it, for the first time the editor opens it. */
    private fun undevelopedRecipe(shot: Shot): CaptureRecipe {
        val s = shot.settings
        return CaptureRecipe(
            CaptureRecipe.Pick.of(s), RenderContext(decodeExtraBlack(shot), decodeBlackFix(shot)),
            undeveloped = CaptureRecipe.Undeveloped(
                noiseScale = ShotDevelop.noiseIsoScale(shot.platform.noise, s.front, shot.effectiveFrames),
                captureEv = shot.compensationEv, lockedEv = shot.lockedExposureEv, flash = shot.flashGuide != null, white = shot.manualWhite,
                iso = shot.iso, exposureSeconds = if (shot.exposureNs > 0L) shot.exposureNs / 1e9f else 0f, postRawBoost = shot.postRawBoost,
                aspect = s.frameAspect, zoom = shot.digitalZoom,
            ),
        )
    }

    private fun ms(from: Long) = (System.nanoTime() - from) / 1_000_000

    /**
     * The kept DNG's last step, on [compressExecutor]: embeds [previewJpeg] and, with [lossyJxl], re-saves it as lossy
     * JPEG XL, unless *Compress while charging* is on and the phone isn't charging: then only the preview goes in now
     * and the DNG waits in [DngCompressQueue] (with the preview, which the later re-save must write again).
     */
    private fun finishDng(app: Context, shot: Shot, lossyJxl: Boolean, previewJpeg: ByteArray?) {
        if (lossyJxl && shot.settings.lossyDngWhenCharging && !DngCompressQueue.isCharging(app)) {
            if (previewJpeg != null) rewriteDng(app, shot, lossyJxl = false, previewJpeg = previewJpeg)
            DngCompressQueue.add(app, shot.dng, previewJpeg)
            Log.d(TAG, "${shot.name}: lossy DNG waits for the charger")
        } else {
            rewriteDng(app, shot, lossyJxl, previewJpeg)
        }
    }

    /**
     * Re-saves the kept DNG in place through the Adobe DNG SDK, optionally compressing to lossy JPEG XL and/or
     * embedding [previewJpeg]. Best effort: the original DNG stays if it fails. [compressExecutor].
     */
    private fun rewriteDng(app: Context, shot: Shot, lossyJxl: Boolean, previewJpeg: ByteArray?) {
        try {
            rewriteDngAt(app, shot.dng, shot.name, lossyJxl, previewJpeg)
        } catch (e: Throwable) {
            Log.w(TAG, "DNG rewrite ${shot.name}", e)
            if (lossyJxl) {
                _errors.tryEmit("${shot.name}.dng stays uncompressed: ${e.message ?: e.javaClass.simpleName}")
            }
        }
    }

    /**
     * [DngJxlNative.rewrite] of [dng], on [compressExecutor]. Little cores only while the camera is on screen (the
     * viewfinder and the next shots come first); otherwise normal priority, so the work finishes on the big cores and
     * the phone can sleep sooner instead of holding [SaveService]'s wake lock for a slow little-core encode.
     */
    private fun rewriteDngAt(app: Context, dng: Uri, name: String, lossyJxl: Boolean, previewJpeg: ByteArray?) {
        Process.setThreadPriority(if (onScreen) COMPRESS_THREAD_PRIORITY else DEVELOP_THREAD_PRIORITY)
        val start = System.nanoTime()
        val result = app.contentResolver.openFileDescriptor(dng, "rw")?.use {
            DngJxlNative.rewrite(it.fd, lossyJxl = lossyJxl, previewJpeg = previewJpeg)
        }
        Log.d(TAG, "$name: DNG rewrite (lossy=$lossyJxl, preview=${previewJpeg?.size ?: 0} B, onScreen=$onScreen) $result in ${(System.nanoTime() - start) / 1_000_000} ms")
    }

    /**
     * Works through [DngCompressQueue] on [compressExecutor] ([DngCompressJob], phone charging) until it is empty or
     * [stop] is set; then [done] on the main thread with whether DNGs are still waiting. A DNG that can't be opened
     * (deleted since) is dropped; one that fails is dropped too, staying uncompressed, so it can't block the queue.
     */
    fun compressQueued(app: Context, stop: java.util.concurrent.atomic.AtomicBoolean, done: (more: Boolean) -> Unit) {
        compressExecutor.execute {
            var compressed = 0
            while (!stop.get()) {
                val entry = DngCompressQueue.next(app) ?: break
                try {
                    rewriteDngAt(app, entry.uri, entry.uri.lastPathSegment ?: "DNG", lossyJxl = true, previewJpeg = entry.preview)
                    compressed++
                } catch (e: java.io.FileNotFoundException) {
                    Log.d(TAG, "queued DNG ${entry.uri} is gone")
                } catch (e: Throwable) {
                    Log.w(TAG, "queued DNG ${entry.uri} stays uncompressed", e)
                }
                DngCompressQueue.remove(app, entry)
            }
            val more = DngCompressQueue.size(app) > 0
            Log.d(TAG, "DNG compress job: $compressed compressed, more waiting: $more")
            scope.launch { done(more) }
        }
    }

    private fun publishDng(app: Context, dng: Uri) {
        runCatching { MediaStoreOutput.publish(app.contentResolver, dng) }
            .onFailure { Log.w(TAG, "DNG publish $dng", it) }
    }

    /**
     * Downscales (if needed), inverse-orients into the DNG's sensor orientation ([dngOrientation]), and re-encodes the
     * saved upright JPEG at [quality] for embedding as a clean SDR DNG preview.
     */
    private fun makePreviewJpeg(app: Context, jpegUri: Uri, maxLongSide: Int?, quality: Int, dngOrientation: Int): ByteArray? = runCatching {
        val sampleSize = if (maxLongSide != null) {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            app.contentResolver.openInputStream(jpegUri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
            val fullLong = max(bounds.outWidth, bounds.outHeight)
            var s = 1
            while (fullLong / (s * 2) >= maxLongSide) s *= 2
            s
        } else 1
        val opts = if (sampleSize > 1) BitmapFactory.Options().apply { inSampleSize = sampleSize } else null
        val bmp = app.contentResolver.openInputStream(jpegUri)?.use { BitmapFactory.decodeStream(it, null, opts) } ?: return null
        try {
            val w = bmp.width
            val h = bmp.height
            val longSide = max(w, h)
            val needScale = maxLongSide != null && longSide > maxLongSide
            val inv = PreviewOrientation.inverse(dngOrientation)
            val transformed = if (needScale || inv != 1) {
                val matrix = orientationMatrix(inv)
                if (needScale) {
                    val scale = maxLongSide.toFloat() / longSide
                    matrix.preScale(scale, scale)
                }
                Bitmap.createBitmap(bmp, 0, 0, w, h, matrix, true)
            } else bmp
            try {
                ByteArrayOutputStream().also { out ->
                    transformed.compress(Bitmap.CompressFormat.JPEG, quality, out)
                }.toByteArray()
            } finally {
                if (transformed !== bmp) transformed.recycle()
            }
        } finally {
            bmp.recycle()
        }
    }.getOrNull()

    private fun thumbnailFromBytes(jpeg: ByteArray, exifOrientation: Int = 1): Bitmap? = runCatching {
        val raw = BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size, BitmapFactory.Options().apply { inSampleSize = 16 })
            ?: return null
        if (exifOrientation !in 2..8) return raw
        try {
            Bitmap.createBitmap(raw, 0, 0, raw.width, raw.height, orientationMatrix(exifOrientation), true)
        } finally {
            raw.recycle()
        }
    }.getOrNull()

    private fun orientationMatrix(exifOrientation: Int): android.graphics.Matrix = android.graphics.Matrix().apply {
        when (exifOrientation) {
            2 -> postScale(-1f, 1f)
            3 -> postRotate(180f)
            4 -> postScale(1f, -1f)
            5 -> { postRotate(90f); postScale(-1f, 1f) }
            6 -> postRotate(90f)
            7 -> { postRotate(270f); postScale(-1f, 1f) }
            8 -> postRotate(270f)
        }
    }

    /** Appends [depth] (`"RBDP"` trailer, [DngDepth]) to the saved DNG file at [dng]. Best effort. */
    private fun writeDepthToDng(app: Context, dng: Uri, depth: DepthMap) {
        try {
            app.contentResolver.openFileDescriptor(dng, "rw")?.use { pfd ->
                val fd = pfd.fileDescriptor
                DngDepth.write(
                    depth = depth,
                    size = Os.fstat(fd).st_size,
                    read = { offset, length ->
                        val b = ByteArray(length)
                        var n = 0
                        while (n < length) {
                            val got = Os.pread(fd, b, n, length - n, offset + n)
                            if (got <= 0) break
                            n += got
                        }
                        b.copyOf(n)
                    },
                    writeAt = { offset, bytes ->
                        var n = 0
                        while (n < bytes.size) n += Os.pwrite(fd, bytes, n, bytes.size - n, offset + n)
                        Os.ftruncate(fd, offset + bytes.size)
                    },
                )
            }
        } catch (e: Exception) {
            Log.w(TAG, "DNG depth write", e)
        }
    }

    /**
     * Learns the viewfinder's preview gain for a lens from a shot: the raw's scene key over the viewfinder's.
     * Each lens's preview pipeline has its own gain (on the Pixel 9 Pro 0.5 for the selfie camera up to ~9
     * for T3), so a lens's first shot takes the full correction; later shots move halfway (in stops), which
     * smooths out scene-to-scene noise (about ±0.3 stop between shots of the same view).
     */
    private fun calibrate(app: Context, slot: String, level: PreviewLevel, rawKey: Float, viewfinderKey: Float, lens: String, scaleAtShutter: Float) {
        if (!(rawKey > 0f) || !(viewfinderKey > 0f)) return
        // The gain that would have matched this shot. Judged against the gain in use at its shutter: shots taken
        // back to back are calibrated after both were captured.
        val estimate = scaleAtShutter * (rawKey / viewfinderKey).coerceIn(1f / 64, 64f)
        val clamped = CameraSettingsStore.updatePreviewScale(app, slot, level, lens, estimate)
        Log.d(TAG, "calibrate $lens: raw key $rawKey, viewfinder key $viewfinderKey (raw/viewfinder ${rawKey / viewfinderKey}) -> preview scale $clamped")
        _calibrations.tryEmit(Calibration.PreviewScale(lens, clamped))
    }

    /**
     * Learns a lens's flash exposure from a flash shot: the auto develop's exposure says how far the raw was from
     * where it should be; aiming [FLASH_LIFT_EV] under it keeps highlights in the raw (dark raws are recoverable,
     * clipped ones aren't). First flash shot on a lens takes the full correction, later ones move halfway.
     */
    private fun calibrateFlash(app: Context, slot: String, autoEv: Float, guideUsed: Float, lens: String) {
        if (!(guideUsed > 0f)) return
        val estimate = guideUsed * 2f.pow(autoEv - FLASH_LIFT_EV)
        val guide = CameraSettingsStore.updateFlashGuide(app, slot, lens, estimate, MIN_FLASH_GUIDE, MAX_FLASH_GUIDE)
        Log.d(TAG, "calibrate flash $lens: auto exposure $autoEv EV at guide $guideUsed -> flash guide $guide")
        _calibrations.tryEmit(Calibration.FlashGuide(lens, guide))
    }

    private fun thumbnail(app: Context, uri: Uri): Bitmap? = runCatching {
        app.contentResolver.openInputStream(uri)?.use { input ->
            BitmapFactory.decodeStream(input, null, BitmapFactory.Options().apply { inSampleSize = 16 })
        }
    }.getOrNull()
}

/**
 * Short-lived foreground service that keeps the camera process out of the cached/frozen state and holds a partial
 * wake lock while [ShotSaver] is capturing or developing shots. Started at the shutter (while the camera is on
 * screen); stops itself as soon as [ShotSaver.pending] drops back to 0.
 */
class SaveService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null
    private var job: Job? = null
    private var lastStartId = 0

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        val channel = NotificationChannel(CHANNEL_ID, tr("Saving photos"), NotificationManager.IMPORTANCE_LOW).apply {
            setShowBadge(false)
        }
        getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
        wakeLock = getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "RawBoyCamera:save")
            .apply { setReferenceCounted(false) }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        lastStartId = startId
        val notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_launcher_monochrome)
            .setContentTitle(tr("Saving photo…"))
            .setOngoing(true)
            .setSilent(true)
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SHORT_SERVICE)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        wakeLock?.acquire(WAKE_LOCK_TIMEOUT_MS)
        if (job == null) {
            job = CoroutineScope(Dispatchers.Main.immediate).launch {
                ShotSaver.pending.collect { count ->
                    if (count == 0) stopSelf(lastStartId)
                }
            }
        } else if (ShotSaver.pending.value == 0) {
            stopSelf(lastStartId)
        }
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int) = stopSelf()

    override fun onTimeout(startId: Int, fgsType: Int) = stopSelf()

    override fun onDestroy() {
        job?.cancel()
        job = null
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL_ID = "saving"
        private const val NOTIFICATION_ID = 1
        /** Matches Android's 3-minute shortService ceiling; a single shot develops in ~3 s. */
        private const val WAKE_LOCK_TIMEOUT_MS = 3 * 60_000L

        fun start(context: Context) {
            runCatching {
                ContextCompat.startForegroundService(context.applicationContext, Intent(context, SaveService::class.java))
            }.onFailure { Log.w("RawBoyCamera", "SaveService start", it) }
        }
    }
}
