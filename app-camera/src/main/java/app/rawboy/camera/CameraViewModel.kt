package app.rawboy.camera

import android.Manifest
import android.app.Application
import app.rawboy.device.DeviceMemory
import app.rawboy.camera.i18n.AppLanguage
import app.rawboy.camera.i18n.Strings
import app.rawboy.camera.i18n.tr
import android.graphics.Bitmap
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraMetadata
import android.hardware.camera2.CaptureResult
import android.location.Location
import android.location.altitude.AltitudeConverter
import android.net.Uri
import androidx.core.content.FileProvider
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import androidx.core.content.ContextCompat
import android.os.Process
import android.os.SystemClock
import android.system.Os
import android.util.Log
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import app.rawboy.auto.analysis.AutoTone
import app.rawboy.auto.analysis.LiveNoise
import app.rawboy.auto.analysis.LiveNoiseGate
import app.rawboy.auto.analysis.MeterArea
import app.rawboy.auto.analysis.SceneAnalyzer
import app.rawboy.auto.analysis.SceneLight
import app.rawboy.auto.analysis.SceneRecognition
import app.rawboy.auto.analysis.SceneStats
import app.rawboy.auto.looks.Look
import app.rawboy.auto.looks.Looks
import app.rawboy.camera.depth.DualPixelCalibrations
import app.rawboy.camera.capture.DoubleExposureBlend
import app.rawboy.camera.capture.DoubleExposurePreview
import app.rawboy.camera.capture.CameraController
import app.rawboy.camera.capture.ExposureProgram
import app.rawboy.camera.capture.InfoReadout
import app.rawboy.camera.capture.ManualExposure
import app.rawboy.camera.capture.ManualWhite
import app.rawboy.camera.capture.FastLensCache
import app.rawboy.camera.capture.FastLensEntry
import app.rawboy.camera.capture.RecordingVitals
import app.rawboy.camera.capture.ThermalActions
import app.rawboy.camera.capture.ThermalEvent
import app.rawboy.camera.capture.ThermalLadder
import app.rawboy.camera.capture.ThermalLevel
import app.rawboy.camera.capture.ThermalMonitor
import app.rawboy.camera.capture.Video4kFacts
import app.rawboy.camera.capture.VideoDevelopPolicy
import app.rawboy.camera.capture.VideoExposure
import app.rawboy.camera.capture.VideoTier
import app.rawboy.camera.capture.VideoTransferMath
import app.rawboy.camera.capture.SnapFocus
import app.rawboy.camera.capture.StreetShutter
import app.rawboy.camera.stab.VideoStabilizer
import app.rawboy.motion.MotionLens
import app.rawboy.motion.MotionRecording
import app.rawboy.motion.MotionSensors
import app.rawboy.camera.capture.ViewfinderGain
import app.rawboy.camera.platform.ActivePlatform
import app.rawboy.camera.report.DeviceReport
import app.rawboy.camera.report.DeviceReportCollector
import app.rawboy.camera.report.TuningData
import app.rawboy.camera.platform.ChipVendor
import app.rawboy.camera.platform.PreviewLevel
import app.rawboy.camera.debug.DebugProbe
import app.rawboy.camera.capture.FlashMode
import app.rawboy.camera.capture.LocationTracker
import app.rawboy.camera.capture.ShutterSound
import app.rawboy.export.DateStampFormat
import app.rawboy.export.DateStampStyle
import app.rawboy.export.FilmFrameColor
import app.rawboy.export.Pentax645Field
import app.rawboy.export.PhotoFrame
import app.rawboy.export.TimeStampFormat
import app.rawboy.camera.gallery.GalleryStore
import app.rawboy.camera.qr.QrPayload
import app.rawboy.camera.qr.QrReader
import app.rawboy.camera.qr.QrTracker
import app.rawboy.color.BwFilter
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.Histogram
import app.rawboy.export.DngGps
import app.rawboy.export.ExifMetadata
import app.rawboy.export.MediaStoreOutput
import app.rawboy.export.OutputNaming
import app.rawboy.gimbal.ExposureGlide
import app.rawboy.gimbal.Gimbal
import app.rawboy.gimbal.GimbalEvent
import app.rawboy.gimbal.ViewAngles
import app.rawboy.gl.GlProgramCache
import app.rawboy.gl.PreviewImage
import app.rawboy.gl.ShaderParams
import app.rawboy.gl.ThumbnailRenderer
import app.rawboy.gl.ViewfinderBase
import app.rawboy.gl.RawPreviewFrames
import app.rawboy.gl.ViewfinderRenderer
import app.rawboy.lens.LensInfo
import app.rawboy.lens.LensTransform
import app.rawboy.lens.ZoomPolicy
import app.rawboy.retouch.SkinMask
import app.rawboy.track.Box
import app.rawboy.track.LumaFrame
import app.rawboy.track.SubjectFinder
import app.rawboy.track.SubjectTracker
import app.rawboy.camera.capture.NoEncoderException
import app.rawboy.camera.capture.PrefsVideoProbeStore
import app.rawboy.camera.capture.VideoDebug
import app.rawboy.camera.capture.VideoFailure
import app.rawboy.camera.capture.VideoProbe
import app.rawboy.camera.capture.VideoProgress
import app.rawboy.camera.capture.VideoRecorder
import app.rawboy.camera.capture.VideoVariant
import app.rawboy.camera.capture.IspReason
import app.rawboy.camera.capture.PrefsRawVideoFallbackStore
import app.rawboy.camera.capture.RawVideoFacts
import app.rawboy.camera.capture.RawVideoFailure
import app.rawboy.camera.capture.RawVideoTake
import app.rawboy.camera.capture.Still
import app.rawboy.camera.capture.VideoCaptureEngines
import app.rawboy.camera.capture.VideoEngineChoice
import app.rawboy.camera.edit.LookPick
import app.rawboy.camera.gallery.GalleryPairing
import app.rawboy.camera.gallery.PrivatePhotos
import app.rawboy.camera.timelapse.ExposureRamp
import app.rawboy.camera.timelapse.IntervalCamera
import app.rawboy.camera.timelapse.IntervalEnd
import app.rawboy.camera.timelapse.IntervalForecast
import app.rawboy.camera.timelapse.IntervalFormat
import app.rawboy.camera.timelapse.IntervalRecorder
import app.rawboy.camera.timelapse.IntervalText
import app.rawboy.camera.timelapse.SeriesDevelop
import app.rawboy.camera.timelapse.SeriesFirst
import app.rawboy.camera.timelapse.SeriesSource
import app.rawboy.camera.timelapse.TimelapseManifest
import app.rawboy.rawvideo.TorchRules
import app.rawboy.rawvideo.LiveRawVideoRecorder
import app.rawboy.rawvideo.RawVideoFormat
import app.rawboy.gl.VideoSink
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.runningFold
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.async
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.log2
import kotlin.math.max
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin

enum class CameraStatus { NEEDS_PERMISSION, OPENING, READY, FAILED }

/** The newest saved photo, for the thumbnail next to the shutter. */
class LastShot(val uri: Uri, val thumbnail: Bitmap)

/**
 * RawBoy Camera: a viewfinder developed live with the auto develop and the chosen look, and a
 * queue that develops each raw shot into a JPEG with the same engine as RawBoy Auto.
 */
class CameraViewModel(application: Application) : AndroidViewModel(application) {
    private val app get() = getApplication<Application>()

    /** This phone's platform; the only reader of [ActivePlatform], its profile handed on explicitly. */
    val resolvedPlatform = ActivePlatform.get(application)
    private val platform = resolvedPlatform.profile

    private val _chosenChip = MutableStateFlow(ActivePlatform.chosen(application))
    /** Debug builds: the chip the phone is taken for from the next start (null = as detected). */
    val chosenChip = _chosenChip.asStateFlow()

    /** Debug builds: what [choosePlatform] offers (null = as detected). */
    val platformChoices: List<ChipVendor?> = ActivePlatform.choices

    /** Debug builds: take the phone for [chip] (null = as detected) from the next start of the app. */
    fun choosePlatform(chip: ChipVendor?) {
        ActivePlatform.choose(app, chip)
        _chosenChip.value = ActivePlatform.chosen(app)
    }

    val controller = CameraController(application, platform)

    /**
     * Raw viewfinder frames (prototype, [CameraSettings.rawViewfinder]): the controller offers, the viewfinder's
     * renderer takes. Its buffers are only made once a frame streams.
     */
    val rawFrames = RawPreviewFrames()

    /** Settings offers the raw viewfinder (the phone profile's [app.rawboy.camera.platform.PreviewProfile.rawViewfinder]). */
    val rawViewfinderAvailable: Boolean get() = platform.preview.rawViewfinder

    private fun rawViewfinderOn(s: CameraSettings) = s.effectiveFor(isStreetActive).rawViewfinder && platform.preview.rawViewfinder

    /** Ephemeral Street mode session (e.g. double-press power button or Street shortcut) without mutating stored settings. */
    private val _streetSession = MutableStateFlow(false)

    /** Reads the phone's RAM before any setting is resolved ([CameraSettings.effectiveFor] hides heavy features under 6 GB). */
    @Suppress("unused")
    private val memoryClass = DeviceMemory.init(application)

    private val _settings = MutableStateFlow(CameraSettingsStore.load(application, platform.calibrationSlot, platform.preview.level))
    val settings = _settings.asStateFlow()

    /** Whether Street mode is currently active (either persistent in Settings or activated for this launch). */
    val streetActive: StateFlow<Boolean> = combine(_settings, _streetSession) { s, sess -> s.street || sess }
        .stateIn(viewModelScope, SharingStarted.Eagerly, _settings.value.street)

    val isStreetActive: Boolean get() = _settings.value.street || _streetSession.value

    /** The settings in effect: [settings] with Street or Easy mode's forced values while active. */
    private val current: CameraSettings get() = _settings.value.effectiveFor(isStreetActive)

    /** Active lens supports manual Snap Focus (non-fixed-focus lens) and whether its distance scale is calibrated. */
    private val _canSnapFocus = MutableStateFlow(true)
    val canSnapFocus = _canSnapFocus.asStateFlow()
    private val _focusCalibrated = MutableStateFlow(true)
    val focusCalibrated = _focusCalibrated.asStateFlow()

    /** A shutter press arrived while the camera was still opening and will fire automatically as soon as it is ready. */
    private var queuedShutterAt = 0L
    private val _shutterQueued = MutableStateFlow(false)
    val shutterQueued = _shutterQueued.asStateFlow()

    /**
     * Whether the continuous RAW ring buffer should be streaming for ZSL burst stacking right now.
     */
    private fun zslBurstOn(s: CameraSettings, lowLightNow: Boolean = lowLight.value): Boolean {
        if (seriesModeOn()) return false
        val e = s.effectiveFor(isStreetActive)
        val hardwareDepth = e.saveDepth && e.depthSource != DepthSource.AI
        return platform.preview.rawViewfinder && e.zslBurst && !_videoMode.value &&
            e.burstMode.merges(lowLightNow) && (e.flash == FlashMode.OFF || doubleModeOn()) && !e.maxRes &&
            !(longModeOn() && e.longExposure > 0) && !hardwareDepth
    }

    /** Lightweight 3-frame continuous RAW ring buffer for 0 ms shutter lag in Street mode. */
    private fun streetZslOn(s: CameraSettings = _settings.value): Boolean {
        val e = s.effectiveFor(isStreetActive)
        return isStreetActive && s.streetZsl && platform.preview.rawViewfinder && !_videoMode.value && !e.maxRes
    }

    private fun syncRawRing(lowLightNow: Boolean = lowLight.value) {
        val s = _settings.value
        when {
            streetZslOn(s) -> controller.setRawRing(true, capacity = CameraController.STREET_RING_CAPACITY)
            zslBurstOn(s, lowLightNow) -> controller.setRawRing(true, capacity = CameraController.RAW_RING_CAPACITY)
            else -> controller.setRawRing(false)
        }
    }

    private fun syncSnapFocus() {
        controller.setSnapFocus(if (isStreetActive) _settings.value.streetSnapFocus else SnapFocus.AF)
    }

    /** Releases buffered ZSL ring frames under Android memory pressure and pauses refilling briefly; next shot falls back to a normal capture. */
    fun onLowMemory() {
        controller.clearRawRing(CameraController.RAW_RING_LOW_MEMORY_COOLDOWN_MS)
        if (!_trackWanted.value) subjectFinder.close()
    }

    /** The depth stream the controller should add to stills: the chosen source while Save depth map is on. */
    private fun depthStream(s: CameraSettings): DepthSource? = if (seriesModeOn()) null else s.effectiveFor(isStreetActive).takeIf { it.saveDepth }?.depthSource

    /**
     * Settings › Share device report: gathers [DeviceReportCollector]'s report into a text file in the cache (one,
     * overwritten each time) and returns its content URI from the app's FileProvider. Nothing is sent anywhere.
     */
    suspend fun writeDeviceReport(): Uri = withContext(Dispatchers.Default) {
        val text = DeviceReport.render(DeviceReportCollector.collect(app, resolvedPlatform, controller))
        val dir = File(app.cacheDir, "reports").apply { mkdirs() }
        dir.listFiles()?.forEach { it.delete() }
        val model = resolvedPlatform.phone.model.replace(Regex("[^A-Za-z0-9_-]"), "_").ifEmpty { "phone" }
        val file = File(dir, "rawboy-camera-device-report-$model.txt").apply { writeText(text) }
        FileProvider.getUriForFile(app, "${app.packageName}.reports", file)
    }

    /** Settings › Collect tuning data ([TuningData]): shots still to collect and shots collected. */
    val tuning = TuningData.state

    fun startTuning() = TuningData.start(app)
    fun stopTuning() = TuningData.stop(app)
    fun clearTuning() = TuningData.clear(app)

    /**
     * Settings › Share tuning data: [TuningData]'s copies and log with the device report, zipped into the cache's
     * reports folder (replacing what was there), as a content URI from the app's FileProvider. Nothing is sent anywhere.
     */
    suspend fun writeTuningBundle(): Uri = withContext(Dispatchers.IO) {
        val report = DeviceReport.render(DeviceReportCollector.collect(app, resolvedPlatform, controller))
        val dir = File(app.cacheDir, "reports").apply { mkdirs() }
        dir.listFiles()?.forEach { it.delete() }
        val model = resolvedPlatform.phone.model.replace(Regex("[^A-Za-z0-9_-]"), "_").ifEmpty { "phone" }
        val file = File(dir, "rawboy-camera-tuning-$model.zip")
        TuningData.writeBundle(app, report, file)
        FileProvider.getUriForFile(app, "${app.packageName}.reports", file)
    }

    /**
     * Three-tier scene light estimate for [BurstMode.AUTO] ([LowLight.Level]: NONE = 1 frame,
     * MODERATE = 4 frames, DEEP = 8 frames); follows the preview's exposure with hysteresis.
     */
    val lightLevel = controller.frames
        .runningFold(LowLight.Level.NONE) { prev, f -> if (f == null) prev else LowLight.nextLevel(prev, f.iso, f.exposureNs, f.postRawBoost) }
        .distinctUntilChanged()
        .stateIn(viewModelScope, SharingStarted.Eagerly, LowLight.Level.NONE)

    /** The scene is dark enough for [BurstMode.AUTO] to merge frames ([LowLight]); follows [lightLevel]. */
    val lowLight = lightLevel
        .map { it.isLowLight }
        .distinctUntilChanged()
        .stateIn(viewModelScope, SharingStarted.Eagerly, false)

    init {
        Strings.choose(_settings.value.language)
    }

    private val _status = MutableStateFlow(CameraStatus.NEEDS_PERMISSION)
    val status = _status.asStateFlow()

    /** Shots being captured or developed as JPEG ("Saving N…"). */
    val pending = ShotSaver.pending

    /** Shots whose develop failed and that the gallery refused too: "N unsaved · Retry" (UnsavedShots). */
    val unsaved = UnsavedShots.count

    /** Shots still reading a raw from Camera2; the camera and lock screen activity wait for 0 before closing. */
    private var activeCaptures = 0
    private val _capturing = MutableStateFlow(0)
    val capturing = _capturing.asStateFlow()
    private var restartAfterCapture = false

    /**
     * A burst is being captured and merged: the shutter waits for its DNG. Back-to-back bursts each held their own
     * frames and merge sums next to the previous shot's develop (~590 MB native on the Pixel 9 Pro).
     */
    private val _merging = MutableStateFlow(false)
    val merging = _merging.asStateFlow()

    val gallery = GalleryStore(application)

    private val _sessionOnlyGallery = MutableStateFlow(false)
    val sessionOnlyGallery = _sessionOnlyGallery.asStateFlow()

    private val _sessionGalleryUris = MutableStateFlow<Set<Uri>>(emptySet())
    val sessionGalleryUris = _sessionGalleryUris.asStateFlow()

    /** The series begun since the lock screen camera was opened: the only ones it may show. */
    private val _sessionSeries = MutableStateFlow<Set<String>>(emptySet())
    val sessionSeries = _sessionSeries.asStateFlow()

    private val hiddenUpToId = MutableStateFlow(0L)
    private val _lastShot = MutableStateFlow<LastShot?>(null)
    val lastShot: StateFlow<LastShot?> = _lastShot.asStateFlow()

    init {
        viewModelScope.launch {
            ShotSaver.lastShot.collect { saved ->
                if (saved != null && saved.id > hiddenUpToId.value) {
                    _lastShot.value = saved.shot
                    _sessionGalleryUris.update { current ->
                        val next = HashSet(current)
                        next.add(saved.shot.uri)
                        saved.dngUri?.let(next::add)
                        next
                    }
                }
            }
        }
    }

    /** Configures lock-screen session isolation and loads the startup thumbnail when unlocked. */
    fun setLockScreenSession(overLockScreen: Boolean, fresh: Boolean) {
        _sessionOnlyGallery.value = overLockScreen
        if (overLockScreen) {
            if (fresh) forgetLastShot() else gallery.restrictTo(_sessionGalleryUris.value)
        } else if (_lastShot.value == null) {
            viewModelScope.launch {
                val startup = gallery.loadStartupThumbnail()
                if (_lastShot.value == null && !_sessionOnlyGallery.value) {
                    _lastShot.value = startup
                }
            }
        }
    }

    /** Opened over the lock screen: a photo taken before this launch (even one still saving) isn't shown. */
    fun forgetLastShot() {
        hiddenUpToId.value = ShotSaver.latestId
        _sessionGalleryUris.value = emptySet()
        _sessionSeries.value = emptySet()
        _lastSeries.value = null
        _seriesNote.value = null
        _lastShot.value = null
        gallery.restrictTo(emptySet())
    }

    /** The gallery's editor saved a photo: it is shown too when the camera is open over the lock screen. */
    fun onEditSaved(uri: Uri) {
        _sessionGalleryUris.update { it + uri }
        viewModelScope.launch { gallery.refresh(if (_sessionOnlyGallery.value) _sessionGalleryUris.value else null) }
    }

    /** Refreshes the shutter thumbnail after closing the internal gallery (e.g. after deleting the latest shot). */
    fun syncLastShotFromGallery() {
        viewModelScope.launch {
            _lastShot.value = gallery.lastShot()
        }
    }

    private val _message = MutableStateFlow<String?>(null)
    val message = _message.asStateFlow()

    /** How camera frames map to the developed image; null until the camera runs. */
    private val _frame = MutableStateFlow<ViewfinderRenderer.Frame?>(null)
    val frame = _frame.asStateFlow()

    /** The viewfinder's develop: auto develop of the live frame plus the look. */
    private val _shaderParams = MutableStateFlow<ShaderParams?>(null)
    val shaderParams = _shaderParams.asStateFlow()

    /** The live develop's RGB histogram ([CameraSettings.showHistogram]); null while it is off. */
    private val _histogram = MutableStateFlow<Histogram?>(null)
    val histogram = _histogram.asStateFlow()

    /** Renders the histogram's small copy of the live develop; its own GL context and thread. */
    private val histogramRenderer = ThumbnailRenderer()
    private var histogramJob: Job? = null

    /** The QR code in the viewfinder ([CameraSettings.scanQr]), or null. */
    private val _qrCode = MutableStateFlow<QrPayload?>(null)
    val qrCode = _qrCode.asStateFlow()
    private val qrTracker = QrTracker()
    private val qrBusy = AtomicBoolean(false)

    /**
     * QR codes are read on a thread of their own at background priority (the little cores are plenty for a few
     * reads a second), never holding up the GL thread or a shot's develop.
     */
    private val qrExecutor = Executors.newSingleThreadExecutor { r ->
        Thread({
            Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
            r.run()
        }, "RawBoy-qr")
    }

    /** Press and hold: show the auto develop without the look. */
    private val _compare = MutableStateFlow(false)
    val compare = _compare.asStateFlow()

    /** The current side's lenses with RAW (UW / W / T…), found when the camera first starts. */
    private val _lenses = MutableStateFlow<List<CameraController.Info>>(emptyList())
    val lenses = _lenses.asStateFlow()

    /** Megapixels of the largest maximum-resolution sensor mode offered by any lens, 0 if none: the setting shows only then. */
    private val _maxResMp = MutableStateFlow(0)
    val maxResMp = _maxResMp.asStateFlow()

    /** Whether the current lens shoots in its maximum-resolution sensor mode (burst merging isn't used then). */
    private val _hiRes = MutableStateFlow(false)
    val hiRes = _hiRes.asStateFlow()

    /** The active lens shoots JPEG only (no RAW to merge or blend). */
    private val _jpegLens = MutableStateFlow(false)
    val jpegLens = _jpegLens.asStateFlow()

    /** The active lens has a hardware depth output (`DEPTH16`): Settings offers [DepthSource.SENSOR] only then. */
    private val _hardwareDepthAvailable = MutableStateFlow(false)
    val hardwareDepthAvailable = _hardwareDepthAvailable.asStateFlow()

    /** The active lens streams its dual-pixel data: Settings offers [DepthSource.DUAL_PIXEL] only then. */
    private val _dualPixelAvailable = MutableStateFlow(false)
    val dualPixelAvailable = _dualPixelAvailable.asStateFlow()

    /** Lenses per side (true = front), discovered once (again when the maximum-resolution setting changes). */
    private var lensesBySide: Map<Boolean, List<CameraController.Info>>? = null

    /**
     * The first discovery, started in `init` on a worker thread: reading ~10 cameras' characteristics took ~1.7 s on
     * the Pixel and used to begin only after the viewfinder's GL context existed, so it overlaps that and the permission
     * check now. Dropped (null) whenever [lensesBySide] is reset, so a stale list is never used.
     */
    private var lensPrefetch: Deferred<Map<Boolean, List<CameraController.Info>>>? = null

    private fun discoverLenses(maxRes: Boolean): Map<Boolean, List<CameraController.Info>> = mapOf(
        false to controller.lenses(CameraMetadata.LENS_FACING_BACK, maxRes, nonRaw),
        true to controller.lenses(CameraMetadata.LENS_FACING_FRONT, maxRes, nonRaw),
    )

    /** Settings › Cameras without RAW: the lens list (and its fast-start cache) includes cameras that shoot only JPEG. */
    private val nonRaw: Boolean get() = _settings.value.nonRawLenses

    /** Whether the front camera can deliver RAW (the selfie flip button shows only then). */
    private val _frontAvailable = MutableStateFlow(false)
    val frontAvailable = _frontAvailable.asStateFlow()

    /**
     * Back and front lens labels `(back, front)` offered by this phone for Settings › Power double-press camera.
     * Seeded from [FastLensCache] so cold starts show all lenses immediately before background discovery finishes.
     */
    private val _powerLaunchLenses: MutableStateFlow<Pair<List<String>, List<String>>> = MutableStateFlow(
        FastLensCache.loadAll(application, maxRes = false).let { cached ->
            cached[false].orEmpty().map { it.label } to cached[true].orEmpty().map { it.label }
        },
    )
    val powerLaunchLenses = _powerLaunchLenses.asStateFlow()

    private fun publishAvailablePowerLenses(sides: Map<Boolean, List<CameraController.Info>>) {
        _powerLaunchLenses.value = sides[false].orEmpty().map { it.label } to sides[true].orEmpty().map { it.label }
    }

    /** Whether the current lens has a flash (the flash button shows only then). */
    private val _flashAvailable = MutableStateFlow(false)
    val flashAvailable = _flashAvailable.asStateFlow()

    /** The selfie camera has no flash unit: the flash button lights the screen's frame instead (screen flash). */
    private val _screenFlashCamera = MutableStateFlow(false)
    val screenFlashCamera = _screenFlashCamera.asStateFlow()

    /** The frame is lit now: from just before a screen flash shot until its exposure is done. */
    private val _screenFlashLit = MutableStateFlow(false)
    val screenFlashLit = _screenFlashLit.asStateFlow()

    /** Focus lock point (upright normalised, as shown), or null for continuous autofocus. */
    private val _focusPoint = MutableStateFlow<Pair<Float, Float>?>(null)
    val focusPoint = _focusPoint.asStateFlow()

    /** Where the focus ring is being dragged (upright normalised, as shown), or null; it focuses there on release. */
    private val _dragPoint = MutableStateFlow<Pair<Float, Float>?>(null)
    val dragPoint = _dragPoint.asStateFlow()

    /**
     * Whether the focus point follows the tapped subject ([CameraSettings.trackFocus]): [_focusPoint] moves with it,
     * and the lock ends by itself once the subject is lost.
     */
    private val _tracking = MutableStateFlow(false)
    val tracking = _tracking.asStateFlow()

    /**
     * Whether the current focus lock is to follow its subject: Track subject after tap, or a double-tap. The viewfinder
     * makes its small grey copies only then.
     */
    private val _trackWanted = MutableStateFlow(false)
    val trackWanted = _trackWanted.asStateFlow()

    /** The tracked subject is out of sight and the whole picture is searched for it ([SubjectTracker.Sight.searching]). */
    private val _trackSearching = MutableStateFlow(false)
    val trackSearching = _trackSearching.asStateFlow()

    /** Finds people and animals in those copies, so that a tap on one follows the face, or the head while no face shows. */
    private val subjectFinder = SubjectFinder(application)
    /** Follows the tapped subject in the viewfinder's small grey copies; used under its own lock. */
    private val tracker = SubjectTracker(subjectFinder, subjectFinder.looks, SystemClock::uptimeMillis) { Log.i(TRACK_TAG, it) }
    /** Whether tracking came from a double-tap: a spot too plain to follow then says so. */
    private var trackAsked = false
    /** The last tap on the picture (x, y, uptime ms), for [tapFocus]'s double-tap. */
    private var lastTap: Triple<Float, Float, Long>? = null
    /** Bumped by every tap and release, so a copy analysed meanwhile can't move or end the new lock. */
    private var trackGeneration = 0
    private var lastFocusMove = 0L
    /** The point the camera's AF region was last moved to. */
    private var sentFocus: Pair<Float, Float>? = null
    /** Whether the tracked subject is out of sight (held for a moment): metering goes to the centre meanwhile. */
    @Volatile
    private var subjectHidden = false
    private var sentHidden = false
    private val trackBusy = AtomicBoolean(false)

    /** The tracker's own thread: a search takes ~0.2 ms, but never on the GL thread or a shot's develop. */
    private val trackExecutor = Executors.newSingleThreadExecutor { r -> Thread(r, "RawBoy-track") }

    /** A DJI Osmo Mobile: its buttons work the camera, and it turns after the tracked subject. */
    val gimbal = Gimbal(application) { event -> viewModelScope.launch { onGimbalEvent(event) } }

    /** One event per capture, as the request goes to the camera: the UI's shutter feedback. */
    // ---- Video (prototype: the viewfinder's look recorded as 1080p30 H.264 + stereo AAC) ----

    // ---- Video torch ([TorchRules]) ----

    private val _torchAvailable = MutableStateFlow(false)

    /** The lens in use has a torch (the flash LED): video mode shows its button. */
    val torchAvailable = _torchAvailable.asStateFlow()

    private val _videoTorch = MutableStateFlow(false)

    /** Video mode's torch is on. Never remembered: it goes out on leaving video mode, the app or a lens without one. */
    val videoTorch = _videoTorch.asStateFlow()

    private val _videoMode = MutableStateFlow(false)

    /** Photo / Video switch; not remembered between starts. */
    val videoMode = _videoMode.asStateFlow()

    private val _longMode = MutableStateFlow(false)

    /** The LONG mode beside Photo and Video (long exposures, as on the iPhone); never remembered, off at launch. */
    val longMode = _longMode.asStateFlow()

    /** LONG mode applies now: not in Easy or Street mode, which have no long exposures. */
    private fun longModeOn(): Boolean = _longMode.value && !_videoMode.value && !isStreetActive && !_settings.value.easy

    // ---- TIMELAPSE: a series of single frames ([IntervalRecorder]) ----

    /** The series' settings, clock and state. */
    val interval = IntervalRecorder(application, viewModelScope)

    private val _seriesMode = MutableStateFlow(false)

    /** The TIMELAPSE mode beside Photo, Long and Video; never remembered, off at launch. */
    val seriesMode = _seriesMode.asStateFlow()

    private val _seriesStarting = MutableStateFlow(false)

    /** The shutter was pressed and the camera is being held still for the first frame. */
    val seriesStarting = _seriesStarting.asStateFlow()

    /** What the end of a series says; stays until it is closed, because the person may come back hours later. */
    data class SeriesNote(val text: String, val warning: Boolean, val id: String?)

    private val _seriesNote = MutableStateFlow<SeriesNote?>(null)
    val seriesNote = _seriesNote.asStateFlow()

    private val _lastSeries = MutableStateFlow<String?>(null)

    /** The series that just ended: the gallery button opens its editor until the next shot. */
    val lastSeries = _lastSeries.asStateFlow()
    private var seriesJob: Job? = null

    /** What the running session was made for ([seriesSessionKind]). */
    private var seriesSession: String? = null

    /** Held for the series and given back at its end: Exposure (null: ISO and shutter were by hand already), the white, the locks. */
    private class SeriesHeld(val exposureEv: Float?, val white: Boolean, val aeLock: Boolean, val focus: Boolean)

    private var seriesHeld: SeriesHeld? = null

    /** TIMELAPSE applies now: not in Easy or Street mode. */
    private fun seriesModeOn(): Boolean = _seriesMode.value && !_videoMode.value && !isStreetActive && !_settings.value.easy

    /** A series is being shot, or about to be. */
    private fun seriesBusy(): Boolean = interval.run.value != null || _seriesStarting.value

    /** The session TIMELAPSE needs on [inf] instead of the photo's; null: the photo's own will do. */
    private fun seriesSessionKind(inf: CameraController.Info): String? = when {
        !seriesModeOn() -> null
        !interval.settings.value.format.isRaw -> SERIES_JPEG
        inf.hiRes || _settings.value.saveDepth -> SERIES_RAW
        else -> null
    }

    /** This lens can't keep frames in the chosen format: it has no RAW. */
    fun seriesFormatMissing(format: IntervalFormat = interval.settings.value.format): Boolean = format.isRaw && info?.raw == false

    /** TIMELAPSE on or off (back to PHOTO). Leaves video, LONG and double exposure. */
    fun setSeriesMode(on: Boolean) {
        if (_seriesMode.value == on) return
        if (_recordingMs.value != null || _longExposing.value || seriesBusy() || selfTimerJob != null || doubleBusy) return
        if (on && _videoMode.value) setVideoMode(false)
        if (on && _longMode.value) setLongMode(false)
        if (on && _doubleMode.value) setDoubleMode(false)
        if (on) _seriesMode.value = true else leaveSeriesMode()
        syncRawRing()
        syncManual()
        syncSeriesSession()
        if (on) viewModelScope.launch { interval.refreshFree() }
    }

    private fun leaveSeriesMode() {
        _seriesMode.value = false
        _lastSeries.value = null
        interval.smoothHint.value = false
        interval.change { it.copy(smooth = false) }
    }

    /** The series' format: the camera runs in it at once, so that the viewfinder and the first frame match. */
    fun setSeriesFormat(format: IntervalFormat) {
        if (seriesBusy()) return
        interval.change { it.copy(format = format) }
        syncSeriesSession()
    }

    private fun syncSeriesSession() {
        val inf = info ?: return
        if (surfaceTexture == null || _status.value != CameraStatus.READY || controller.videoSession) return
        if (seriesSessionKind(inf) == seriesSession) return
        if (activeCaptures == 0) restartCamera() else restartAfterCapture = true
    }

    /** ISO or shutter by hand: the exposure is the person's, so nothing follows the light. */
    fun smoothAvailable(manual: ManualExposure?): Boolean = manual == null || seriesBusy()

    /** The shutter in TIMELAPSE: starts a series, or asks before ending the one under way. */
    private fun seriesShutter() {
        if (interval.run.value != null) {
            interval.keepLight()
            interval.asksToStop.value = true
            return
        }
        // A second press while the series is getting ready calls it off.
        if (seriesJob != null) {
            endSeries(IntervalEnd.STOPPED)
            _message.value = null
            return
        }
        if (!resumed || _status.value != CameraStatus.READY || activeCaptures > 0) return
        val s = interval.settings.value
        when (IntervalRecorder.refusal(app, Long.MAX_VALUE)) {
            IntervalEnd.HEAT -> return showMessage(tr("The phone is too hot to record"))
            IntervalEnd.BATTERY -> return showMessage(tr("The battery is too low to record"))
            else -> Unit
        }
        interval.checkFree()
        val missing = IntervalForecast.missing(if (s.endless) s.bytesPerFrame(s.format) else s.bytes(s.format), interval.free.value ?: 0L)
        if (missing > 0) {
            val size = android.text.format.Formatter.formatShortFileSize(app, missing)
            return showMessage(tr("Not enough space for this series: %s missing. Choose a lighter format or a shorter series.", size))
        }
        val inf = info ?: return
        if (seriesFormatMissing()) return showMessage(tr("This lens can't shoot this format: pick another one"))
        if (inf.isoRange == null || inf.exposureRangeNs == null) return showMessage(tr("This camera can't shoot a series"))
        val byHand = _manualExposure.value != null
        _manualExposure.value?.let {
            if (it.exposureNs / 1e9 > s.step * 0.8) {
                return showMessage(tr("The shutter is as long as the interval: make one of them shorter or longer"))
            }
        }
        // The exposure the readout shows, held as ISO and shutter by hand are: the picture doesn't change.
        val exposureEv = _settings.value.exposureEv
        val locked = _exposureLocked.value
        val held = takeOverExposure() ?: return showMessage(tr("The camera is still measuring the light: try again"))
        if (_tracking.value) releaseFocus()
        val focus = _focusPoint.value != null
        applyManual(held)
        val freeWhite = _manualWhite.value == null
        if (freeWhite) setWhiteBalanceLock(true)
        seriesHeld = SeriesHeld(if (byHand) null else exposureEv, freeWhite, locked, focus)
        interval.smoothHint.value = false
        _lastSeries.value = null
        _seriesNote.value = null
        // Smooth exposure is for a camera that metered; by hand it stays where it was put.
        val smooth = s.smooth && !byHand
        _seriesStarting.value = true
        seriesJob = viewModelScope.launch {
            // The held exposure needs a few frames to arrive, and focus to finish its move; then everything stands.
            delay(SERIES_SETTLE_MS)
            controller.setSeriesHold(true)
            delay(SERIES_HOLD_MS)
            if (!s.format.isRaw) {
                // The phone's processing settles over its first photos: on the iPhone they came out up to 15% brighter than the rest.
                _message.value = tr("The series is about to start. Press again to cancel")
                repeat(SERIES_WARM_UP) {
                    val warm = File(app.cacheDir, "series-warm-up.jpg")
                    runCatching { seriesFrame(warm, false, 0) }.onFailure { if (it is CancellationException) throw it }
                    warm.delete()
                    delay(SERIES_WARM_UP_MS)
                }
            }
            seriesJob = null
            _seriesStarting.value = false
            beginSeries(smooth)
        }
    }

    /** One frame of a series into [file] at the held exposure; the exposure it was really taken at. */
    private suspend fun seriesFrame(file: File, raw: Boolean, degrees: Int): Still {
        val m = _manualExposure.value ?: throw java.io.IOException("No exposure is held")
        // The camera may not close under the frame: whoever wants it closed waits for this count.
        activeCaptures++
        _capturing.value = activeCaptures
        try {
            val orientation = controller.exifOrientation(degrees, _settings.value.mirrorSelfie)
            val fix = if (_settings.value.geotag) location.current() else null
            return withContext(Dispatchers.IO) {
                val still = file.outputStream().buffered(1 shl 20).use {
                    controller.captureDng(orientation, it, location = fix, manual = CameraController.Program(m.exposure, m.meteredGain))
                }
                if (!raw) tagJpeg(file, orientation, fix)
                still
            }
        } finally {
            withContext(NonCancellable + Dispatchers.Main.immediate) {
                activeCaptures--
                if (activeCaptures == 0) {
                    if (!resumed) stopCamera() else if (restartAfterCapture) restartCamera()
                    if (covered) applyCovered()
                }
                _capturing.value = activeCaptures
            }
        }
    }

    private fun beginSeries(smooth: Boolean) {
        val held = _manualExposure.value
        val inf = info
        if (held == null || inf == null || _status.value != CameraStatus.READY || !resumed) {
            // Nothing has begun yet, so there is no series to end: only what was held for it.
            releaseSeries()
            _message.value = tr("The series did not start: try again")
            return
        }
        val raw = interval.settings.value.format.isRaw
        // One way up for the whole series, however the tripod is touched.
        val degrees = deviceDegrees
        var iso = held.iso.toFloat()
        val camera = IntervalCamera(
            capture = { file ->
                val result = seriesFrame(file, raw, degrees).result
                val ns = result.get(CaptureResult.SENSOR_EXPOSURE_TIME) ?: _manualExposure.value?.exposureNs ?: 0L
                iso = isoOf(result).takeIf { it > 0f } ?: iso
                ExposureRamp.Exposure(ns / 1e9, iso.toDouble())
            },
            offset = { live?.stats?.key?.takeIf { it > 0f }?.let { log2(it.toDouble()) } },
            expose = { e -> _manualExposure.value?.let { applyManual(it.withShutter((e.seconds * 1e9).toLong()).withIso(e.iso.roundToInt())) } },
            start = ExposureRamp.Exposure(held.exposureNs / 1e9, held.iso.toDouble()),
            isoRange = held.isoRange.first.toDouble()..held.isoRange.last.toDouble(),
            secondsRange = held.exposureRangeNs.first / 1e9..held.exposureRangeNs.last / 1e9,
        )
        val s = current
        val zoom = if (s.zoomMode == ZoomMode.ZOOM) _zoom.value else 1f
        val first = SeriesFirst(
            settings = s, platform = platform, developEv = held.developEv, captureEv = held.capturedEv,
            meter = meterArea().let { if (it is MeterArea.Spot) it.turned(degrees) else it }.zoomed(zoom),
            matchKey = live?.let { it.stats.key * 2f.pow(-it.captureEv) }, digitalZoom = zoom, white = _manualWhite.value,
            cameraId = inf.physicalId ?: inf.openId, iso = held.iso.toFloat(),
        )
        interval.onFirstFrame = { file, id -> describeSeries(id, file, first) }
        interval.onEnd = ::seriesEnded
        try {
            interval.start(camera, smooth)
            interval.run.value?.let { run -> _sessionSeries.update { it + run.id } }
        } catch (e: Exception) {
            Log.w(TAG, "series start", e)
            _message.value = tr("Could not start the series: %s", e.message ?: e.javaClass.simpleName)
            releaseSeries()
        }
    }

    /** The person's own stop, after the question. */
    fun stopSeries() {
        val run = interval.run.value ?: return
        endSeries(if (run.planned == null) IntervalEnd.DONE else IntervalEnd.STOPPED)
    }

    /** Ends the series, whatever stage it is at; nothing without one. */
    private fun endSeries(end: IntervalEnd) {
        seriesJob?.let {
            it.cancel()
            seriesJob = null
            _seriesStarting.value = false
            releaseSeries()
            // Not one frame yet, so no series to report: only that it never began.
            if (end != IntervalEnd.STOPPED) _seriesNote.value = SeriesNote(tr("The series did not start: try again"), true, null)
        }
        interval.stop(end)
    }

    private fun seriesEnded(m: TimelapseManifest?, end: IntervalEnd) {
        releaseSeries()
        // Begun before the lock screen camera was opened: its cover and editor wait in the gallery until the phone is unlocked.
        if (m != null && _sessionOnlyGallery.value && m.id !in _sessionSeries.value) return
        if (m == null) {
            _seriesNote.value = SeriesNote(tr("Not one frame was taken: the series is not kept"), true, null)
            return
        }
        _lastSeries.value = m.id
        val frames = IntervalText.frames(m.frameCount)
        val clip = IntervalForecast.clock(IntervalForecast.clipSeconds(m.frameCount))
        val text = when (end) {
            IntervalEnd.DONE, IntervalEnd.STOPPED -> tr("Series done: %s, a clip of %s. It is in the RawBoy gallery.", frames, clip)
            IntervalEnd.SPACE -> tr("Almost no space left. The series has ended, %s kept.", frames)
            IntervalEnd.HEAT -> tr("The phone got too hot. The series has ended, %s kept.", frames)
            IntervalEnd.BATTERY -> tr("The battery is almost empty. The series has ended, %s kept.", frames)
            IntervalEnd.INTERRUPTED -> tr("The series was interrupted. %s kept: a clip can be made of them.", frames)
        }
        _seriesNote.value = SeriesNote(text, end != IntervalEnd.DONE && end != IntervalEnd.STOPPED, m.id)
    }

    fun closeSeriesNote() {
        _seriesNote.value = null
    }

    /** The camera meters, focuses and balances white by itself again, as it did before the series. */
    private fun releaseSeries() {
        controller.setSeriesHold(false)
        val held = seriesHeld ?: return
        seriesHeld = null
        held.exposureEv?.let {
            releaseManualExposure()
            setExposure(it)
            // AE LOCK meters again and locks, as after a lens switch: the light may have changed over the series.
            if (held.aeLock) relockFrames = RELOCK_AFTER_FRAMES
        }
        if (held.white) setWhiteBalanceLock(false)
        if (!held.focus && _focusPoint.value != null) releaseFocus()
    }

    /** The develop, size and cover of a series, from its first frame. Goes on when the camera is left. */
    private fun describeSeries(id: String, file: File, first: SeriesFirst) {
        val look = LookPick.of(first.settings).text
        ShotSaver.scope.launch(Dispatchers.Default) {
            try {
                val found = SeriesDevelop.of(app, file, first)
                withContext(Dispatchers.Main) {
                    interval.describe(id) {
                        it.copy(width = found.width, height = found.height, series = it.series?.copy(shot = found.shot, context = found.context, look = look))
                    }
                }
                interval.store.load(id)?.let { m -> SeriesSource.of(app, interval.store, m)?.use { it.writeCover() } }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                // The editor works it out from the frame when it is opened.
                Log.w(TAG, "series develop", e)
            }
        }
    }

    private val _doubleMode = MutableStateFlow(false)

    /** Double exposure (two shots on one picture), a PHOTO switch beside Film and B&W; never remembered, off at launch. */
    val doubleMode = _doubleMode.asStateFlow()

    /** Double exposure applies now: not in Easy or Street mode, which have no double exposures. */
    private fun doubleModeOn(): Boolean = _doubleMode.value && !_videoMode.value && !isStreetActive && !_settings.value.easy

    /**
     * The double exposure's first shot as the viewfinder saw it: its 512 px linear copy at the shutter (the units of the
     * viewfinder's pass 1) and how it was framed ([DoubleExposurePreview.View]); null when no first shot is held (or the
     * viewfinder had no frame to copy).
     */
    private class DoubleHeld(val image: PreviewImage, val id: Int, val view: DoubleExposurePreview.View)

    @Volatile
    private var doubleHeld: DoubleHeld? = null
    private var doubleHeldIds = 0

    private val _doublePreview = MutableStateFlow<ViewfinderRenderer.HeldFrame?>(null)

    /**
     * What the viewfinder blends into the live picture while the second shot is framed: the held first shot, laid as the
     * merge will lay it (Mix, Lighten, Screen, or Darken), so the viewfinder shows the photo to come. Null otherwise.
     */
    val doublePreview = _doublePreview.asStateFlow()

    /**
     * Brings [doublePreview] up to date: the held shot, the blend, and where it sits for the phone's rotation and lens now.
     * Called when any of them may have changed (a held or dropped shot, the blend, each live copy for the rotation).
     */
    private fun refreshDoublePreview() {
        val held = doubleHeld
        val f = _frame.value
        if (held == null || f == null || !doubleModeOn() || !controller.doubleFirstHeld.value) {
            _doublePreview.value = null
            return
        }
        val settings = current
        val now = DoubleExposurePreview.View(f.fullWidth, f.fullHeight, deviceDegrees, flip = f.mirror && !settings.mirrorSelfie)
        val map = DoubleExposurePreview.uvMap(held.view, now)
        val blend = settings.doubleExposureBlend.heldBlend
        val last = _doublePreview.value
        if (last != null && last.imageId == held.id && last.blend == blend && last.uvMap.contentEquals(map)) return
        _doublePreview.value = ViewfinderRenderer.HeldFrame(held.image, held.id, blend, map)
    }

    /** The double exposure holds a first shot: the next shutter press takes the second. */
    val doubleFirstHeld = controller.doubleFirstHeld

    /** One of the double exposure's two shots is being taken: the shutter waits for it, and the mode can't change meanwhile. */
    private var doubleBusy = false

    private val _videoSink = MutableStateFlow<VideoSink?>(null)

    /** The encoder's surface while recording; the viewfinder draws into it. */
    val videoSink = _videoSink.asStateFlow()

    private val _recordingMs = MutableStateFlow<Long?>(null)

    /** Elapsed recording time, null when not recording. */
    val recordingMs = _recordingMs.asStateFlow()

    private val _videoSaving = MutableStateFlow<String?>(null)

    /**
     * What the app is doing after Stop (finishing the file, motion data, Gallery), null when idle. The recorder drains its
     * encoder and closes the file before [recordingMs] clears, which takes seconds on a long take: the screen shows this
     * meanwhile instead of a stop button that looks frozen.
     */
    val videoSaving = _videoSaving.asStateFlow()

    private var recorder: VideoRecorder? = null
    private val videoProbeStore = PrefsVideoProbeStore(application)

    private val _recordableViewfinder = MutableStateFlow(VideoProbe(videoProbeStore, VideoProbe.buildKey(application)).recordableViewfinder())

    /**
     * Whether the viewfinder is made with a recordable RGBA config ([VideoVariant.RECORDABLE_VIEWFINDER]); a change
     * makes the view again (the camera restarts on its new surface).
     */
    val recordableViewfinder = _recordableViewfinder.asStateFlow()
    private var recordingJob: Job? = null
    private var audioGranted = false

    // ---- RAW video (VideoCaptureEngine.RAW): the RAW_SENSOR stream developed and recorded by the engine ----

    private val rawFallbackStore = PrefsRawVideoFallbackStore(application)
    private val videoBuildKey by lazy { VideoProbe.buildKey(app) }

    private val _recordingScreenFps = MutableStateFlow(0)

    /**
     * While a RAW take records: the viewfinder's frame cap ([VideoCaptureEngines.screenFps], never under 12), so the
     * recorder's GPU work comes first; 0 = no cap.
     */
    val recordingScreenFps = _recordingScreenFps.asStateFlow()

    private val _recordingScreenScale = MutableStateFlow(1f)

    /** The viewfinder's resolution as a fraction of the screen's: under 1 only while a RAW take records ([VideoCaptureEngines.screenScale]). */
    val recordingScreenScale = _recordingScreenScale.asStateFlow()

    /** The RAW video take being recorded, or null (the ISP path's is [recorder]). */
    private var rawTake: RawVideoTake? = null

    private val _videoEngine = MutableStateFlow<VideoEngineChoice?>(null)

    /** How video mode records on the current lens (RAW or the ISP, and why); null outside video mode. */
    val videoEngine = _videoEngine.asStateFlow()

    /** Lenses told this process that they fell back to the ISP (the note is shown once per lens). */
    private val toldFallback = mutableSetOf<String>()

    /** The key RAW video failures are remembered under: side and lens label. */
    private fun rawLensKey(inf: CameraController.Info) = "${if (inf.isFront) "front" else "back"} ${inf.label}"

    /** RAW or ISP for [inf] ([VideoCaptureEngines.choose]). */
    private fun rawVideoChoice(inf: CameraController.Info): VideoEngineChoice {
        val c = inf.characteristics
        val ranges = c.get(android.hardware.camera2.CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES)
            ?.map { it.lower to it.upper }.orEmpty()
        val minFrameNs = if (inf.raw && !inf.hiRes) runCatching {
            c.get(android.hardware.camera2.CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
                ?.getOutputMinFrameDuration(android.graphics.ImageFormat.RAW_SENSOR, inf.rawSize)
        }.getOrNull() ?: 0L else 0L
        val memory = android.app.ActivityManager.MemoryInfo().also { info ->
            app.getSystemService(android.app.ActivityManager::class.java)?.getMemoryInfo(info)
        }.totalMem
        val facts = RawVideoFacts(
            raw = inf.raw,
            hiRes = inf.hiRes,
            fps30 = RawVideoFormat.supportsFps(ranges, minFrameNs, 30),
            fps24 = RawVideoFormat.supportsFps(ranges, minFrameNs, 24),
            hardwareEncoder = LiveRawVideoRecorder.queryHardwareEncoders().any,
            totalMemoryBytes = memory,
            allowed = platform.preview.rawVideo || current.rawVideoUntested,
        )
        val failure = rawFallbackStore.read().failureOf(videoBuildKey, rawLensKey(inf))
        return VideoCaptureEngines.choose(facts, failure, DebugProbe.videoDebug(app)?.engine)
    }

    /** Records that RAW video failed on [inf] and notifies the user once per lens (no session restart). */
    private fun recordRawVideoFallback(inf: CameraController.Info, failure: RawVideoFailure) {
        val key = rawLensKey(inf)
        rawFallbackStore.write(rawFallbackStore.read().with(videoBuildKey, key, failure))
        Log.w(TAG, "RawBoyVideo: RAW video on $key falls back to the ISP (${failure.label})")
        if (toldFallback.add(key)) _message.value = tr("Using standard video on this lens")
    }

    /**
     * RAW video failed on the current lens (camera thread or recorder start): remembered for this build and lens,
     * a recording in progress is stopped and kept, and video restarts through the ISP. Said once per lens.
     */
    private fun onRawVideoFailed(failure: RawVideoFailure) {
        val inf = info ?: return
        recordRawVideoFallback(inf, failure)
        if (rawTake != null) stopRecording(failure = tr("Recording stopped: %s", tr("RAW video failed on this lens")))
        if (_videoMode.value) syncVideoSession()
    }

    private var stopRequested = false

    fun onAudioPermission(granted: Boolean) {
        audioGranted = granted
        if (!granted) _message.value = tr("No microphone access: videos will have no sound")
    }

    fun hasAudioPermission() = audioGranted

    fun setVideoMode(on: Boolean) {
        if (_recordingMs.value != null || _longExposing.value || seriesBusy() || selfTimerJob != null || doubleBusy) return
        _videoMode.value = on
        if (on) {
            _longMode.value = false
            _doubleMode.value = false
            discardDoubleExposure()
            leaveSeriesMode()
        }
        if (!on) {
            setVideoTorch(false)
            // Video keeps continuous EV; photos take thirds. Through change() so the snapped value is saved too.
            val snapped = CameraSettings.snapExposure(_settings.value.exposureEv)
            if (snapped != _settings.value.exposureEv) change { it.copy(exposureEv = snapped) }
        }
        if (current.flatVideo) setExposureLock(false) // flat video changes exposure compensation
        controller.setExposureBias(exposureBias(current))
        controller.setVideoFps(activeVideoFps())
        applyStabilization()
        syncRawRing()
        syncManual()
        syncVideoSession()
    }

    /**
     * Photo (false) or LONG (true), the third choice of the mode switch. LONG leaves video mode; flash and ISO/shutter by
     * hand wait while it is on (both are held for when it's off again).
     */
    fun setLongMode(on: Boolean) {
        if (_recordingMs.value != null || _longExposing.value || seriesBusy() || selfTimerJob != null || doubleBusy) return
        if (on && _videoMode.value) setVideoMode(false)
        if (on) setSeriesMode(false)
        if (on && _doubleMode.value) {
            _doubleMode.value = false
            discardDoubleExposure()
        }
        if (_longMode.value == on) return
        _longMode.value = on
        syncRawRing()
        syncManual()
    }

    /**
     * Double exposure off or on (a PHOTO switch): two shots laid over each other in one photo. The first press holds a raw and
     * blends it into the viewfinder as the merge will (Mix, Lighten, Screen, or Darken), the second takes its own and saves
     * both as one. Leaves video and LONG mode; flash and ISO/shutter by hand wait while it is on. Leaving it
     * lets go of a held first shot.
     */
    fun setDoubleMode(on: Boolean) {
        if (_recordingMs.value != null || _longExposing.value || seriesBusy() || selfTimerJob != null || doubleBusy) return
        if (on && _videoMode.value) setVideoMode(false)
        if (on && _longMode.value) setLongMode(false)
        if (on) setSeriesMode(false)
        if (!on) discardDoubleExposure()
        if (_doubleMode.value == on) return
        _doubleMode.value = on
        syncRawRing()
        syncManual()
    }

    /** Double exposure off (null), or on with [blend] (Mix, Lighten, Screen, or Darken). */
    fun setDoubleExposure(blend: DoubleExposureBlend?) {
        if (blend == null) {
            setDoubleMode(false)
            return
        }
        change { it.copy(doubleExposureBlend = blend) }
        setDoubleMode(true)
        refreshDoublePreview()
    }

    /** Lets go of the double exposure's held first shot (the capsule's ✕): the next press takes a new first shot. */
    fun discardDoubleExposure() {
        if (doubleBusy) return
        controller.discardDoubleFirst()
        doubleHeld = null
        refreshDoublePreview()
    }

    // ---- Video session capabilities, 4K, 10-bit, 24/30 fps, thermal watch ----

    private val _video4kAvailable = MutableStateFlow(false)

    /** Settings offers 4K video: a lens of this phone streams 4K at 30 fps and a hardware encoder takes 4K30. */
    val video4kAvailable = _video4kAvailable.asStateFlow()

    private val _videoTenBitAvailable = MutableStateFlow(false)

    /** Settings offers 10-bit video: a lens supports HLG10 capture and a hardware HEVC Main10 encoder exists. */
    val videoTenBitAvailable = _videoTenBitAvailable.asStateFlow()

    private val _video24fpsAvailable = MutableStateFlow(false)

    /** Active lens offers a locked 24 fps video frame rate (`[24, 24]`). */
    val video24fpsAvailable = _video24fpsAvailable.asStateFlow()

    private val _videoPreviewStabAvailable = MutableStateFlow(false)

    /** Active lens supports Camera2 hardware `PREVIEW_STABILIZATION` (EIS + OIS). */
    val videoPreviewStabAvailable = _videoPreviewStabAvailable.asStateFlow()

    private val _video16x9Stream = MutableStateFlow(false)

    /** True while the active video session already streams native 16:9 (no 4:3 framing mask needed). */
    val video16x9Stream = _video16x9Stream.asStateFlow()

    private val _thermalWarning = MutableStateFlow<String?>(null)

    /** Photo mode's heat pill text ([ThermalPolicy]); a recording's own warning wins over it. */
    private val _heatWarning = MutableStateFlow<String?>(null)

    /**
     * Non-null warning pill text when the phone gets hot: during a long take ([ThermalLadder]), else from photo mode's
     * heat rules ([app.rawboy.camera.capture.ThermalPolicy]).
     */
    val thermalWarning = combine(_thermalWarning, _heatWarning) { video, photo -> video ?: photo }
        .stateIn(viewModelScope, SharingStarted.Eagerly, null)

    private val _dimScreen = MutableStateFlow(false)

    /** True when [ThermalLadder] asks the activity to dim OLED brightness to protect a long recording. */
    val dimScreen = _dimScreen.asStateFlow()

    /** The video's frame rate on the active lens now (24 or 30): the manual panel's shutter angles count from it. */
    fun videoFrameRate(): Int = activeVideoFps()

    /** Effective video frame rate for the active lens (24 only when selected and offered, else 30). */
    private fun activeVideoFps(): Int =
        if (current.videoFps == VideoFps.FPS_24 && info?.supports24fps == true) 24 else 30

    /** Settings › Video › Resolution: 4K (docs/video-4k30.md). Not in the middle of a recording; video mode restarts the camera. */
    fun setVideo4k(on: Boolean) {
        if (_recordingMs.value != null) return
        change { it.copy(video4k = on) }
        syncVideoSession()
    }

    /** 24 or 30 fps video frame rate. Not in the middle of a recording. */
    fun setVideoFps(fps: VideoFps) {
        if (_recordingMs.value != null) return
        change { it.copy(videoFps = fps) }
        controller.setVideoFps(activeVideoFps())
        // RAW video: a new frame rate on the running session left the Pixel's AE converged 3 EV under (a fresh session
        // meters right), so the session starts again.
        if (_videoMode.value && controller.rawVideoSession && activeCaptures == 0) restartCamera()
    }

    /** Prefer 10-bit HLG10 capture + 10-bit HEVC Main10 encoding where supported. Not in the middle of a recording. */
    fun setVideoTenBit(on: Boolean) {
        if (_recordingMs.value != null) return
        change { it.copy(videoTenBit = on) }
        syncVideoSession()
    }

    /** Updates [video4kAvailable] and [videoTenBitAvailable] from discovered lenses (encoder checks run once off-main). */
    private fun updateVideoCapabilities(vararg extra: CameraController.Info) {
        val lenses = (lensesBySide?.values?.flatten().orEmpty() + _lenses.value + extra)
        // 4K from the ISP's 4K stream, or from RAW video on a sensor at least 3840 wide.
        if (!_video4kAvailable.value && lenses.any { it.uhdPreviewSize != null || (it.raw && !it.hiRes && it.rawSize.width >= 3840) }) {
            viewModelScope.launch(Dispatchers.Default) {
                if (Video4kFacts.hardwareEncoderTakes4k()) _video4kAvailable.value = true
            }
        }
        if (!_videoTenBitAvailable.value && lenses.any { it.supportsHlg10 }) {
            viewModelScope.launch(Dispatchers.Default) {
                if (VideoRecorder.hardwareHevcMain10Supported()) {
                    _videoTenBitAvailable.value = true
                    withContext(Dispatchers.Main) {
                        if (_videoMode.value && _recordingMs.value == null) syncVideoSession()
                    }
                }
            }
        }
    }

    /** Whether the 4K facts were logged in this process ([Video4kFacts]). */
    private var uhdFactsLogged = false

    /** Video mode should stream 4K: the setting (or the debug switch) is on and motion data (a 4:3 1080p recording) is off. */
    private fun uhdWanted(): Boolean {
        if (!_videoMode.value || current.videoMotionData) return false
        val on = current.video4k || DebugProbe.videoDebug(app)?.video4k == true
        if (on && !uhdFactsLogged) {
            uhdFactsLogged = true
            viewModelScope.launch(Dispatchers.Default) { runCatching { Video4kFacts.log(app) }.onFailure { Log.w(TAG, "4K facts", it) } }
        }
        return on
    }

    /** Whether the video session should ask Camera2 for 10-bit HLG10 on [inf]. */
    private fun hlg10Wanted(inf: CameraController.Info): Boolean =
        _videoMode.value && current.videoTenBit && inf.supportsHlg10 && _videoTenBitAvailable.value

    /**
     * Resolves the stream configuration for [inf]: in photo mode returns `(inf, video = false, uhd = false, hlg10 = false)`;
     * in video mode returns a dedicated video session (`TEMPLATE_RECORD`, no RAW/depth) with 4K 16:9, native 1080p 16:9,
     * or 4:3 full-frame (when motion data is on).
     */
    private data class SessionSpec(
        val stream: CameraController.Info,
        val video: Boolean,
        val uhd: Boolean,
        val hlg10: Boolean,
        /** RAW video ([VideoCaptureEngines]): the raw stream at the sensor's size; 4K is the take's output size. */
        val raw: Boolean = false,
    )

    private fun sessionSpecOf(inf: CameraController.Info): SessionSpec {
        if (!_videoMode.value) {
            _videoEngine.value = null
            if (seriesSessionKind(inf) != null) {
                // A lens that can't take the format keeps its own session: the shutter says so (seriesFormatMissing).
                inf.forSeries(jpeg = !interval.settings.value.format.isRaw)?.let { return SessionSpec(it, video = false, uhd = false, hlg10 = false) }
            }
            return SessionSpec(inf, video = false, uhd = false, hlg10 = false)
        }
        val choice = rawVideoChoice(inf)
        _videoEngine.value = choice
        if (choice.raw) return SessionSpec(inf, video = true, uhd = false, hlg10 = false, raw = true)
        val hlg = hlg10Wanted(inf)
        if (uhdWanted()) {
            val size4k = inf.uhdPreviewSize
            if (size4k != null) return SessionSpec(inf.withPreview(size4k), video = true, uhd = true, hlg10 = hlg)
            Log.i(TAG, "4K: ${inf.label} offers no 3840x2160 stream at 30 fps; recording 1080p")
            _message.value = tr("4K isn't available on this lens: recording 1080p")
        }
        // Motion data records the whole 4:3 frame so post-stabilization has vertical headroom for 16:9 crop.
        if (current.videoMotionData) return SessionSpec(inf, video = true, uhd = false, hlg10 = hlg)
        val size1080 = inf.video1080pSize
        return SessionSpec(if (size1080 != null) inf.withPreview(size1080) else inf, video = true, uhd = false, hlg10 = hlg)
    }

    /** Restarts the camera when entering/leaving video mode or changing 4K / 10-bit / 4:3 motion stream. */
    private fun syncVideoSession() {
        val inf = info ?: return
        if (surfaceTexture == null || _status.value != CameraStatus.READY) return
        val spec = sessionSpecOf(inf)
        val frameSize = _frame.value?.let { it.bufferWidth to it.bufferHeight }
        val targetSize = if (spec.raw) rawVideoFrame(inf, 0).let { it.bufferWidth to it.bufferHeight }
        else spec.stream.previewSize.width to spec.stream.previewSize.height
        val needsRestart = spec.video != controller.videoSession ||
            spec.raw != controller.rawVideoSession ||
            spec.uhd != controller.uhdSession ||
            (spec.video && spec.hlg10 != controller.hlg10Session && inf.supportsHlg10) ||
            (spec.video && frameSize != null && frameSize != targetSize)
        if (!needsRestart) return
        Log.i(TAG, "video session reconfigure: video=${spec.video} uhd=${spec.uhd} hlg10=${spec.hlg10} ${targetSize.first}x${targetSize.second}")
        if (activeCaptures == 0) restartCamera() else restartAfterCapture = true
    }

    private val _exposureLocked = MutableStateFlow(false)

    /** Exposure and white balance lock (AE/WB lock), available in photo and video modes, separate from focus lock. */
    val exposureLocked: StateFlow<Boolean> = _exposureLocked

    /** Live auto-develop exposure (EV) held while AE/WB lock is active so recomposing does not re-meter it. */
    @Volatile
    private var lockedExposureEv: Float? = null

    /** Video hardware AE compensation EV held at the moment AE lock was engaged (so locking doesn't jump exposure). */
    @Volatile
    private var lockedVideoBiasEv: Float = 0f

    fun setExposureLock(locked: Boolean) {
        if (locked && (isStreetActive || _settings.value.easy || activeManual() != null)) return
        // Locked or released by hand: no lock waits for a new lens any more.
        if (!relocking) relockFrames = null
        // The bias the develop cancelled just before locking (continuous EV, not the camera's rounded step), so the
        // picture doesn't jump by the sub-step remainder when the lock starts.
        lockedVideoBiasEv = if (locked && _videoMode.value) videoAppliedBiasEv(current, aeLocked = false) else 0f
        _exposureLocked.value = locked
        lockedExposureEv = if (locked) live?.auto?.exposure else null
        controller.setExposureLock(locked)
        if (_videoMode.value) {
            // Released: the camera gets what Exposure asked for meanwhile.
            controller.setExposureBias(exposureBias(current))
            easeVideoDigital()
            republish()
        }
    }

    // ---- Manual ISO, shutter and white balance (the manual panel; port of iOS ManualPanel) ----

    private val _manualExposure = MutableStateFlow<ManualExposure?>(null)

    /**
     * ISO and shutter set by hand, or null for auto. Kept across lens, selfie and photo/video switches (clamped to each
     * lens's range, [carryManualTo]); applied only where [manualAllowed].
     */
    val manualExposure = _manualExposure.asStateFlow()

    private val _manualWhite = MutableStateFlow<ManualWhite?>(null)

    /** White balance set by hand or locked (the develop's white), kept across every switch; null = the camera's own. */
    val manualWhite = _manualWhite.asStateFlow()

    private val _canSetExposure = MutableStateFlow(false)

    /** ISO and shutter can be set now ([manualAllowed]); otherwise the panel only shows them. */
    val canSetExposure = _canSetExposure.asStateFlow()

    /** What the readout and the manual panel show: the next photo's (or frame's) shutter and ISO, the white's kelvin. */
    data class Readout(
        val exposureNs: Long? = null,
        val iso: Int? = null,
        val kelvin: Float? = null,
        val isoRange: IntRange? = null,
        val exposureRangeNs: LongRange? = null,
        /**
         * Each frame's shutter in a merged burst: [exposureNs], except with the continuous RAW ring buffer, whose frames
         * are the preview's own (no still request, so no boost moved into time).
         */
        val burstFrameNs: Long? = null,
    )

    private val _readout = MutableStateFlow(Readout())
    val readout = _readout.asStateFlow()

    /**
     * Photo mode on a lens with RAW, no flash, not Street or Easy, or RAW video: where ISO and shutter by hand apply.
     * Video from the ISP has none.
     */
    private fun manualAllowed(): Boolean {
        val inf = info ?: return false
        val s = _settings.value
        if (_videoMode.value) return controller.rawVideoSession && !isStreetActive && !s.easy
        if (longModeOn() || doubleModeOn()) return false
        // A series holds the exposure on every lens (a finished photo is taken at exactly that), and never fires the flash.
        if (seriesModeOn()) return true
        val flashOn = s.flash != FlashMode.OFF && (inf.hasFlash || _screenFlashCamera.value)
        return !isStreetActive && !s.easy && inf.raw && !flashOn
    }

    /**
     * The shutter speeds ISO and shutter by hand may take on [inf]: in RAW video never longer than a frame
     * ([RawVideoFormat.maxExposureNs]), so every frame of the video is exposed.
     */
    private fun manualExposureRange(inf: CameraController.Info): LongRange? {
        val r = inf.exposureRangeNs ?: return null
        if (!(_videoMode.value && controller.rawVideoSession)) return r.lower..r.upper
        return r.lower..minOf(r.upper, RawVideoFormat.maxExposureNs(activeVideoFps())).coerceAtLeast(r.lower)
    }

    /** The held ISO and shutter where they apply now, else null (auto, or held for later). */
    private fun activeManual(): ManualExposure? = _manualExposure.value?.takeIf { manualAllowed() }

    /** Hands the held values to the camera and the develop after anything that changes whether they apply. */
    private fun syncManual() {
        _canSetExposure.value = manualAllowed()
        controller.setManualExposure(activeManual()?.exposure)
        republish()
    }

    /**
     * Takes ISO and shutter over from AE without changing the picture: the readout's values, the live develop's
     * exposure held ([ManualExposure.takeOver]); the Exposure setting ends (it is in the held values).
     */
    private fun takeOverExposure(): ManualExposure? {
        _manualExposure.value?.let { return it }
        if (!manualAllowed()) return null
        val inf = info ?: return null
        val isoR = inf.isoRange ?: return null
        val expR = manualExposureRange(inf) ?: return null
        val frame = controller.frames.value
        val metered = controller.meteredGain(frame) ?: return null
        val ev = current.exposureEv
        // A finished photo has no develop to make up what AE leaves to the phone's digital gain: a series of them takes it as ISO.
        val digital = if (seriesSession == SERIES_JPEG && frame != null) max(1f, frame.postRawBoost / controller.stillGain(frame)) else 1f
        val shown = if (_videoMode.value) {
            // RAW video: the frame's own time, its digital boost moved into the ISO (the develop makes up the rest).
            val f = frame?.takeIf { it.exposureNs > 0L && it.iso > 0f } ?: return null
            ExposureProgram.Exposure(f.exposureNs, (f.iso * f.postRawBoost).toInt())
        } else {
            val still = controller.stillExposure(ev, frame) ?: return null
            still.copy(iso = (still.iso * digital).roundToInt())
        }
        val autoEv = if (_videoMode.value) {
            val appliedBias = videoAppliedBiasEv(current)
            (gradedRawVideoBaseEv(current) ?: 0f) - appliedBias
        } else {
            (live?.auto?.exposure ?: return null) - log2(digital)
        }
        return ManualExposure.takeOver(shown, metered, autoEv, ev, isoR.lower..isoR.upper, expR)
    }

    private fun applyManual(m: ManualExposure) {
        if (_manualExposure.value == null) {
            if (_exposureLocked.value) setExposureLock(false)
            if (_settings.value.exposureEv != 0f) change { it.copy(exposureEv = 0f) }
        }
        if (_manualExposure.value == m) return
        _manualExposure.value = m
        syncManual()
        publishReadoutNow()
    }

    /** The ISO scale or a usual value: the shutter holds where it is. */
    fun setManualIso(iso: Int) {
        val m = takeOverExposure() ?: return
        applyManual(m.withIso(iso))
    }

    /** The shutter scale or a usual value: the ISO holds where it is. */
    fun setManualShutter(exposureNs: Long) {
        val m = takeOverExposure() ?: return
        applyManual(m.withShutter(exposureNs))
    }

    /** ISO and shutter back to AE. */
    fun releaseManualExposure() {
        if (_manualExposure.value == null) return
        _manualExposure.value = null
        syncManual()
        publishReadoutNow()
    }

    /** The WB scale: [kelvin] with the tint the white had (the auto one when the hand takes over). */
    fun setWhiteBalanceKelvin(kelvin: Float) {
        val tint = _manualWhite.value?.tint ?: live?.auto?.tint ?: return
        val white = ManualWhite(kelvin, tint)
        if (white == _manualWhite.value) return
        _manualWhite.value = white
        republish()
        publishReadoutNow()
    }

    /** WB LOCK: holds the white the develop shows now ([on]), or goes back to the camera's own. */
    fun setWhiteBalanceLock(on: Boolean) {
        if (!on) {
            if (_manualWhite.value == null) return
            _manualWhite.value = null
        } else {
            if (_manualWhite.value != null) return
            val auto = live?.auto ?: return
            _manualWhite.value = ManualWhite(auto.temperature, auto.tint)
        }
        republish()
        publishReadoutNow()
    }

    /** The readout's ✕: ISO, shutter, Exposure, AE LOCK and white balance all back to auto. */
    fun allToAuto() {
        releaseManualExposure()
        if (_settings.value.exposureEv != 0f) setExposure(0f)
        setExposureLock(false)
        setWhiteBalanceLock(false)
    }

    /** The lock chip's ✕: the focus lock, and AE LOCK with it (AE/AF LOCK). */
    fun releaseLocks() {
        releaseFocus()
        setExposureLock(false)
    }

    /**
     * A new lens or side: the wanted ISO and shutter at the nearest it takes, with a note when it can't take them. The
     * white needs nothing (it is the develop's).
     */
    private fun carryManualTo(inf: CameraController.Info) {
        val m = _manualExposure.value
        val isoR = inf.isoRange
        val expR = manualExposureRange(inf)
        if (m != null && isoR != null && expR != null) {
            m.moved(isoR.lower..isoR.upper, expR)?.let { moved ->
                _manualExposure.value = moved
                if (moved.isClamped && moved != m && inf.raw && !_videoMode.value) {
                    _message.value = tr("This camera can't do that: ISO %s, %s instead", moved.iso, InfoReadout.shutterText(moved.exposureNs))
                }
            }
        }
        syncManual()
    }

    private fun publishReadoutNow() {
        live?.let(::publishReadout)
    }

    /** The readout's values for the live develop [l] (photo mode: what the next photo gets). */
    private fun publishReadout(l: Live) {
        val inf = info
        val frame = controller.frames.value
        val manual = activeManual()
        val exposure = when {
            manual != null -> manual.exposure
            frame == null || frame.exposureNs <= 0L || frame.iso <= 0f -> null
            _videoMode.value -> ExposureProgram.Exposure(frame.exposureNs, frame.iso.toInt())
            else -> controller.stillExposure(current.exposureEv, frame)
        }
        _readout.value = Readout(
            exposureNs = exposure?.exposureNs,
            iso = exposure?.iso,
            kelvin = _manualWhite.value?.kelvin ?: l.auto.temperature,
            isoRange = inf?.isoRange?.let { it.lower..it.upper },
            exposureRangeNs = inf?.let(::manualExposureRange),
            burstFrameNs = if (manual == null && !_videoMode.value && zslBurstOn(current)) frame?.exposureNs?.takeIf { it > 0L } else exposure?.exposureNs,
        )
    }

    /** Analysed frames on a new lens before a carried AE LOCK locks again, or null when none waits. */
    private var relockFrames: Int? = null
    private var relocking = false

    /** AE LOCK carried over a lens or side switch: locks again once the new lens has metered a few frames. */
    private fun relockIfSettled() {
        val left = relockFrames ?: return
        if (left > 1) {
            relockFrames = left - 1
            return
        }
        relockFrames = null
        relocking = true
        try {
            setExposureLock(true)
        } finally {
            relocking = false
        }
    }

    /** Stabilization mode and OIS-sample stream are video mode's; photos leave the lens at its template default. */
    private fun applyStabilization() {
        controller.setVideoStabilization(if (_videoMode.value) current.videoStabilizationMode else null)
        controller.setMotionData(_videoMode.value && current.videoMotionData)
        updateMotionSensors()
    }

    /** The gyro and accelerometer for motion data, null without a gyroscope. */
    private val motionSensors by lazy { MotionSensors.create(app) }

    /**
     * Motion data's sensors run while video mode with motion data is on and the camera is in front, so a recording
     * starts with the gyro already running ([MotionSensors]); a recording still being written keeps them.
     */
    private fun updateMotionSensors() {
        val on = resumed && _videoMode.value && current.videoMotionData
        if (on) motionSensors?.start() else if (motion == null && rawTake?.motion == null) motionSensors?.takeIf { it.running }?.stop()
    }

    /** Enhanced stabilization's Saved files: the steadied video alone, or the original beside it. */
    fun setVideoSavedFiles(files: StabilizedFiles) = change { it.copy(videoSavedFiles = files) }

    /** Whether the video stays beside its stabilized copy (Saved files). */
    private fun keepOriginal(): Boolean = current.videoSavedFiles == StabilizedFiles.BOTH

    /** Level horizon roll with accelerometer during post-recording stabilization (Enhanced). */
    fun setVideoHorizonLock(on: Boolean) = change { it.copy(videoHorizonLock = on) }

    /** Rebuilds the camera session when the lens's hardware/dual-pixel depth stream turns on, off or changes. */
    private fun syncDepthStream(prev: CameraSettings, next: CameraSettings) {
        if (_recordingMs.value != null) return
        val inf = info
        val hadStream = inf?.takeIf { !it.hiRes }?.let {
            depthStream(prev)?.usable(it.hasHardwareDepth, controller.dualPixelUsable(it))
        }?.takeIf { it != DepthSource.AI }
        val wantsStream = inf?.takeIf { !it.hiRes }?.let {
            depthStream(next)?.usable(it.hasHardwareDepth, controller.dualPixelUsable(it))
        }?.takeIf { it != DepthSource.AI }
        controller.setCaptureDepth(depthStream(next))
        if (hadStream != wantsStream && surfaceTexture != null && _status.value == CameraStatus.READY) {
            if (activeCaptures == 0) restartCamera() else restartAfterCapture = true
        }
    }

    /** Experimental: save an upright depth map in the DNG file for portrait blur in RawBoy Pro. */
    fun setSaveDepth(on: Boolean) {
        val prev = _settings.value
        change { it.copy(saveDepth = on) }
        syncDepthStream(prev, _settings.value)
    }

    /** The active lens has a dual-pixel calibration ([app.rawboy.camera.depth.DepthCalibrationActivity]): its depth maps carry millimetres. */
    fun dualPixelCalibrated(): Boolean = info?.let { DualPixelCalibrations.get(app, it.physicalId ?: it.openId) } != null

    /** Experimental: where the saved depth map comes from ([DepthSource]). */
    fun setDepthSource(source: DepthSource) {
        val prev = _settings.value
        change { it.copy(depthSource = source) }
        syncDepthStream(prev, _settings.value)
    }

    /** Experimental, with [setSaveDepth]: blur the background of saved JPEGs from the depth map around the focused subject. */
    fun setDepthPortrait(on: Boolean) = change { it.copy(depthPortrait = on) }

    /** The FX panel's Portrait blur: Save depth map and Generate portrait in camera, on and off together. */
    fun setPortrait(on: Boolean) {
        val prev = _settings.value
        change { it.withPortrait(on) }
        syncDepthStream(prev, _settings.value)
    }

    init {
        // Entries left IS_PENDING by a save the process didn't finish (killed, crashed) clutter Storage cleanup; once per process.
        if (pendingSwept.compareAndSet(false, true)) {
            viewModelScope.launch(Dispatchers.IO) {
                runCatching { MediaStoreOutput.deleteStalePending(app.contentResolver) }
                    .onFailure { Log.w(TAG, "stale pending sweep", it) }
                // Series a crash left behind keep their frames as interrupted ones.
                runCatching { interval.store.removeUnfinished(IntervalRecorder.live) }.onFailure { Log.w(TAG, "unfinished series", it) }
                // Temporary raws of shots a killed process never developed: saved as they are, never lost.
                val recovered = runCatching {
                    UnsavedShots.adoptLeftovers(app) { ShotSaver.latestId == 0L && ShotSaver.pending.value == 0 }
                }.onFailure { Log.w(TAG, "unsaved leftovers", it) }.getOrDefault(0)
                if (recovered > 0) {
                    val saved = UnsavedShots.saveAll(app)
                    if (saved > 0) _message.value = tr("Recovered %s unsaved shots from last time", saved)
                }
            }
        }
        // A lens that turns out to refuse its dual-pixel stream next to the raw stops offering it.
        viewModelScope.launch { controller.dualPixelRefused.collect { info?.let { _dualPixelAvailable.value = controller.dualPixelUsable(it) } } }
        // A stabilized copy being rendered waits while a new video records: the recording gets the GPU and encoder.
        viewModelScope.launch { _recordingMs.collect { VideoStabilizer.recording = it != null } }
        viewModelScope.launch {
            gimbal.status.collect {
                if (it != Gimbal.Status.CONNECTED) return@collect
                _message.value = tr("Gimbal connected")
                // The trigger comes next: the models would take a moment to load then.
                subjectFinder.warmUp()
            }
        }
    }

    /** The recording's motion data ([MotionRecording]), with the recorder it belongs to. */
    private var motion: MotionRecording? = null
    private var motionFor: VideoRecorder? = null

    /** Not in the middle of a recording: the file's format is fixed when it starts. */
    fun setFlatVideo(on: Boolean) {
        if (_recordingMs.value == null) change { it.copy(flatVideo = on) }
    }

    /** Not in the middle of a recording: the file's bitrate is fixed when it starts. */
    fun setVideoQuality(quality: VideoQuality) {
        if (_recordingMs.value == null) change { it.copy(videoQuality = quality) }
    }

    fun setVideoStabilization(mode: VideoStabilizationMode) {
        if (_recordingMs.value != null) return
        if (mode != VideoStabilizationMode.OFF) lastStabilization = mode
        change { it.copy(videoStabilizationMode = mode) }
        applyStabilization()
        // Enhanced records the whole 4:3 frame: the viewfinder's picture changes with it.
        syncVideoSession()
    }

    /** Watches heat and battery while the torch is on ([TorchRules.mustBeOff]). */
    private var torchGuard: Job? = null

    /** The torch button (video mode): on or off, also mid-recording. Refused when the phone is hot or the battery low. */
    fun toggleVideoTorch() {
        if (!_videoMode.value || !_torchAvailable.value) return
        val on = !_videoTorch.value
        if (on) {
            torchOffReason()?.let {
                _message.value = tr(it.message)
                return
            }
        }
        setVideoTorch(on)
        _message.value = if (on) tr("Torch: on") else tr("Torch: off")
    }

    private fun setVideoTorch(on: Boolean) {
        if (_videoTorch.value == on) return
        _videoTorch.value = on
        controller.setVideoTorch(on)
        torchGuard?.cancel()
        torchGuard = if (on) viewModelScope.launch {
            while (true) {
                delay(TORCH_CHECK_MS)
                val why = torchOffReason() ?: continue
                Log.i(TAG, "video torch off: $why")
                setVideoTorch(false)
                _message.value = tr(why.message)
                break
            }
        } else null
    }

    /** Why the torch can't be on now (heat, low battery unplugged), or null. */
    private fun torchOffReason(): TorchRules.Off? {
        val power = app.getSystemService(PowerManager::class.java)
        val battery = app.getSystemService(BatteryManager::class.java)
        val thermal = runCatching { power.currentThermalStatus }.getOrDefault(-1)
        val level = runCatching { battery.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) }.getOrDefault(-1)
        val charging = runCatching { battery.isCharging }.getOrDefault(false)
        return TorchRules.mustBeOff(thermal, level, charging)
    }

    /** What the viewfinder's stabilization button turns back on: the last mode that wasn't Off. */
    private var lastStabilization = _settings.value.videoStabilizationMode
        .takeIf { it != VideoStabilizationMode.OFF } ?: VideoStabilizationMode.STANDARD

    /**
     * The viewfinder's stabilization button (video mode): Off, or back to the mode it was in (Standard by default;
     * Optical where the lens has no preview stabilization). Not while recording, with a short note of the new state.
     */
    fun toggleVideoStabilization() {
        if (_recordingMs.value != null) return
        val mode = current.videoStabilizationMode
        val next = when {
            mode != VideoStabilizationMode.OFF -> VideoStabilizationMode.OFF
            lastStabilization == VideoStabilizationMode.STANDARD && !_videoPreviewStabAvailable.value ->
                VideoStabilizationMode.OPTICAL
            else -> lastStabilization
        }
        setVideoStabilization(next)
        _message.value = if (next == VideoStabilizationMode.OFF) tr("Stabilization: off") else tr("Stabilization: on")
    }

    private fun toggleRecording() {
        // Recording, or still finding the way to record ([probing]): either way a press stops it.
        if (_recordingMs.value != null) stopRecording() else startRecording()
    }

    /** True while [VideoProbe] tries variants; a stop then waits for it ([stopRequested]). */
    private var probing = false

    private fun startRecording() {
        if (recorder != null || rawTake != null || _recordingMs.value != null) return
        if (controller.rawVideoSession) {
            startRawRecording()
            return
        }
        val debug = DebugProbe.videoDebug(app)
        // As photos do: the phone's own rotation, so a phone held sideways with auto-rotate off still records upright.
        val turns = debug?.turns ?: ((deviceDegrees / 90) % 4)
        val withAudio = audioGranted
        val flat = current.flatVideo
        val quality = current.videoQuality
        val uhd = controller.uhdSession
        val motionData = current.videoMotionData && !uhd
        val fps = activeVideoFps()
        val tenBit = current.videoTenBit && controller.hlg10Session
        val minFree = if (uhd) ThermalLadder.START_FREE_BYTES_4K else ThermalLadder.START_FREE_BYTES_1080P
        val freeBytes = VideoRecorder.availableStorageBytes(app)
        if (freeBytes != null && freeBytes < minFree) {
            _message.value = tr("Not enough storage space to record video")
            return
        }
        stopRequested = false
        _thermalWarning.value = null
        _dimScreen.value = false
        _recordingMs.value = 0
        recordingJob = viewModelScope.launch {
            val probe = videoProbe(debug)
            probing = true
            val result = try {
                probe.run(_recordableViewfinder.value) { variant ->
                    attemptRecording(variant, turns, withAudio, flat, quality, debug, motionData, uhd, fps, tenBit)
                }
            } catch (e: Exception) {
                probing = false
                // The file couldn't be made (not the encoder's doing).
                Log.w(TAG, "recording did not start", e)
                _message.value = tr("Could not start recording: %s", e.message)
                _recordingMs.value = null
                stopRequested = false
                return@launch
            } finally {
                probing = false
            }
            when (result) {
                is VideoProbe.Result.Recording -> watchRecording(result.recording)
                is VideoProbe.Result.NeedsViewfinder -> {
                    Log.i(TAG, "video: ${result.variant} needs a recordable viewfinder; making it again")
                    _recordingMs.value = null
                    _recordableViewfinder.value = true
                    _message.value = tr("Video is set up for this phone: the viewfinder restarts once. Press record again")
                }
                is VideoProbe.Result.AllFailed -> {
                    Log.w(TAG, "video: every variant failed: ${result.tries}")
                    _recordingMs.value = null
                    _message.value = tr("Video recording doesn't work on this phone (%s)", result.tries.joinToString { it.second.text })
                }
                VideoProbe.Result.Aborted -> {
                    _recordingMs.value = null
                    _message.value = if (stopRequested) tr("Nothing was recorded") else tr("Nothing was recorded: the camera sent no frames")
                }
            }
            stopRequested = false
        }
    }

    /** This phone's video probe; a debug override may narrow the variants. */
    private fun videoProbe(debug: VideoDebug?) =
        VideoProbe(videoProbeStore, VideoProbe.buildKey(app), debug?.order ?: VideoVariant.ORDER)

    /**
     * One try of [variant] for [VideoProbe]: starts a recorder, publishes its sink and waits for its first encoded
     * frame. If a 10-bit HEVC surface is rejected by the GPU driver, retries once in 8-bit before blaming [variant].
     */
    private suspend fun attemptRecording(
        variant: VideoVariant, turns: Int, withAudio: Boolean, flat: Boolean, quality: VideoQuality, debug: VideoDebug?,
        motionData: Boolean = false,
        uhd: Boolean = false,
        fps: Int = 30,
        tenBit: Boolean = false,
    ): VideoProbe.Attempt<VideoRecorder> {
        val first = attemptRecordingOnce(variant, turns, withAudio, flat, quality, debug, motionData, uhd, fps, tenBit)
        if (tenBit && first is VideoProbe.Attempt.Failed) {
            Log.w(TAG, "video: 10-bit attempt failed (${first.failure}); retrying $variant in 8-bit")
            return attemptRecordingOnce(variant, turns, withAudio, flat, quality, debug, motionData, uhd, fps, tenBit = false)
        }
        return first
    }

    private suspend fun attemptRecordingOnce(
        variant: VideoVariant, turns: Int, withAudio: Boolean, flat: Boolean, quality: VideoQuality, debug: VideoDebug?,
        motionData: Boolean,
        uhd: Boolean,
        fps: Int,
        tenBit: Boolean,
    ): VideoProbe.Attempt<VideoRecorder> {
        if (stopRequested) return VideoProbe.Attempt.Aborted
        val r = try {
            withContext(Dispatchers.IO) {
                VideoRecorder.create(
                    app, turns, withAudio, flat, variant, debug, quality,
                    fullFrame = motionData, uhd = uhd, fps = fps, tenBit = tenBit, shape = current.videoShape,
                )
            }
        } catch (e: NoEncoderException) {
            Log.w(TAG, "video: $variant has no encoder", e)
            return VideoProbe.Attempt.Failed(VideoFailure.NO_ENCODER)
        }
        recorder = r
        if (motionData) startMotion(r, turns, flat)
        _videoSink.value = r.sink
        while (true) {
            _recordingMs.value = r.elapsedMs
            if (stopRequested) {
                // Stop pressed before the encoder answered: keep what it has, but a try with no frame proves nothing.
                if (r.progress() == VideoProgress.Encoding) return VideoProbe.Attempt.Started(r)
                discard(r)
                return VideoProbe.Attempt.Aborted
            }
            when (val p = r.progress()) {
                VideoProgress.Encoding, is VideoProgress.Broken -> return VideoProbe.Attempt.Started(r)
                is VideoProgress.Failed -> {
                    Log.w(TAG, "video: $variant failed (${p.failure})")
                    discard(r)
                    return VideoProbe.Attempt.Failed(p.failure)
                }
                VideoProgress.NoCamera -> {
                    discard(r)
                    return VideoProbe.Attempt.Aborted
                }
                VideoProgress.Waiting -> delay(50)
            }
        }
    }

    /** Starts [r]'s motion data: sensors now, camera frames and encoded frames through the listeners. */
    private fun startMotion(r: VideoRecorder, turns: Int, flat: Boolean) {
        val lens = info ?: return
        val m = motionSensors?.let { sensors ->
            val dir = app.getExternalFilesDir("motion") ?: return@let null
            MotionRecording.start(
                app, sensors, java.io.File(dir, "${r.name}.motion"), r.name,
                MotionLens(
                    lens.label, lens.openId, lens.physicalId, lens.isFront, lens.sensorOrientation, lens.previewSize,
                    lens.previewCropX, lens.previewCropY, lens.characteristics,
                ),
                turns, r.sink.width, r.sink.height, flat,
                fps = r.fps, bitrate = r.videoBitrate, horizonLock = current.videoHorizonLock,
            )
        }
        if (m == null) {
            _message.value = tr("No motion data for this video (no gyroscope or no room)")
            return
        }
        motion = m
        motionFor = r
        controller.motionListener = m::onFrame
        r.onPresented = m::onEncoded
    }

    /** Detaches [r]'s motion data from the camera and the encoder and hands it over (null if it has none). */
    private fun endMotion(r: VideoRecorder): MotionRecording? {
        if (motionFor !== r) return null
        controller.motionListener = null
        r.onPresented = null
        return motion.also {
            motion = null
            motionFor = null
        }
    }

    /** Takes a recorder that recorded nothing down, then lets the viewfinder forget its sink. */
    private suspend fun discard(r: VideoRecorder) {
        endMotion(r)?.abort()
        withContext(Dispatchers.IO + NonCancellable) { r.discard() }
        if (recorder === r) recorder = null
        _videoSink.value = null
    }

    /** The timer while recording, thermal/battery/storage watch, and encoder health check. */
    private suspend fun watchRecording(r: VideoRecorder) {
        if (stopRequested) {
            stopRecording()
            return
        }
        val vitals = RecordingVitals(app, r)
        while (recorder === r) {
            _recordingMs.value = r.elapsedMs
            val action = vitals.tick()
            r.sink.screenStride = action.screenStride
            _dimScreen.value = action.dimScreen
            _thermalWarning.value = action.warning?.let { tr(it) }
            if (action.stopReason != null) {
                val reason = tr(action.stopReason)
                _message.value = reason
                Log.w(TAG, "video: safety stop (${action.stopReason})")
                stopRecording(failure = reason)
                return
            }
            val p = r.progress()
            if (p is VideoProgress.Broken) {
                val why = if (p.failure == VideoFailure.EGL_SURFACE) tr("the encoder's surface was lost") else tr("the video encoder failed")
                // Said now: saving what was recorded can take a few seconds with a dead encoder.
                _message.value = tr("Recording stopped: %s", why)
                Log.w(TAG, "video: ${r.variant} broke while recording (${p.failure}); stopping")
                stopRecording(failure = tr("Recording stopped: %s", why))
                return
            }
            delay(200)
        }
    }

    /**
     * Ends the recording and saves the file (on a worker thread); shows where it went. [failure]: why it stopped on
     * its own, shown instead of the usual message.
     */
    fun stopRecording(failure: String? = null) {
        if (_videoSaving.value != null) return // already stopped, the file is being finished
        rawTake?.let { take ->
            stopRawRecording(take, failure)
            return
        }
        if (rawStarting) {
            if (_recordingMs.value != null) stopRequested = true
            return
        }
        val r = recorder
        if (probing || r == null) {
            // Still starting up or finding the way to record: the start stops as soon as it has a recorder.
            if (_recordingMs.value != null) stopRequested = true
            return
        }
        recorder = null
        recordingJob = null
        _thermalWarning.value = null
        _dimScreen.value = false
        _videoSaving.value = tr("Finishing the video file…")
        viewModelScope.launch {
            try {
                val uri = withContext(Dispatchers.IO + NonCancellable) { r.stop() }
                // After the stop: the last frames' encoded times are in the motion file too.
                val m = endMotion(r)
                m?.let { mr ->
                    _videoSaving.value = tr("Writing motion data…")
                    withContext(Dispatchers.IO + NonCancellable) {
                        if (uri != null) mr.finish(r.startNs, r.clockOffsetNs.takeIf { it != Long.MIN_VALUE } ?: 0L) else mr.abort()
                    }
                }
                if (uri != null) {
                    _videoSaving.value = tr("Adding it to Gallery…")
                    _sessionGalleryUris.update { it + uri }
                    gallery.refresh(if (_sessionOnlyGallery.value) _sessionGalleryUris.value else null)
                    gallery.items.value.firstOrNull { it.primary.id == uri.toString() }?.let { item ->
                        gallery.loadThumbnail(item, sizePx = 160)?.let { bmp ->
                            _lastShot.value = LastShot(uri, bmp)
                        }
                    }
                }
                _videoSink.value = null
                _recordingMs.value = null
                _videoSaving.value = null
                applyStabilization() // a switch flipped during the recording takes effect now
                _message.value = when {
                    uri != null && failure != null -> tr("%s. Video saved to Movies/%s", failure, Edition.FOLDER)
                    uri != null && m != null && current.videoSavedFiles == StabilizedFiles.STABILIZED_ONLY -> tr("Video saved to Movies/%s; stabilizing it…", Edition.FOLDER)
                    uri != null && m != null -> tr("Video saved to Movies/%s; stabilizing a copy…", Edition.FOLDER)
                    uri != null -> tr("Video saved to Movies/%s", Edition.FOLDER)
                    failure != null -> failure
                    else -> tr("Nothing was recorded")
                }
                // Last, so a quick "can't be stabilized" can't be overwritten by the saved-video message above.
                if (uri != null && m != null) {
                    val keep = keepOriginal()
                    VideoStabilizer.enqueue(app, uri, r.name, m.file, platform.lenses.motionGain, keep) { text, savedUri ->
                        onStabilizedDone(text, savedUri, uri, dropped = !keep)
                    }
                }
            } finally {
                // Whatever failed above, the shutter must not stay locked.
                _videoSink.value = null
                _recordingMs.value = null
                _videoSaving.value = null
            }
        }
    }

    /** The viewfinder's frame while video mode records RAW: the binned raw, cropped to what the take records. */
    private fun rawVideoFrame(inf: CameraController.Info, gen: Int): ViewfinderRenderer.Frame {
        val crop = RawVideoTake.cropOf(inf, current.videoMotionData, uhd = false, shape = current.videoShape)
        val (cx, cy) = RawVideoFormat.cropFractions(crop, inf.rawSize.width, inf.rawSize.height, 0)
        controller.rawViewCrop = cx to cy
        val turned = inf.sensorOrientation % 180 != 0
        return ViewfinderRenderer.Frame(
            bufferWidth = (inf.rawSize.width * cx / 2f).toInt().coerceAtLeast(1),
            bufferHeight = (inf.rawSize.height * cy / 2f).toInt().coerceAtLeast(1),
            rotation = inf.sensorOrientation,
            // Upright size in raw pixels, as Info.viewfinderWidth/Height for the preview's crop.
            fullWidth = (if (turned) crop.height else crop.width).coerceAtLeast(1),
            fullHeight = (if (turned) crop.width else crop.height).coerceAtLeast(1),
            mirror = inf.isFront,
            raw = true,
            rawCropX = cx,
            rawCropY = cy,
            rawBoost = true,
            generation = gen,
        )
    }

    /** True while a RAW take's encoder comes up ([startRawRecording]); a stop then waits for it. */
    private var rawStarting = false

    /**
     * Starts a RAW video take ([RawVideoTake]): the encoder and its GL thread come up off the main thread, then the
     * camera's frames go to it. If none of the encoders starts, RAW video falls back to the ISP on this lens.
     */
    private fun startRawRecording() {
        val inf = info ?: return
        val s = current
        // Graded 4K from RAW took ~80 ms of GPU a frame on the Pixel 9 Pro (develop 56, linearize 12, copies 13) against
        // 33 at 30 fps and dropped 6 frames in 10: with the look, RAW video records 1080p; 4K only for Flat (no develop).
        val uhd = (s.video4k || DebugProbe.videoDebug(app)?.video4k == true) && !s.videoMotionData && s.flatVideo
        val minFree = if (uhd) ThermalLadder.START_FREE_BYTES_4K else ThermalLadder.START_FREE_BYTES_1080P
        val freeBytes = VideoRecorder.availableStorageBytes(app)
        if (freeBytes != null && freeBytes < minFree) {
            _message.value = tr("Not enough storage space to record video")
            return
        }
        val fix = if (s.geotag) location.current() else null
        // Experimental: noisy 4K from the 2x2 bin (decided once, as the take starts).
        // The take records the strength the noise asks for now, not a ramp caught halfway.
        // Republish whenever that moves the strength, down to 0 too: analysis pauses while recording, so a ramp
        // caught halfway would otherwise stay in the live develop for the whole take.
        val (gateOn, settled) = synchronized(noiseLock) {
            val before = noiseGate.strength
            noiseGate.settle()
            noiseGate.active to (noiseGate.strength != before)
        }
        if (settled) republish()
        val binned = uhd && s.binnedHighIso4k && gateOn
        if (binned) Log.i(TAG, "RAW video: 4K from the binned sensor (noise gate on)")
        val request = RawVideoTake.Request(
            info = inf,
            deviceDegrees = DebugProbe.videoDebug(app)?.turns?.let { it * 90 } ?: deviceDegrees,
            fps = activeVideoFps(),
            uhd = uhd,
            motionData = s.videoMotionData,
            flat = s.flatVideo,
            quality = s.videoQuality,
            withAudio = audioGranted,
            horizonLock = s.videoHorizonLock,
            location = fix?.let { it.latitude to it.longitude },
            binnedDemosaic = binned,
            viewfinder = rawFrames,
            flatGainEv = { activeManual()?.developEv ?: takeDigitalEv },
            zoom = { _zoom.value },
            shape = s.videoShape,
        )
        stopRequested = false
        rawStarting = true
        _thermalWarning.value = null
        _dimScreen.value = false
        _recordingMs.value = 0
        // Before the recorder's warm-up, which picks the first detail level by what the GPU has left.
        _recordingScreenScale.value = VideoCaptureEngines.screenScale(0)
        recordingJob = viewModelScope.launch {
            val take = try {
                withContext(Dispatchers.IO) {
                    RawVideoTake.start(app, request, { _shaderParams.value }, motionSensors.takeIf { request.motionData })
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Log.w(TAG, "RAW video did not start", e)
                null
            } finally {
                rawStarting = false
            }
            if (take == null) {
                _recordingMs.value = null
                _recordingScreenScale.value = 1f
                stopRequested = false
                onRawVideoFailed(RawVideoFailure.RECORDER_FAILED)
                return@launch
            }
            rawTake = take
            take.motion?.let { m -> controller.motionListener = m::onFrame }
            controller.rawVideoRecorder = take.recorder
            if (stopRequested) {
                stopRawRecording(take, null)
                return@launch
            }
            watchRawRecording(take)
        }
    }

    /** The timer, thermal/battery/storage watch and the recorder's health while a RAW take runs. */
    private suspend fun watchRawRecording(take: RawVideoTake) {
        val vitals = RecordingVitals(app, take)
        var dropped = 0
        var level = 0
        var calmTicks = 0
        while (rawTake === take) {
            _recordingMs.value = take.elapsedMs
            val action = vitals.tick()
            val stats = take.recorder.stats()
            val wanted = VideoCaptureEngines.sheddingLevel(action.screenStride, stats.queuedFrames, stats.droppedFrames - dropped)
            dropped = stats.droppedFrames
            // Steps back at once, forward only after ~3 s without trouble, so the screen doesn't flicker between rates.
            if (wanted >= level) {
                if (wanted > level) Log.i(TAG, "RAW video: viewfinder steps back to level $wanted (queued ${stats.queuedFrames}, dropped $dropped)")
                level = wanted
                calmTicks = 0
            } else if (++calmTicks >= 15) {
                level--
                calmTicks = 0
            }
            _recordingScreenFps.value = VideoCaptureEngines.screenFps(level, take.fps)
            _recordingScreenScale.value = VideoCaptureEngines.screenScale(level)
            _dimScreen.value = action.dimScreen
            _thermalWarning.value = action.warning?.let { tr(it) }
            if (action.stopReason != null) {
                val reason = tr(action.stopReason)
                _message.value = reason
                Log.w(TAG, "video: safety stop (${action.stopReason})")
                stopRawRecording(take, reason)
                return
            }
            if (take.failed) {
                val why = tr("Recording stopped: %s", tr("the video encoder failed"))
                _message.value = why
                stopRawRecording(take, why)
                return
            }
            delay(200)
        }
    }

    /** Ends a RAW take, saves it (on a worker thread) and says where it went, as [stopRecording] does for the ISP's. */
    private fun stopRawRecording(take: RawVideoTake, failure: String?) {
        if (rawTake !== take) return
        rawTake = null
        recordingJob = null
        _recordingScreenFps.value = 0
        _recordingScreenScale.value = 1f
        controller.rawVideoRecorder = null
        if (take.motion != null) controller.motionListener = null
        _thermalWarning.value = null
        _dimScreen.value = false
        _videoSaving.value = tr("Finishing the video file…")
        viewModelScope.launch {
            try {
                val result = withContext(Dispatchers.IO + NonCancellable) { take.stop() }
                val uri = result.uri?.takeIf { result.saved }
                val m = take.motion?.takeIf { uri != null && it.encodedFrames > 3 }
                if (uri != null) {
                    _videoSaving.value = tr("Adding it to Gallery…")
                    _sessionGalleryUris.update { it + uri }
                    gallery.refresh(if (_sessionOnlyGallery.value) _sessionGalleryUris.value else null)
                    gallery.items.value.firstOrNull { it.primary.id == uri.toString() }?.let { item ->
                        gallery.loadThumbnail(item, sizePx = 160)?.let { bmp -> _lastShot.value = LastShot(uri, bmp) }
                    }
                }
                _recordingMs.value = null
                _videoSaving.value = null
                updateMotionSensors()
                applyStabilization()
                _message.value = when {
                    uri != null && failure != null -> tr("%s. Video saved to Movies/%s", failure, Edition.FOLDER)
                    uri != null && m != null && current.videoSavedFiles == StabilizedFiles.STABILIZED_ONLY -> tr("Video saved to Movies/%s; stabilizing it…", Edition.FOLDER)
                    uri != null && m != null -> tr("Video saved to Movies/%s; stabilizing a copy…", Edition.FOLDER)
                    uri != null -> tr("Video saved to Movies/%s", Edition.FOLDER)
                    failure != null -> failure
                    else -> tr("Nothing was recorded")
                }
                if (uri != null && m != null) {
                    val keep = keepOriginal()
                    VideoStabilizer.enqueue(app, uri, take.name, m.file, platform.lenses.motionGain, keep) { text, savedUri ->
                        onStabilizedDone(text, savedUri, uri, dropped = !keep)
                    }
                }
            } finally {
                // Whatever failed above, the shutter must not stay locked.
                _recordingMs.value = null
                _videoSaving.value = null
            }
        }
    }

    /**
     * Refreshes Gallery, the shutter thumbnail and the lock-screen session's URIs once [VideoStabilizer] has saved
     * [savedUri], the steadied copy of [video] ([dropped]: the original was to go). The thumbnail moves to the copy only
     * while it still shows [video]: a photo taken during the render (7-10 s) stays the newest.
     */
    private fun onStabilizedDone(text: String, savedUri: Uri?, video: Uri, dropped: Boolean) {
        viewModelScope.launch {
            _message.value = text
            if (savedUri == null) return@launch
            // An empty copy keeps the original; it leaves the session list only if it is really gone.
            val gone = dropped && !exists(video)
            _sessionGalleryUris.update { set -> if (video in set) (if (gone) set - video else set) + savedUri else set }
            gallery.refresh(if (_sessionOnlyGallery.value) _sessionGalleryUris.value else null)
            if (_lastShot.value?.uri != video) return@launch
            gallery.items.value.firstOrNull { it.primary.id == savedUri.toString() }?.let { item ->
                gallery.loadThumbnail(item, sizePx = 160)?.let { bmp ->
                    if (_lastShot.value?.uri == video) _lastShot.value = LastShot(savedUri, bmp)
                }
            }
        }
    }

    /** True while [uri] still opens (a MediaStore item not deleted). */
    private suspend fun exists(uri: Uri): Boolean = withContext(Dispatchers.IO) {
        runCatching { app.contentResolver.openFileDescriptor(uri, "r")?.use { true } ?: false }.getOrDefault(false)
    }

    /** Gallery's "Stabilize": renders a stabilized copy again from the video and its `.motion` file (after a failure, or on demand). */
    fun stabilizeAgain(displayName: String, video: Uri, motion: java.io.File) {
        _message.value = tr("Stabilizing a copy…")
        // Asked for by hand: the video always stays.
        VideoStabilizer.enqueue(app, video, displayName.substringBeforeLast('.'), motion, platform.lenses.motionGain, keepOriginal = true) { text, savedUri ->
            onStabilizedDone(text, savedUri, video, dropped = false)
        }
    }

    private val _shutterEvents = MutableSharedFlow<Unit>(extraBufferCapacity = 4)
    val shutterEvents = _shutterEvents.asSharedFlow()

    private val shutterSound = ShutterSound()
    /** The phone's position while geotagging is on and the camera is in front. */
    private val location = LocationTracker(application)
    val hasLocationPermission: Boolean get() = location.hasPermission()
    /** The law here requires the shutter sound (Japan, Korea…): it plays whatever the setting says. */
    val shutterSoundRequired = ShutterSound.required()

    /** The settings or help sheet is open: the volume keys shouldn't take photos then. */
    @Volatile
    var settingsOpen = false

    /** Settings or the gallery covers the viewfinder ([setCovered]). */
    private var covered = false

    /**
     * Settings or the gallery opened or closed over the viewfinder: the camera's repeating preview stops while covered
     * ([CameraController.holdPreview]), never in the middle of a capture or a recording (both need its frames).
     */
    fun setCovered(on: Boolean) {
        covered = on
        applyCovered()
    }

    private fun applyCovered() {
        val hold = covered || _idleStage.value == IdlePolicy.Stage.SLEEP
        val held = hold && activeCaptures == 0 && _recordingMs.value == null && !seriesBusy()
        // A held (covered or sleeping) viewfinder never leaves the LED burning: stopRepeating alone may not put it out.
        if (held) setVideoTorch(false)
        controller.holdPreview(held)
    }

    // ---- Heat ([app.rawboy.camera.capture.ThermalPolicy]) ----

    private val thermal = ThermalMonitor(app, viewModelScope)

    private val _heat = MutableStateFlow(ThermalActions())

    /**
     * What photo mode does about heat now: SERIOUS a 24 fps, lighter viewfinder and the pill; CRITICAL the shots wait
     * as DNGs while the camera is on screen. Nominal while the camera is in the background.
     */
    val heat = _heat.asStateFlow()

    private fun startThermalWatch() {
        thermal.onChange = ::thermalChanged
        thermal.fakeLevel = DebugProbe.fakeThermal(app)
        thermal.start()
    }

    /** Off screen the camera makes no heat of its own: everything goes back to normal, and waiting shots develop. */
    private fun stopThermalWatch() {
        thermal.stop()
        applyHeat(ThermalActions())
    }

    private fun thermalChanged(actions: ThermalActions, events: List<ThermalEvent>) {
        val hadIndicator = _heat.value.indicator
        applyHeat(actions)
        if (hadIndicator && !actions.indicator && events.any { it is ThermalEvent.Cooled }) {
            _message.value = tr("The phone has cooled down")
        }
    }

    private fun applyHeat(actions: ThermalActions) {
        val before = _heat.value
        if (before == actions) return
        _heat.value = actions
        // A lost subject isn't searched for over the whole picture on a hot phone: each search costs tens of frames' work.
        tracker.saving = actions.level >= ThermalLevel.SERIOUS
        _heatWarning.value = when (actions.level) {
            ThermalLevel.SHUTDOWN -> tr("Phone is too hot: the camera may stop")
            ThermalLevel.CRITICAL -> tr("Phone is very hot: photos wait to be developed")
            else -> null
        }
        ShotSaver.setThermalHold(app, actions.pauseDevelop)
        if (before.lightPreview != actions.lightPreview) republish()
    }

    // ---- Idle ([IdlePolicy]) ----

    private val _idleStage = MutableStateFlow(IdlePolicy.Stage.ACTIVE)

    /** How far the camera has let go while nobody uses it: the activity dims and lets the screen sleep from it. */
    val idleStage = _idleStage.asStateFlow()

    private val idleClock = IdleClock(SystemClock.uptimeMillis())
    /** Set by [onUserActivity] from any thread; [updateIdle] hands it to [idleClock] on the main thread. */
    @Volatile
    private var lastActivityMs = SystemClock.uptimeMillis()
    private var appliedActivityMs = 0L
    private var tiltAnchor: Int? = null
    private var idleJob: Job? = null

    private val _tripod = MutableStateFlow(false)

    /** The Tripod switch: no idle stages until it is turned off or the camera is left (not saved). */
    val tripod = _tripod.asStateFlow()

    fun setTripod(on: Boolean) {
        _tripod.value = on
        onUserActivity()
    }

    @Volatile
    private var charging = false

    /** Plugging the charger in or out counts as use, and decides [CameraSettings.noSavingOnCharger]'s exemption. */
    private val chargerReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            charging = intent.action == Intent.ACTION_POWER_CONNECTED
            onUserActivity()
        }
    }
    private var chargerRegistered = false

    /** A touch, a key, the phone moving or the charger plugged in or out: the camera is in use. Any thread. */
    fun onUserActivity() {
        lastActivityMs = SystemClock.uptimeMillis()
        if (_idleStage.value != IdlePolicy.Stage.ACTIVE) viewModelScope.launch { updateIdle() }
    }

    private fun startIdleWatch() {
        lastActivityMs = SystemClock.uptimeMillis()
        tiltAnchor = null
        // Plugged in, even while the phone holds the battery at a limit (status "not charging").
        charging = (app.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            ?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0) != 0
        if (!chargerRegistered) {
            val filter = IntentFilter(Intent.ACTION_POWER_CONNECTED).apply { addAction(Intent.ACTION_POWER_DISCONNECTED) }
            ContextCompat.registerReceiver(app, chargerReceiver, filter, ContextCompat.RECEIVER_NOT_EXPORTED)
            chargerRegistered = true
        }
        idleJob?.cancel()
        idleJob = viewModelScope.launch {
            while (isActive) {
                updateIdle()
                delay(IDLE_TICK_MS)
            }
        }
    }

    private fun stopIdleWatch() {
        idleJob?.cancel()
        idleJob = null
        if (chargerRegistered) {
            runCatching { app.unregisterReceiver(chargerReceiver) }
            chargerRegistered = false
        }
        // Tripod lasts until the camera is left.
        _tripod.value = false
        lastActivityMs = SystemClock.uptimeMillis()
        controller.setRawRingIdle(false)
        if (_idleStage.value != IdlePolicy.Stage.ACTIVE) {
            _idleStage.value = IdlePolicy.Stage.ACTIVE
            applyCovered()
        }
    }

    private val power by lazy { app.getSystemService(PowerManager::class.java) }

    private fun updateIdle() {
        val activity = lastActivityMs
        if (activity != appliedActivityMs) {
            appliedActivityMs = activity
            idleClock.activity(activity)
        }
        val busy = _recordingMs.value != null || activeCaptures > 0 || _selfTimerLeft.value != null || _longExposing.value || seriesBusy()
        val inputs = IdlePolicy.Inputs(
            busy = busy,
            tripod = _tripod.value,
            charging = charging,
            noSavingOnCharger = _settings.value.noSavingOnCharger,
            // SEVERE (iOS's serious), as iOS since #671: a Pixel reaches LIGHT and MODERATE in ordinary use.
            warm = runCatching { power.currentThermalStatus >= PowerManager.THERMAL_STATUS_SEVERE }.getOrDefault(false),
            powerSave = runCatching { power.isPowerSaveMode }.getOrDefault(false),
        )
        val result = idleClock.evaluate(SystemClock.uptimeMillis(), inputs)
        // No message when heat lifts the charger's exemption (as on iOS): a warm phone is ordinary use.
        val stage = result.stage
        controller.setRawRingIdle(stage >= IdlePolicy.Stage.RING_IDLE)
        if (stage != _idleStage.value) {
            Log.d(TAG, "idle: $stage (charging=$charging, hurried=${inputs.hurried})")
            _idleStage.value = stage
            applyCovered()
        }
    }

    private var info: CameraController.Info? = null
    private var surfaceTexture: SurfaceTexture? = null
    private var hasPermission = false
    private var resumed = false
    private var startJob: Job? = null

    /** Device rotation (degrees clockwise from portrait), for the photo's orientation. */
    @Volatile
    var deviceDegrees = 0

    private val _tilt = MutableStateFlow<Float?>(null)
    private val tiltFilter = TiltFilter()

    /**
     * How far the phone is turned clockwise from upright portrait (continuous degrees, unwrapped across 360°), for the
     * level line; null while the phone lies flat (no usable direction) or the level is off.
     */
    val tilt = _tilt.asStateFlow()

    /** From the activity's orientation sensor: [degrees] is the device's turn clockwise from portrait, 0..359, or null when flat. */
    fun onTilt(degrees: Int?) {
        // The phone moving counts as use ([IdlePolicy]); flat on a table the angle is unknown, i.e. still.
        if (degrees != null) {
            val anchor = tiltAnchor
            if (anchor == null || IdlePolicy.moved(anchor, degrees)) {
                tiltAnchor = degrees
                if (anchor != null) onUserActivity()
            }
        }
        if (degrees == null || !current.showLevel) {
            tiltFilter.reset()
            _tilt.value = null
            return
        }
        _tilt.value = tiltFilter.update(degrees)
    }

    /**
     * The latest analysed viewfinder frame; [scale] and [neutralFloor]: the gain it was drawn with and its frame's
     * neutral floor; [shadowLift]: the backlight lift the live develop adds (eased; 0 where the preview has its own);
     * [captureEv]: the AE compensation [auto] took back out of the frame (see [LiveExposure]). [blended]: the copy has the
     * double exposure's held first shot blended in ([doublePreview]): metered as the merge will be, but not the scene alone,
     * so it calibrates nothing.
     */
    private class Live(
        val base: ViewfinderBase, val stats: SceneStats, val defaults: DevelopParams, val auto: DevelopParams,
        val scale: Float = 1f, val neutralFloor: Float = 1f, val shadowLift: Float = 0f, val captureEv: Float = 0f,
        val blended: Boolean = false,
    )

    /** The viewfinder's gain hasn't been set from a frame of the lens started last ([ViewfinderGain]). */
    private var scaleFromStart = true

    /** Whether a long exposure was running at the last viewfinder gain (onViewfinderBase). */
    private var wasExposing = false

    @Volatile
    private var live: Live? = null
    private var liveJob: Job? = null

    /** Background full lens discovery started after a fast cached open reaches READY. */
    private var backgroundLensJob: Job? = null

    init {
        GlProgramCache.init(app.cacheDir)
        DebugProbe.init(app)
        TuningData.init(app)
        ShotSaver.attachView()
        // DNGs still waiting for the charger (a job lost with an app update or cleared data gets scheduled again).
        viewModelScope.launch(Dispatchers.IO) { DngCompressQueue.schedule(app) }
        controller.rawFrames = rawFrames
        controller.onRawVideoFallback = { failure -> viewModelScope.launch(Dispatchers.Main) { onRawVideoFailed(failure) } }
        controller.setRawViewfinder(rawViewfinderOn(_settings.value))
        syncRawRing()
        syncSnapFocus()
        // Only start eager full multi-camera discovery if we don't have a cached fast-start lens entry. Never before the
        // camera permission: Android leaves the colour matrices out until then, and the raw viewfinder, which needs them,
        // showed nothing until the app was started again.
        val target = _settings.value
        val maxRes = target.effectiveFor(isStreetActive).maxRes
        val mayReadLenses = ContextCompat.checkSelfPermission(app, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
        if (mayReadLenses && FastLensCache.load(app, target.front, target.lens, maxRes, nonRaw) == null) {
            lensPrefetch = viewModelScope.async(Dispatchers.Default) { discoverLenses(maxRes) }
        }
        viewModelScope.launch(Dispatchers.Main.immediate) {
            lowLight.collect { syncRawRing(it) }
        }
        viewModelScope.launch(Dispatchers.Main.immediate) {
            ShotSaver.calibrations.collect { cal ->
                _settings.value = when (cal) {
                    is Calibration.PreviewScale -> _settings.value.let { it.copy(previewScales = it.previewScales + (cal.lensKey to cal.scale)) }
                    is Calibration.FlashGuide -> _settings.value.let { it.copy(flashGuides = it.flashGuides + (cal.key to cal.guide)) }
                }
                republish()
            }
        }
        viewModelScope.launch(Dispatchers.Main.immediate) {
            ShotSaver.errors.collect { _message.value = it }
        }
    }

    /**
     * Called early from `CameraActivity.onCreate` / `onNewIntent` before Compose and EGL finish initializing:
     * configures the ephemeral Street session, preopens the cached camera device in parallel with UI inflation,
     * and preloads the active film/LUT asset into RAM so frame 2 develops without disk I/O.
     */
    fun prewarm(hasCameraPermission: Boolean) {
        preloadActiveLook()
        if (!hasCameraPermission || info != null) return
        val s = _settings.value
        val maxRes = s.effectiveFor(isStreetActive).maxRes
        val cached = FastLensCache.load(app, s.front, s.lens, maxRes, nonRaw)
            ?: FastLensCache.load(app, false, "W", maxRes, nonRaw)
        if (cached != null) {
            controller.preopen(cached.targetOpenId)
        } else if (lensPrefetch == null && lensesBySide == null) {
            lensPrefetch = viewModelScope.async(Dispatchers.Default) { discoverLenses(maxRes) }
        }
    }

    /** Loads the active look's film stock or LUT into [ShotSaver]'s memory cache off the main thread. */
    private fun preloadActiveLook() {
        val s = current
        val look = s.look
        viewModelScope.launch(Dispatchers.IO) {
            look.film?.let { runCatching { ShotSaver.loadFilm(app, it) } }
            look.lutId?.let { runCatching { ShotSaver.loadLut(app, it) } }
            scheduleNeighborPreload(s)
        }
    }

    /**
     * Warms the immediate next and previous stocks/looks around [s]'s active pick after a short settle delay so
     * swiping the viewfinder switches without disk/parse latency while never competing with startup or active loads.
     */
    private fun scheduleNeighborPreload(s: CameraSettings) {
        neighborPreloadJob?.cancel()
        if (s.easy || isStreetActive) return
        val neighbors = Looks.neighbors(s.activeLooks, s.look.id)
        if (neighbors.isEmpty()) return
        neighborPreloadJob = viewModelScope.launch(Dispatchers.IO) {
            delay(NEIGHBOR_PRELOAD_DELAY_MS)
            for (look in neighbors) {
                if (!isActive) return@launch
                look.film?.let { runCatching { ShotSaver.loadFilm(app, it) } }
                look.lutId?.let { runCatching { ShotSaver.loadLut(app, it) } }
            }
        }
    }
    private var neighborPreloadJob: Job? = null

    /**
     * Activates or clears the ephemeral Street session (e.g. power-button double-press or Street shortcut) without
     * mutating [CameraSettings.street]. Returns whether Street mode is now active.
     */
    fun setStreetSession(on: Boolean): Boolean {
        val wasActive = isStreetActive
        if (_streetSession.value == on) return wasActive
        val prev = current
        _streetSession.value = on
        val nowActive = isStreetActive
        if (wasActive != nowActive) applyStreetTransition(prev, current, nowActive)
        return nowActive
    }

    /** Leaves Street mode for the full camera (clears both ephemeral launch session and persistent toggle). */
    fun exitStreetMode() {
        val prev = current
        val wasActive = isStreetActive
        _streetSession.value = false
        if (_settings.value.street) {
            change { it.copy(street = false) }
        }
        if (wasActive && !isStreetActive) {
            applyStreetTransition(prev, current, nowActive = false)
        }
    }

    /** True once a camera has opened in this ViewModel instance (distinguishes cold vs warm power launches). */
    private var hasOpenedCamera = false

    private val _photoLaunches = MutableStateFlow(0)

    /** Counts the double presses of the power button: each closes Settings and the gallery, left open from before. */
    val photoLaunches = _photoLaunches.asStateFlow()
    private var photoLaunch: Job? = null

    /**
     * A double press of the power button always opens the camera ready to take a photo: a camera still in memory was in
     * whatever mode it was left in, so the first press of the shutter recorded a video. A recording or a long exposure
     * that is still being finished keeps its mode until it is done.
     */
    fun openForPhoto() {
        cancelSelfTimer()
        _photoLaunches.value++
        photoLaunch?.cancel()
        photoLaunch = viewModelScope.launch {
            combine(_recordingMs, _longExposing, _seriesStarting, interval.run) { recording, exposing, starting, run ->
                recording == null && !exposing && !starting && run == null
            }.first { it }
            if (_videoMode.value) setVideoMode(false)
            if (_longMode.value) setLongMode(false)
            setSeriesMode(false)
        }
    }

    /**
     * Applies [CameraSettings.powerLaunchCamera] when RawBoy Camera is opened via a power-button double press
     * (`STILL_IMAGE_CAMERA` / `STILL_IMAGE_CAMERA_SECURE`): defaults to back `W`, opens the user's selected camera/lens,
     * or keeps/restores the last opened camera. Called before [prewarm] so cold starts fast-open the right lens.
     */
    fun applyPowerLaunchCamera() {
        val choice = _settings.value.powerLaunchCamera
        if (choice is PowerLaunchCamera.Last) {
            // Cold start: restore the last opened camera even if `rememberLast` is off. Warm starts keep the active lens.
            if (!hasOpenedCamera) {
                val (lastFront, lastLens) = CameraSettingsStore.lastCamera(app)
                if (_settings.value.front != lastFront || _settings.value.lens != lastLens) {
                    _settings.value = _settings.value.copy(front = lastFront, lens = lastLens)
                }
            }
            return
        }
        val target = choice as PowerLaunchCamera.Lens
        if (_settings.value.front != target.front || _settings.value.lens != target.lens) {
            _settings.value = _settings.value.copy(front = target.front, lens = target.lens)
        }
        val currentInfo = info
        if (currentInfo != null && currentInfo.isFront == target.front && currentInfo.label == target.lens) return
        val sides = lensesBySide
        if (sides != null) {
            val effectiveFront = target.front && sides[true].orEmpty().isNotEmpty()
            val all = sides[effectiveFront].orEmpty()
            val resolved = all.firstOrNull { it.label == target.lens }
                ?: all.firstOrNull { it.label == "W" }
                ?: all.firstOrNull()
            if (resolved != null) {
                if (_settings.value.front != resolved.isFront || _settings.value.lens != resolved.label) {
                    _settings.value = _settings.value.copy(front = resolved.isFront, lens = resolved.label)
                }
                _lenses.value = all
                if (resolved !== currentInfo) {
                    info = resolved
                    publishLensCapabilities(resolved)
                    setExposureLock(false)
                    stopTracking(clearPoint = true)
                    _dragPoint.value = null
                    live = null
                    clearQr()
                    _shaderParams.value = null
                    if (resumed && surfaceTexture != null) {
                        if (activeCaptures == 0) restartCamera() else restartAfterCapture = true
                    }
                }
                return
            }
        }
        if (currentInfo != null) {
            info = null
            setExposureLock(false)
            stopTracking(clearPoint = true)
            _dragPoint.value = null
            live = null
            clearQr()
            _shaderParams.value = null
            if (resumed && surfaceTexture != null) {
                if (activeCaptures == 0) restartCamera() else restartAfterCapture = true
            }
        }
    }

    private fun applyStreetTransition(prev: CameraSettings, next: CameraSettings, nowActive: Boolean) {
        if (nowActive) {
            if (_videoMode.value && _recordingMs.value == null) {
                _videoMode.value = false
                setVideoTorch(false)
            }
            setExposureLock(false)
        }
        if (prev.activeSelfTimer > 0 && next.activeSelfTimer == 0) cancelSelfTimer()
        if (prev.trackFocus && !next.trackFocus && _tracking.value) _focusPoint.value?.let { (x, y) -> focusAt(x, y) }
        if (nowActive) endTrackingIfNotAllowed()
        if (!next.showHistogram) _histogram.value = null
        if (!next.scanQr) clearQr()
        if (prev.videoMotionData != next.videoMotionData) applyStabilization()
        controller.setExposureBias(exposureBias(next))
        controller.setRawViewfinder(rawViewfinderOn(_settings.value))
        syncRawRing()
        syncSnapFocus()
        preloadActiveLook()
        republish()
        if (prev.maxRes != next.maxRes) {
            lensesBySide = null
            lensPrefetch = null
            info = null
            live = null
            _shaderParams.value = null
        }
        val needsRestart = prev.maxRes != next.maxRes ||
            prev.rawViewfinder != next.rawViewfinder ||
            (prev.saveDepth != next.saveDepth || prev.depthSource != next.depthSource)
        if (needsRestart && surfaceTexture != null && _status.value == CameraStatus.READY) {
            if (activeCaptures == 0) restartCamera() else restartAfterCapture = true
        }
    }

    // ---- Camera lifecycle ----

    fun onPermission(granted: Boolean) {
        hasPermission = granted
        if (!granted) _status.value = CameraStatus.NEEDS_PERMISSION
        startIfReady()
    }

    fun onResume() {
        resumed = true
        ShotSaver.onScreen = true
        startIdleWatch()
        startThermalWatch()
        updateMotionSensors()
        // Location access taken away in the system settings: geotagging can't work, so it shows as off.
        if (_settings.value.geotag && !location.hasPermission()) {
            change { it.copy(geotag = false) }
            _message.value = tr("Geotagging turned off: no location access")
        }
        updateLocation()
        updateGimbal()
        startIfReady()
        retryUnsaved(quiet = true)
    }

    /**
     * Saves again the shots waiting in UnsavedShots (the status line's Retry; also on every return to the camera,
     * [quiet]: no message unless something was saved).
     */
    fun retryUnsaved(quiet: Boolean = false) {
        viewModelScope.launch(Dispatchers.IO) {
            if (quiet) UnsavedShots.refresh(app)
            if (quiet && UnsavedShots.count.value == 0) return@launch
            val saved = UnsavedShots.saveAll(app)
            val left = UnsavedShots.count.value
            when {
                left > 0 -> if (!quiet) _message.value = tr("Still could not save %s shots: check free space", left)
                saved > 0 -> _message.value = tr("Saved %s unsaved shots", saved)
            }
        }
    }

    fun onPause() {
        resumed = false
        updateGimbal()
        ShotSaver.onScreen = false
        stopIdleWatch()
        stopThermalWatch()
        clearQueuedShutter()
        ShotSaver.flushStreetPacing()
        cancelSelfTimer()
        stopRecording() // a recording never carries on in the background
        endSeries(IntervalEnd.INTERRUPTED) // nor does a series: no camera there. Its frames are kept
        setVideoTorch(false) // nor does the torch
        updateMotionSensors() // a recording still finishing keeps them until it is written
        updateLocation()
        // The process may be killed in the background: write settings still waiting for a slider to rest.
        if (saveJob?.isActive == true) {
            saveJob?.cancel()
            CameraSettingsStore.save(app, _settings.value)
        }
        // Defer closing Camera2 until an in-flight capture has read its raw (e.g. locking right after the shutter).
        if (activeCaptures == 0) stopCamera()
    }

    private fun clearQueuedShutter() {
        queuedShutterAt = 0L
        _shutterQueued.value = false
    }

    private fun stopCamera() {
        restartAfterCapture = false
        clearQueuedShutter()
        startJob?.cancel()
        startJob = null
        controller.stop() // also ends focus and AE/WB locks
        setExposureLock(false)
        stopTracking(clearPoint = true)
        _dragPoint.value = null
        clearQr()
        if (hasPermission) _status.value = CameraStatus.OPENING
    }

    private fun restartCamera() {
        // The restarted camera would meter every frame by itself, and the video would flicker.
        endSeries(IntervalEnd.INTERRUPTED)
        restartAfterCapture = false
        startJob?.cancel()
        startJob = null
        // Keep the live viewfinder visible during lens switches instead of flashing a loading spinner.
        if (hasPermission && !hasOpenedCamera) _status.value = CameraStatus.OPENING
        startIfReady()
    }

    /** The viewfinder's (new) camera texture; called whenever its GL context is created. */
    fun onSurfaceTexture(st: SurfaceTexture) {
        StartupTrace.mark("surfaceCreated")
        viewModelScope.launch {
            surfaceTexture = st
            if (activeCaptures == 0) restartCamera() else restartAfterCapture = true
        }
    }

    private fun startIfReady() {
        val st = surfaceTexture ?: return
        if (!hasPermission || !resumed || startJob != null) return
        if (!hasOpenedCamera) _status.value = CameraStatus.OPENING
        startJob = viewModelScope.launch {
            try {
                val eff = current
                val maxRes = sessionMaxRes(eff)
                var usedFastCache: FastLensEntry? = null
                var inf = info
                if (inf == null && lensesBySide == null) {
                    val cached = FastLensCache.load(app, _settings.value.front, _settings.value.lens, maxRes, nonRaw)
                        ?: FastLensCache.load(app, false, "W", maxRes, nonRaw)
                    if (cached != null) {
                        val hydrated = withContext(Dispatchers.Default) { controller.fastInfo(cached) }
                        if (hydrated != null) {
                            usedFastCache = cached
                            inf = hydrated
                            info = hydrated
                            if (_lenses.value.isEmpty()) _lenses.value = listOf(hydrated)
                        }
                    }
                }
                if (inf == null) {
                    inf = resolveLensFromDiscovery(maxRes)
                }
                publishLensCapabilities(inf)
                controller.setCaptureDepth(depthStream(_settings.value))
                controller.setExposureBias(exposureBias(eff))
                controller.setVideoFps(activeVideoFps())
                controller.setRawViewfinder(rawViewfinderOn(_settings.value))
                syncRawRing()
                syncSnapFocus()
                applyStabilization()
                suspend fun startWithRawFallback(
                    target: CameraController.Info,
                    knownPhysical: Boolean?,
                ): Pair<SessionSpec, Boolean> {
                    val s = sessionSpecOf(target)
                    return try {
                        val phys = controller.start(
                            s.stream, st,
                            knownPhysicalFromLogical = knownPhysical,
                            uhd = s.uhd, video = s.video, hlg10 = s.hlg10, rawVideo = s.raw,
                        )
                        s to phys
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        if (!s.raw) throw e
                        Log.w(TAG, "${target.label}: RAW video session failed, ISP video instead", e)
                        recordRawVideoFallback(target, RawVideoFailure.SESSION_FAILED)
                        val ispSpec = sessionSpecOf(target)
                        val phys = controller.start(
                            ispSpec.stream, st,
                            knownPhysicalFromLogical = knownPhysical,
                            uhd = ispSpec.uhd, video = ispSpec.video, hlg10 = ispSpec.hlg10, rawVideo = false,
                        )
                        ispSpec to phys
                    }
                }
                var spec: SessionSpec
                val physicalFromLogical = try {
                    val (startedSpec, phys) = startWithRawFallback(inf, usedFastCache?.physicalFromLogical)
                    spec = startedSpec
                    phys
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    if (usedFastCache == null) throw e
                    // Cached camera IDs went stale: clear cache and fall back cleanly to full lens discovery.
                    Log.w(TAG, "fast-start open failed; falling back to full lens discovery", e)
                    FastLensCache.clear(app)
                    usedFastCache = null
                    info = null
                    val discovered = resolveLensFromDiscovery(maxRes)
                    inf = discovered
                    publishLensCapabilities(discovered)
                    controller.setCaptureDepth(depthStream(_settings.value))
                    controller.setVideoFps(activeVideoFps())
                    val (startedSpec, phys) = startWithRawFallback(discovered, null)
                    spec = startedSpec
                    phys
                }
                if (inf.physicalId != null) {
                    FastLensCache.updatePhysicalStream(app, inf, maxRes, physicalFromLogical, nonRaw)
                }
                // Refresh AE bias now that controller.hlg10Session reflects whether HLG10 actually took (10-bit Flat = 0 EV).
                if (controller.videoSession) controller.setExposureBias(exposureBias(eff))
                scaleFromStart = true
                val gen = ++frameGeneration
                rawFrames.clear(gen)
                // The viewfinder follows the stream actually started (4K 16:9, 1080p 16:9, or 4:3).
                val streamed = if (controller.videoSession || spec.stream !== inf) spec.stream else inf
                seriesSession = if (controller.videoSession) null else seriesSessionKind(inf)
                val hlg10 = controller.hlg10Session
                _video16x9Stream.value = controller.videoSession && (
                    if (controller.rawVideoSession) !current.videoMotionData
                    else streamed.previewSize.width * 9 == streamed.previewSize.height * 16
                    )
                _frame.value = if (controller.rawVideoSession) rawVideoFrame(inf, gen)
                else if (controller.rawViewfinderStreams(streamed)) ViewfinderRenderer.Frame(
                    // Prototype: the raw stream, binned 2x2 and cropped to the preview's aspect as the ISP's preview is.
                    bufferWidth = (streamed.rawSize.width * streamed.previewCropX / 2f).toInt().coerceAtLeast(1),
                    bufferHeight = (streamed.rawSize.height * streamed.previewCropY / 2f).toInt().coerceAtLeast(1),
                    rotation = streamed.sensorOrientation,
                    fullWidth = streamed.viewfinderWidth,
                    fullHeight = streamed.viewfinderHeight,
                    mirror = streamed.isFront,
                    raw = true,
                    rawCropX = streamed.previewCropX,
                    rawCropY = streamed.previewCropY,
                    generation = gen,
                ) else ViewfinderRenderer.Frame(
                    bufferWidth = streamed.previewSize.width,
                    bufferHeight = streamed.previewSize.height,
                    rotation = inf.sensorOrientation,
                    fullWidth = streamed.viewfinderWidth,
                    fullHeight = streamed.viewfinderHeight,
                    gamma = inf.previewGamma,
                    linearToe = controller.previewLinearToe(inf),
                    // HLG10 carries calibrated BT.2100 scene-linear headroom; SDR uses the learned ISP calibration.
                    scale = if (hlg10) VideoTransferMath.HLG_RAW_SCALE
                    else _settings.value.previewScale(inf.hiRes) *
                        if (platform.preview.level == PreviewLevel.STILL_WHITE_BALANCED) neutralFloor(controller.frames.value) else 1f,
                    mirror = inf.isFront,
                    hlg10 = hlg10,
                    generation = gen,
                )
                pendingSwitchZoom?.let { z ->
                    pendingSwitchZoom = null
                    _zoom.value = z
                }
                _hiRes.value = inf.hiRes || (shotMaxRes(eff) && controller.supportsPerRequestMaxRes && inf.maxResSize != null)
                _status.value = CameraStatus.READY
                hasOpenedCamera = true
                if (live != null) republish()
                StartupTrace.mark("cameraReady", "${inf.label} cached=${usedFastCache != null}")
                if (inf.isFront != _settings.value.front || inf.label != _settings.value.lens) {
                    _settings.value = _settings.value.copy(front = inf.isFront, lens = inf.label)
                }
                CameraSettingsStore.saveLastCamera(app, inf.isFront, inf.label)
                // If the user pressed shutter / volume while the camera was opening, fire once the first frame arrives.
                if (queuedShutterAt != 0L) {
                    withTimeoutOrNull(EARLY_SHUTTER_FRAME_WAIT_MS) { controller.frames.first { it != null } }
                    val age = SystemClock.uptimeMillis() - queuedShutterAt
                    clearQueuedShutter()
                    if (resumed && _status.value == CameraStatus.READY && age in 0..EARLY_SHUTTER_EXPIRY_MS) {
                        StartupTrace.mark("shutterFiredFromQueue", "wait=${age}ms")
                        shootNow()
                    }
                }
                if (usedFastCache != null && lensesBySide == null) {
                    refreshLensesInBackground(maxRes, inf)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Log.w(TAG, "camera start", e)
                _message.value = tr("Camera: %s", e.message ?: e.javaClass.simpleName)
                _status.value = CameraStatus.FAILED
                endSeries(IntervalEnd.INTERRUPTED)
                clearQueuedShutter()
                startJob = null
            }
        }
    }

    private suspend fun resolveLensFromDiscovery(maxRes: Boolean): CameraController.Info {
        val prefetch = lensPrefetch
        lensPrefetch = null
        val sides = lensesBySide ?: (prefetch?.let { runCatching { it.await() }.getOrNull() }
            ?: withContext(Dispatchers.Default) { discoverLenses(maxRes) }).also {
            lensesBySide = it
            FastLensCache.saveAll(app, it, maxRes, nonRaw)
            StartupTrace.mark("lensDiscoveryDone", "sync")
        }
        publishAvailablePowerLenses(sides)
        _frontAvailable.value = sides[true].orEmpty().isNotEmpty()
        if (sides[false].orEmpty().isEmpty()) throw java.io.IOException("No back camera with RAW support")
        // The saved side may have no RAW (or another phone): fall back to the back cameras.
        val front = _settings.value.front && _frontAvailable.value
        val all = sides.getValue(front)
        _lenses.value = all
        _maxResMp.value = sides.values.flatten().mapNotNull { it.maxResSize }
            .maxOfOrNull { Math.round(it.width.toLong() * it.height / 1e6f) } ?: 0
        if (front != _settings.value.front) change { it.copy(front = front) }
        val chosen = (all.firstOrNull { it.label == _settings.value.lens } ?: all.firstOrNull { it.label == "W" } ?: all.first()).also { info = it }
        updateZoomPresets(all)
        return chosen
    }

    private fun publishLensCapabilities(inf: CameraController.Info) {
        updateVideoCapabilities(inf)
        _video24fpsAvailable.value = inf.supports24fps
        _videoPreviewStabAvailable.value = inf.supportsPreviewStabilization
        _screenFlashCamera.value = inf.isFront && !inf.hasFlash
        _flashAvailable.value = inf.hasFlash || _screenFlashCamera.value
        _torchAvailable.value = controller.hasTorch(inf)
        if (!_torchAvailable.value) setVideoTorch(false)
        _hiRes.value = inf.hiRes
        _jpegLens.value = !inf.raw
        _hardwareDepthAvailable.value = inf.hasHardwareDepth
        _dualPixelAvailable.value = controller.dualPixelUsable(inf)
        _canSnapFocus.value = inf.canFocus
        _focusCalibrated.value = inf.focusCalibrated
        carryManualTo(inf)
    }

    /**
     * Runs full multi-camera discovery after a fast cached launch is already streaming, populating the other lens
     * buttons, selfie toggle, max-res MP, depth capabilities, and refreshing [FastLensCache].
     */
    private fun refreshLensesInBackground(maxRes: Boolean, opened: CameraController.Info) {
        if (backgroundLensJob?.isActive == true) return
        backgroundLensJob = viewModelScope.launch(Dispatchers.Default) {
            val listedNonRaw = nonRaw
            val sides = runCatching { discoverLenses(maxRes) }.getOrNull() ?: return@launch
            FastLensCache.saveAll(app, sides, maxRes, listedNonRaw)
            StartupTrace.mark("lensDiscoveryDone", "background")
            withContext(Dispatchers.Main) {
                if (sessionMaxRes(current) != maxRes || nonRaw != listedNonRaw) return@withContext
                lensesBySide = sides
                publishAvailablePowerLenses(sides)
                _frontAvailable.value = sides[true].orEmpty().isNotEmpty()
                val all = sides[opened.isFront].orEmpty()
                if (all.isNotEmpty()) {
                    _lenses.value = all
                    updateZoomPresets(all)
                }
                _maxResMp.value = sides.values.flatten().mapNotNull { it.maxResSize }
                    .maxOfOrNull { Math.round(it.width.toLong() * it.height / 1e6f) } ?: 0
                val full = all.firstOrNull { it.name == opened.name }
                if (full != null && info === opened) {
                    info = full
                    publishLensCapabilities(full)
                    // If depth capture was enabled and the fast-open skipped the depth probe, attach it on next restart.
                    if (depthStream(_settings.value) != null && (full.hasHardwareDepth || controller.dualPixelUsable(full))) {
                        controller.setCaptureDepth(depthStream(_settings.value))
                        if (activeCaptures == 0) restartCamera() else restartAfterCapture = true
                    }
                }
            }
        }
    }

    private val _zoom = MutableStateFlow(1f)

    /** Per-lens digital zoom of the viewfinder, `>= 1` (the centre 1/zoom of the active lens's frame; not saved between launches). */
    val zoom = _zoom.asStateFlow()

    private val _displayZoom = MutableStateFlow(1f)

    /** Unified zoom factor relative to W (`1.0`), shown in `ZoomMode.ZOOM`. */
    val displayZoom = _displayZoom.asStateFlow()

    private val _zoomPresets = MutableStateFlow<List<ZoomPolicy.Preset>>(emptyList())

    /** Preset pills for `ZoomMode.ZOOM` (`0.5`, `1`, `2`, `5`...). */
    val zoomPresets = _zoomPresets.asStateFlow()

    /** True when zoomed in on a 48/50 MP sensor in good light (`digitalZoom >= 1.4x`), auto-engaging max-res RAW. */
    private var zoomWantsHiRes = false

    /** Monotonic session generation passed to `ViewfinderRenderer.Frame` and `rawFrames.clear` for atomic lens swaps. */
    private var frameGeneration = 0

    /** Digital zoom to apply atomically once the next lens's session starts (so the old lens never snaps FOV). */
    private var pendingSwitchZoom: Float? = null

    /** True when the next still should be captured at maximum resolution (48/50 MP). */
    private fun shotMaxRes(eff: CameraSettings = current): Boolean =
        eff.maxRes || (zoomWantsHiRes && eff.zoomMode == ZoomMode.ZOOM && !_videoMode.value && !lowLight.value)

    /**
     * True when the camera session itself must be opened in dedicated maximum-resolution mode: either Settings › 50 MP
     * is on, or zoom wants 50 MP on a phone whose HAL refused dual default + max-res RAW streams in one session.
     */
    private fun sessionMaxRes(eff: CameraSettings = current): Boolean =
        eff.maxRes || (zoomWantsHiRes && !controller.supportsPerRequestMaxRes && eff.zoomMode == ZoomMode.ZOOM && !_videoMode.value && !lowLight.value)

    private fun lensFactor(lens: CameraController.Info, all: List<CameraController.Info>): Float {
        val wideFocal = all.firstOrNull { it.label == "W" }?.calibratedFocal
            ?: all.minByOrNull { kotlin.math.abs(it.equivalentFocal - 26f) }?.calibratedFocal
            ?: lens.calibratedFocal
        return if (wideFocal > 0f) (lens.calibratedFocal / wideFocal).coerceAtLeast(0.4f) else 1f
    }

    private fun zoomLenses(all: List<CameraController.Info> = _lenses.value): List<ZoomPolicy.Lens> {
        val canHiResNow = !_videoMode.value && !lowLight.value
        return all.map { l ->
            ZoomPolicy.Lens(
                id = l.label,
                factor = lensFactor(l, all),
                fNumber = l.fNumber,
                sensorAreaMm2 = l.sensorAreaMm2,
                maxPixels = l.maxPhotoPixels,
                supportsHiResCrop = canHiResNow && l.raw && l.maxResSize != null,
            )
        }
    }

    private fun updateZoomPresets(all: List<CameraController.Info>) {
        _zoomPresets.value = ZoomPolicy.presets(zoomLenses(all))
        val cur = info ?: return
        val factor = lensFactor(cur, all)
        if (_settings.value.zoomMode == ZoomMode.LENS_SWITCH) {
            _displayZoom.value = factor
            _zoom.value = 1f
        } else {
            if (_displayZoom.value < factor * 0.99f) _displayZoom.value = factor
            _zoom.value = maxOf(1f, _displayZoom.value / maxOf(factor, 0.01f))
        }
    }

    /** Switches between continuous pinch Zoom mode (default) and classic discrete Lens switch mode. */
    fun setZoomMode(mode: ZoomMode) {
        if (mode == _settings.value.zoomMode) return
        change { it.copy(zoomMode = mode) }
        if (mode == ZoomMode.LENS_SWITCH) {
            val cur = info
            val factor = cur?.let { lensFactor(it, _lenses.value) } ?: 1f
            _displayZoom.value = factor
            _zoom.value = 1f
            if (_focusPoint.value != null) releaseFocus()
            if (zoomWantsHiRes) {
                zoomWantsHiRes = false
                if (!controller.supportsPerRequestMaxRes && !_settings.value.maxRes) {
                    info = null
                    lensesBySide = null
                    if (activeCaptures == 0) restartCamera() else restartAfterCapture = true
                } else {
                    _hiRes.value = info?.hiRes == true
                }
            }
        }
    }

    /**
     * Zooms to unified [value] (clamped). While pinching (`commitLensSwitch = false`), updates the viewfinder shader
     * immediately without restarting the camera session; on finger lift (`commitLensSwitch = true`), switches physical
     * lenses and/or engages 50 MP sensor crop (in good light) via [ZoomPolicy], preferring the bigger/wider-aperture
     * lens in low light.
     */
    fun setZoom(value: Float, commitLensSwitch: Boolean = true) {
        if (_settings.value.zoomMode != ZoomMode.ZOOM) return
        val cur = info ?: return
        val all = _lenses.value.ifEmpty { listOf(cur) }
        val policyLenses = zoomLenses(all)
        val range = ZoomPolicy.zoomRange(policyLenses)
        val clamped = value.coerceIn(range.start, range.endInclusive)
        val curFactor = lensFactor(cur, all)

        if (commitLensSwitch && _recordingMs.value == null && !_longExposing.value && !seriesBusy()) {
            val decision = ZoomPolicy.decide(clamped, policyLenses, currentLensId = cur.label, lowLight = lowLight.value)
            applyZoomDecision(decision, cur, all)
        } else {
            _displayZoom.value = clamped
            applyDigitalZoom(maxOf(1f, clamped / maxOf(curFactor, 0.01f)))
        }
    }

    /** Taps a zoom preset pill (`0.5`, `1`, `2`, `5`...): always honours that preset's lens even in low light. */
    fun selectZoomPreset(preset: ZoomPolicy.Preset) {
        val cur = info ?: return
        val all = _lenses.value.ifEmpty { listOf(cur) }
        if (_recordingMs.value != null || _longExposing.value || seriesBusy()) {
            val curFactor = lensFactor(cur, all)
            if (preset.factor >= curFactor * 0.99f) {
                _displayZoom.value = preset.factor
                applyDigitalZoom(maxOf(1f, preset.factor / maxOf(curFactor, 0.01f)))
            }
            return
        }
        val decision = ZoomPolicy.decide(
            preset.factor, zoomLenses(all), currentLensId = cur.label,
            lowLight = lowLight.value, explicitLensId = preset.lensId,
        )
        applyZoomDecision(decision, cur, all)
    }

    private fun applyZoomDecision(decision: ZoomPolicy.Decision, cur: CameraController.Info, all: List<CameraController.Info>) {
        _displayZoom.value = decision.displayZoom
        val hiResChanged = decision.useHiRes != zoomWantsHiRes && !current.maxRes
        zoomWantsHiRes = decision.useHiRes

        val next = all.firstOrNull { it.label == decision.lensId }
        if (next != null && next !== cur) {
            cancelSelfTimer()
            // Stage the new lens's digital zoom so the old lens keeps its matching FOV until the first new frame arrives.
            pendingSwitchZoom = decision.digitalZoom
            switchTo(next)
            change { it.copy(lens = next.label) }
            return
        }
        applyDigitalZoom(decision.digitalZoom)
        if (hiResChanged) {
            if (controller.supportsPerRequestMaxRes) {
                // Dual RAW session: no restart needed; the still request selects the max-res reader directly.
                _hiRes.value = cur.hiRes || (shotMaxRes() && cur.maxResSize != null)
            } else {
                // Fallback for HALs that refused dual RAW streams: clear [info] so [startIfReady] reopens in max-res.
                info = null
                lensesBySide = null
                if (activeCaptures == 0) restartCamera() else restartAfterCapture = true
            }
        }
    }

    private fun applyDigitalZoom(value: Float) {
        val z = value.coerceAtLeast(1f)
        if (z == _zoom.value) return
        _zoom.value = z
        if (_focusPoint.value != null) releaseFocus()
    }

    /** A point of the zoomed viewfinder, as the camera's unzoomed frame has it. */
    private fun unzoom(v: Float): Float = ZoomPolicy.unzoom(v, _zoom.value)

    /**
     * Focus lock at a point of the viewfinder (upright normalised, as shown). [track]: follow what is there (Track
     * subject after tap by default), a person's face wherever on them it was, or an animal; [asked]: a double-tap asked for
     * it, so a spot too plain to follow says so. [any]: the main person or animal in the picture, else what is at the point. [exact]:
     * that very spot, whoever it is on.
     */
    fun focusAt(
        x: Float, y: Float, track: Boolean = current.trackFocus, asked: Boolean = false, any: Boolean = false, exact: Boolean = false,
    ) {
        if (_status.value != CameraStatus.READY) return
        // Easy and Street modes never track (CameraSettings.effective turns the setting off there; a double-tap too).
        val follow = track && trackingAllowed
        // A face the camera sees already is followed as a whole from the first copy on.
        val face = if (follow && !exact) shownFaces().firstOrNull { it.holds(x, y) } else null
        synchronized(tracker) {
            // Following somebody else instead: the gimbal glides over to them rather than stopping first.
            stopTracking(keepGimbal = follow)
            _focusPoint.value = x to y
            // Focus first scans at the tap as usual; the tracker takes over from the next grey copy.
            if (follow) {
                tracker.start(x, y, face, any, exact)
                trackAsked = asked
            }
            _trackWanted.value = follow
        }
        controller.focusAt(unzoom(x), unzoom(y))
    }

    /** Whether tracking may start at all: not in Easy or Street mode. */
    private val trackingAllowed: Boolean get() = !_settings.value.easy && !isStreetActive

    /** Entering Easy or Street mode: a subject followed (by the setting or a double-tap) becomes a plain lock. */
    private fun endTrackingIfNotAllowed() {
        if (!trackingAllowed && _trackWanted.value) _focusPoint.value?.let { (x, y) -> focusAt(x, y, track = false) }
    }

    /**
     * A tap on the picture: focuses there at once, and a second tap near it within [DOUBLE_TAP_MS] tracks the subject
     * there, whatever Track subject after tap says (the single tap isn't delayed to wait for it).
     */
    fun tapFocus(x: Float, y: Float) {
        val now = SystemClock.uptimeMillis()
        val last = lastTap
        val double = last != null && now - last.third <= DOUBLE_TAP_MS &&
            hypot(x - last.first, y - last.second) <= DOUBLE_TAP_REACH
        lastTap = if (double) null else Triple(x, y, now)
        when {
            !double -> focusAt(x, y)
            // The first tap already tracks (the setting is on): starting again would only lose the new patch.
            _trackWanted.value && _focusPoint.value != null -> Unit
            else -> focusAt(x, y, track = true, asked = true)
        }
    }

    fun releaseFocus() {
        _dragPoint.value = null
        stopTracking(clearPoint = true)
        controller.releaseFocus()
    }

    /**
     * Stops following the subject; [clearPoint] also ends the lock, under the tracker's lock so that no answer still
     * being worked out brings the point back. [keepGimbal]: another subject is followed next.
     */
    private fun stopTracking(clearPoint: Boolean = false, keepGimbal: Boolean = false) {
        synchronized(tracker) {
            if (clearPoint) {
                _focusPoint.value = null
                _trackWanted.value = false
            }
            trackGeneration++
            tracker.stop()
            _tracking.value = false
            _trackSearching.value = false
            if (!keepGimbal) gimbal.unfollow()
        }
    }

    /**
     * A small grey copy of the viewfinder frame (GL thread), while a tap's focus may be tracked: starts the tracker at
     * the tap, or finds the subject again and moves the focus point (and the AF and metering regions) with it. A
     * subject without enough detail keeps a plain focus lock; one lost for good releases focus to autofocus.
     */
    fun onTrackLuma(width: Int, height: Int, luma: ByteArray) {
        if (_merging.value || !trackBusy.compareAndSet(false, true)) return
        trackExecutor.execute {
            try {
                synchronized(tracker) { track(width, height, luma) }
            } finally {
                trackBusy.set(false)
            }
        }
    }

    /** [onTrackLuma]'s work, under the tracker's lock. */
    private fun track(width: Int, height: Int, luma: ByteArray) {
        val now = SystemClock.uptimeMillis()
        val s = tracker.frame(LumaFrame(width, height, luma, deviceDegrees), shownFaces()) ?: return
        when (s.end) {
            SubjectTracker.End.TOO_PLAIN -> {
                // A plain lock stays; no more copies for it.
                gimbal.unfollow()
                _trackWanted.value = false
                _tracking.value = false
                _trackSearching.value = false
                if (trackAsked) _message.value = tr("Not enough detail to track")
                return
            }
            SubjectTracker.End.LOST -> {
                _trackSearching.value = false
                val generation = trackGeneration
                viewModelScope.launch {
                    if (synchronized(tracker) { generation != trackGeneration }) return@launch
                    releaseFocus()
                    _message.value = tr("Subject lost: autofocus")
                }
                return
            }
            null -> Unit
        }
        if (!_tracking.value) {
            _tracking.value = true
            controller.trackFocus(unzoom(s.x), unzoom(s.y))
            lastFocusMove = now
            sentFocus = s.markX to s.markY
            subjectHidden = false
            sentHidden = false
        }
        if (!s.seen != subjectHidden) Log.i(TRACK_TAG, "${if (s.seen) "found again" else "hidden"} at %.2f, %.2f".format(Locale.ROOT, s.x, s.y))
        if (s.seen) followWithGimbal(s)
        _trackSearching.value = s.searching
        val point = _focusPoint.value ?: return
        if (abs(s.markX - point.first) >= MIN_FOCUS_MOVE || abs(s.markY - point.second) >= MIN_FOCUS_MOVE) {
            _focusPoint.value = s.markX to s.markY
        }
        subjectHidden = !s.seen
        // Each move is a new repeating request: a few a second keep the AF box on the subject, and the last one
        // still goes out once the subject stops. Hiding or reappearing goes out at once (metering follows it).
        val shown = _focusPoint.value ?: return
        val moved = shown != sentFocus && now - lastFocusMove >= FOCUS_MOVE_INTERVAL_MS
        if (moved || subjectHidden != sentHidden) {
            lastFocusMove = now
            sentFocus = shown
            sentHidden = subjectHidden
            controller.moveFocus(unzoom(shown.first), unzoom(shown.second), meter = !subjectHidden)
        }
    }

    // ---- Gimbal ----

    /** The last press of a shutter button that isn't on the screen (uptime ms), and whether the gimbal sent it. */
    private var lastRemoteShutter = 0L
    private var lastRemoteWasGimbal = false

    /** Turning it on needs the Bluetooth permission first: the UI asks for it, then calls this. */
    fun setGimbal(on: Boolean) {
        change { it.copy(gimbal = on && gimbal.hasPermission()) }
        if (on && !gimbal.hasPermission()) _message.value = tr("No Bluetooth access: the gimbal can't connect")
        updateGimbal()
    }

    /** Connected only while it is used: switched on and the camera in front (or gone for a moment). */
    private fun updateGimbal() {
        when {
            !_settings.value.gimbal -> gimbal.stop()
            resumed -> gimbal.start()
            else -> gimbal.stop(soon = false)
        }
    }

    /**
     * The shutter from a volume key or the gimbal's red button. A gimbal paired in the phone's settings may send both
     * for one press: the second is dropped.
     */
    fun remoteShutter(fromGimbal: Boolean) {
        val now = SystemClock.uptimeMillis()
        val same = fromGimbal != lastRemoteWasGimbal && now - lastRemoteShutter < REMOTE_SAME_PRESS_MS
        lastRemoteShutter = now
        lastRemoteWasGimbal = fromGimbal
        if (!same) shutter()
    }

    private fun onGimbalEvent(event: GimbalEvent) {
        if (event == GimbalEvent.SliderHold(0)) {
            exposureGlide?.hold(0)
            return
        }
        if (!resumed || settingsOpen) return
        onUserActivity()
        when (event) {
            GimbalEvent.Shutter -> remoteShutter(fromGimbal = true)
            GimbalEvent.Track -> toggleGimbalTracking()
            GimbalEvent.SwitchCamera -> if (_frontAvailable.value) switchFacing()
            GimbalEvent.SwitchMode -> setVideoMode(!_videoMode.value)
            is GimbalEvent.SliderPush -> if (canGlideExposure()) glideExposure { push(event.direction) }
            is GimbalEvent.SliderHold -> if (canGlideExposure()) glideExposure { hold(event.direction) }
        }
    }

    /** Stops tracking, or starts on the largest face in the picture, else the main person or animal, else what is in the middle. */
    private fun toggleGimbalTracking() {
        if (_trackWanted.value) {
            releaseFocus()
            return
        }
        if (!trackingAllowed) {
            _message.value = tr("No tracking in Easy and Street modes")
            return
        }
        val face = shownFaces().maxByOrNull { it.area }
        focusAt(face?.x ?: 0.5f, face?.y ?: 0.5f, track = true, asked = true, any = face == null)
    }

    /** The faces the camera sees now whose middle is in the zoomed viewfinder, as it shows them. */
    private fun shownFaces(): List<Box> {
        val z = _zoom.value
        fun shown(v: Float) = 0.5f + (v - 0.5f) * z
        return controller.frames.value?.faces.orEmpty()
            .map { Box(shown(it.left), shown(it.top), shown(it.right), shown(it.bottom)) }
            .filter { it.x in 0f..1f && it.y in 0f..1f }
    }

    /** The gimbal turns to keep the tracked subject where it was in the viewfinder; to another one it glides. */
    private fun followWithGimbal(sight: SubjectTracker.Sight) {
        if (gimbal.status.value != Gimbal.Status.CONNECTED) return
        val lens = info ?: return
        // A tracked subject is use of the camera, even if nobody touches it.
        onUserActivity()
        val (tanWidth, tanHeight) = ViewAngles.tangents(
            lens.viewfinderWidth, lens.viewfinderHeight, hypot(lens.rawSize.width.toFloat(), lens.rawSize.height.toFloat()),
            lens.calibratedFocal, _zoom.value,
        )
        val degrees = deviceDegrees
        gimbal.see(
            ViewAngles.of(sight.x, sight.y, tanWidth, tanHeight, degrees, sight.sureX, sight.sureY),
            System.nanoTime() - TRACK_COPY_AGE_NS - sight.ageMs * 1_000_000, lens.isFront, degrees, sight.changed,
        )
    }

    private var exposureGlide: ExposureGlide? = null
    private var exposureGlideJob: Job? = null
    private val _glidingExposure = MutableStateFlow(false)

    /** The gimbal's slider moves Exposure now, or did a moment ago: the viewfinder shows the ruler. */
    val glidingExposure = _glidingExposure.asStateFlow()

    /** Where a swipe on the picture may change Exposure too; elsewhere the slider does nothing. */
    private fun canGlideExposure() = !current.easy && !isStreetActive && activeManual() == null &&
        (_recordingMs.value == null || _videoMode.value)

    /** The gimbal's slider moves Exposure gradually ([ExposureGlide]); photos come to rest on thirds, as everywhere. */
    private fun glideExposure(ask: ExposureGlide.() -> Unit) {
        exposureGlide?.takeIf { exposureGlideJob?.isActive == true }?.let {
            it.ask()
            return
        }
        val video = _videoMode.value
        val glide = ExposureGlide(
            _settings.value.exposureEv, -CameraSettings.EXPOSURE_RANGE_EV..CameraSettings.EXPOSURE_RANGE_EV,
            if (video) 0f else 1f / CameraSettings.EXPOSURE_STEPS_PER_EV,
        )
        glide.ask()
        exposureGlide = glide
        exposureGlideJob?.cancel()
        exposureGlideJob = viewModelScope.launch {
            var last = SystemClock.uptimeMillis()
            var set = _settings.value.exposureEv
            _glidingExposure.value = true
            try {
                while (!glide.done) {
                    delay(GLIDE_TICK_MS)
                    // A finger, a mode change or ISO by hand has taken Exposure over.
                    if (_settings.value.exposureEv != set || _videoMode.value != video || !resumed || !canGlideExposure()) return@launch
                    val now = SystemClock.uptimeMillis()
                    glide.advance(((now - last) / 1000f).coerceAtMost(0.1f))
                    last = now
                    set = if (glide.done && !video) CameraSettings.snapExposure(glide.value) else glide.value
                    if (set != _settings.value.exposureEv) change { it.copy(exposureEv = set) }
                }
            } finally {
                exposureGlide = null
                // Cut short between two thirds: photos keep to them.
                if (!_videoMode.value) setExposure(_settings.value.exposureEv)
                _glidingExposure.value = false
            }
        }
    }

    /** The focus ring follows a drag to ([x], [y]); [endDragFocus] focuses there. */
    fun dragFocus(x: Float, y: Float) {
        if (_focusPoint.value == null) return
        _dragPoint.value = x.coerceIn(0f, 1f) to y.coerceIn(0f, 1f)
    }

    fun endDragFocus() {
        val (x, y) = _dragPoint.value ?: return
        _dragPoint.value = null
        // A tracked point tracks from where it is left.
        focusAt(x, y, track = current.trackFocus || _trackWanted.value, exact = true)
    }

    /**
     * Where the auto develop meters exposure: around the tapped focus point while focus is locked (as Camera2's AE
     * does), else the centre box. Upright as the viewfinder shows it, like its 512 px copy.
     */
    private fun meterArea(): MeterArea =
        _focusPoint.value?.takeUnless { _tracking.value && subjectHidden }?.let { (x, y) -> MeterArea.Spot(x, y) } ?: METER_CENTRE

    /** Switches to the lens labelled [label] (UW, W, T) on the current side (Lens switch mode). */
    fun selectLens(label: String) {
        if (_recordingMs.value != null || _longExposing.value || seriesBusy()) return // the camera session would restart under the recording or exposure
        val all = _lenses.value
        val lens = all.firstOrNull { it.label == label } ?: return
        if (lens === info) return
        cancelSelfTimer()
        zoomWantsHiRes = false
        _displayZoom.value = lensFactor(lens, all)
        pendingSwitchZoom = 1f
        switchTo(lens)
        change { it.copy(lens = label) }
    }

    /** Back cameras <-> selfie camera (its main lens). */
    fun switchFacing() {
        if (_recordingMs.value != null || _longExposing.value || seriesBusy()) return
        val front = !_settings.value.front
        val all = lensesBySide?.get(front).orEmpty()
        val lens = all.firstOrNull { it.label == "W" } ?: all.firstOrNull() ?: return
        cancelSelfTimer()
        zoomWantsHiRes = false
        _lenses.value = all
        _displayZoom.value = lensFactor(lens, all)
        pendingSwitchZoom = 1f
        updateZoomPresets(all)
        switchTo(lens)
        change { it.copy(front = front, lens = lens.label) }
    }

    private fun switchTo(lens: CameraController.Info) {
        info = lens
        publishLensCapabilities(lens)
        // A held double exposure stays: the second shot may come from this lens (CfaFit lays it onto the first's raw).
        if (!lens.raw) _message.value = tr(NON_RAW_LENS_NOTE, lens.label)
        // A new lens must converge AE fresh; a lock comes back once it has (relockIfSettled).
        val relock = _exposureLocked.value || relockFrames != null
        setExposureLock(false)
        relockFrames = if (relock) RELOCK_AFTER_FRAMES else null
        stopTracking(clearPoint = true) // the restart ends any focus lock
        _dragPoint.value = null
        // The live develop belongs to the old lens: start the new one fresh, but keep the last graded ShaderParams on
        // screen during the switch so the viewfinder never flashes ungraded raw passthrough.
        live = null
        // The noise gate's readings belong to the old lens too.
        synchronized(noiseLock) { noiseGate.reset() }
        controller.setIspNoiseReductionHq(false)
        clearQr()
        if (activeCaptures == 0) restartCamera() else restartAfterCapture = true
    }

    // ---- Live develop ----

    /**
     * A small copy of the viewfinder frame shot at [frameNs] (GL thread): analyse it unless the last one is still
     * running.
     */
    fun onViewfinderBase(width: Int, height: Int, rgba: FloatArray, frameNs: Long, blended: Boolean = false) {
        if (_recordingMs.value != null || liveJob?.isActive == true) return
        val f = _frame.value ?: return
        // The ISP's post-raw digital gain isn't in the raw: take it back out, and add what the still will gain
        // over the preview in low light (longer exposure), so the viewfinder meters like the shot's raw.
        val state = controller.frames.value
        val settings = current
        if (!f.hlg10) {
            val boost = state?.postRawBoost ?: 1f
            val stillGain = state?.let { controller.stillGain(it) } ?: 1f
            // Under STILL_WHITE_BALANCED the frames decide, not the shutter: AE frames show what the long exposure's frames
            // will give, its own manual frames (while it runs, `CameraController.longExposureDng`) are already that.
            val whiteBalanced = platform.preview.level == PreviewLevel.STILL_WHITE_BALANCED
            val exposing = controller.longExposureProgress.value != null
            val aeFrames = if (whiteBalanced) !exposing else activeCaptures == 0
            val longGain = if (info?.hiRes != true && (settings.flash == FlashMode.OFF || longModeOn()) && aeFrames && (state?.exposureNs ?: 0L) < 250_000_000L) {
                settings.longExposureSpec(longModeOn(), sceneKey(), platform.preview.level, neutralFloor(state), _tripod.value)?.let { controller.longExposureGainOverPreview(it) }
            } else null
            // Raw viewfinder: the frames are the sensor's own data, so only what the still (or Long exposure) gains over the
            // preview frame's exposure remains; no learned calibration, no boost (RAW video: the frame's boost, as the file).
            // ISO and shutter by hand: a long time streams shortened, and what the ISO can't make up is digital here.
            val manualGain = if (activeManual() != null) controller.manualPreviewShortfall else 1f
            val target = manualGain * (
                if (f.raw) ViewfinderGain.raw(f.rawBoost, stillGain, longGain)
                else ViewfinderGain.target(platform.preview.level, settings.previewScale(info?.hiRes == true), boost, stillGain, longGain, neutralFloor(state))
            )
            // The gain eases to its target (a fade) instead of jumping: a long exposure starts and ends with the viewfinder
            // changing exposure under the preview, and a step there reads as a flash. (Live.scale keeps the key honest.)
            // Under STILL_WHITE_BALANCED a lens starts at the bare calibration, about twice its first target (the neutral
            // floor comes with the first frame): that first step is taken at once, not over a second or two.
            val first = scaleFromStart && whiteBalanced && state?.neutral != null
            if (state != null) scaleFromStart = false
            // There, a long exposure's start and end change the frames and the gain together (the gain shown before the
            // shutter is the frames' own): a fade would show the step it is meant to hide, up to 1.7 EV for several seconds
            // on the OnePlus 11, whose viewfinder updates every ~1.4 s while the exposure runs. Turning Long exposure on or
            // off changes only the gain, so that still fades (with the live exposure following).
            val longSwitched = whiteBalanced && exposing != wasExposing
            wasExposing = exposing
            val scale = if (!first && !longSwitched && f.scale > 0f && target > 0f) f.scale * (target / f.scale).coerceIn(1f / SCALE_FADE_STEP, SCALE_FADE_STEP) else target
            // The raw's colours for the ISP's current white balance and colour matrix (they follow AWB).
            val color = if (f.raw) null else state?.takeIf { !it.hlg10 }?.previewColor
            if (scale != f.scale || !color.contentEquals(f.color)) _frame.value = f.copy(scale = scale, color = color)
        } else {
            // Undo the ISP's vivid colour matrix on HLG10 streams too (linear Rec.2020 -> DNG Rec.2020); null stays identity.
            val color = state?.takeIf { it.hlg10 }?.previewColor
            if (f.scale != VideoTransferMath.HLG_RAW_SCALE || !color.contentEquals(f.color)) {
                _frame.value = f.copy(scale = VideoTransferMath.HLG_RAW_SCALE, color = color)
            }
        }
        liveJob = viewModelScope.launch(Dispatchers.Default) {
            val base = ViewfinderBase.from(width, height, rgba, f.fullWidth, f.fullHeight)
            val state = controller.frames.value
            // The as-shot white eases (see easedWhite): the phone's AWB can swing between two frames.
            val nowMs = SystemClock.uptimeMillis()
            val defaults = state?.whiteXY?.let { xy ->
                val (kelvin, tint) = CameraController.tempTint(xy)
                val last = live?.defaults
                val (k, t) = easedWhite(
                    last?.let { it.temperature to it.tint }, kelvin to tint, nowMs - whiteEasedAtMs,
                    if (_videoMode.value) VIDEO_WHITE_TAU else PHOTO_WHITE_TAU,
                )
                whiteEasedAtMs = nowMs
                DevelopParams(temperature = k, tint = t)
            } ?: DevelopParams()
            val skin = state?.faces?.takeIf { it.isNotEmpty() }?.let { faceMask(it, base) }
            val stats = SceneAnalyzer.analyze(base.base, skin, state?.iso ?: 0f, meterArea())
            // The phone's auto exposure set the frame (and the shot's raw): keep it, lifted where it went dark, as the
            // shot does (see develop).
            // The compensation of the frame this copy is, not of the newest result: during a Brightness step AE moves by a
            // stop within the frame or two between them.
            val shot = controller.frameAt(frameNs)
            val frame = shot ?: state
            // By hand the frames carry the set light over the metered one: that, not AE's compensation, is taken out.
            val manual = activeManual()
            val captureEv = manual?.capturedEv ?: controller.appliedCompensationEv(frame, ofFrame = true)
            val sceneLight = SceneLight(
                exposureSeconds = (frame?.exposureNs ?: 0L) / 1e9f,
                postRawBoost = frame?.postRawBoost ?: 1f,
                captureEv = captureEv,
            )
            val auto = SceneRecognition.apply(
                AutoTone.develop(stats, defaults, phoneAe = true, captureEv = captureEv, splitLuma = false),
                stats,
                sceneLight,
            )
            // A new metering area (a tap, a release, a tracked subject hiding) can move the exposure by a stop at once;
            // the viewfinder eases there over a few updates instead of snapping. Brightness's compensation isn't eased
            // (see LiveExposure): it would overshoot by over a stop and sink back.
            // Video eases much slower: a 0.3 EV step every 300 ms would pump visibly in a recording.
            // While AE/WB lock is active, hold the locked exposure without re-metering or easing.
            // ISO and shutter by hand hold the develop's exposure as AE LOCK does: the frames' own light shows the change.
            val lockedEv = manual?.developEv ?: if (_exposureLocked.value) {
                lockedExposureEv ?: auto.exposure.also { lockedExposureEv = it }
            } else {
                null
            }
            val step = if (_videoMode.value) VIDEO_EV_STEP else MAX_EV_STEP
            val eased = auto.copy(exposure = LiveExposure.resolve(lockedEv, live?.auto?.exposure, live?.captureEv ?: 0f, auto.exposure, captureEv, step))
            // A preview without the ISP's local lift (PreviewProfile.liftsShadows false) shows the backlight lift the
            // shot will get, eased like the exposure: a window panning into view would otherwise lift the shadows at
            // once. Not in video, whose recordings keep the plain develop.
            val lift = if (platform.preview.liftsShadows || _videoMode.value) 0f else ShotDevelop.backlightShadows(stats)
            val lastLift = live?.shadowLift
            val easedLift = if (lastLift == null) lift else lastLift + (lift - lastLift).coerceIn(-SHADOW_LIFT_STEP, SHADOW_LIFT_STEP)
            live = Live(base, stats, defaults, eased, f.scale, neutralFloor(state), easedLift, captureEv, blended)
            if (!blended && activeCaptures == 0 && SystemClock.uptimeMillis() - captureEndedAt > SCENE_KEY_SETTLE_MS && f.scale > 0f) sceneKeyHeld = stats.key / f.scale
            publish()
            withContext(Dispatchers.Main) {
                // Follows the phone's rotation and the lens while the double exposure's first shot is held.
                refreshDoublePreview()
                if (!blended) meterRawIfUncalibrated()
                relockIfSettled()
            }
        }
    }

    /**
     * The viewfinder's scene key per unit of [ViewfinderRenderer.Frame.scale]: the key of the live frame is measured on
     * an image already scaled (the long-exposure preview moves that scale), so dividing it out keeps the lift from
     * feeding back on itself. Null before the first analysed frame.
     */
    private fun sceneKey(): Float? = sceneKeyHeld

    /** [l]'s scene key for calibrating [CameraSettings.previewScale] from [stored] ([ViewfinderGain.calibrationKey]). */
    private fun calibrationKey(l: Live, stored: Float): Float =
        ViewfinderGain.calibrationKey(platform.preview.level, l.stats.key, stored, l.scale, l.neutralFloor)

    /**
     * The smallest component of [state]'s as-shot neutral: the decoder scales the raw by the white balance's largest
     * multiplier, the ISP's preview by green's ([PreviewLevel.STILL_WHITE_BALANCED]). 1 when the frame doesn't say.
     */
    private fun neutralFloor(state: CameraController.FrameState?): Float =
        state?.neutral?.minOrNull()?.takeIf { it > 0.0 }?.toFloat() ?: 1f

    private var whiteEasedAtMs = 0L

    /** [sceneKey]'s last reading from a frame the AE preview made (not a long exposure's manual frames, which come after the shutter). */
    private var sceneKeyHeld: Float? = null
    private var captureEndedAt = 0L

    /** Lens keys whose raw metering ran this session ([meterRawIfUncalibrated]), so a lens is metered once at most. */
    private val rawMetered = mutableSetOf<String>()
    private var meterJob: Job? = null

    /**
     * A lens with no preview calibration yet: meter one raw frame of the still request and calibrate the viewfinder
     * from it, as a photo would ([ShotSaver]'s calibrate). Without it the viewfinder stayed at gain 1 until the first
     * shot, which suits the Pixel (0.5-0.8) but on a Galaxy Tab S11 Ultra, whose ISP adds ~4.4 stops the raw never
     * gets, showed a blown-out picture. Waits [RAW_METER_DELAY_MS] after the lens's first analysed frame for AE to
     * settle; skipped while a shot runs, focus is locked (spot metering), for maximum-resolution lenses and under
     * [PreviewLevel.STILL_WHITE_BALANCED]. Main thread.
     */
    private fun meterRawIfUncalibrated() {
        if (isStreetActive || seriesModeOn()) return
        val lens = info ?: return
        val settings = _settings.value
        val key = settings.lensKey(lens.hiRes)
        if (lens.hiRes || key in settings.previewScales || key in rawMetered || meterJob?.isActive == true) return
        // A lens without RAW has no raw frame to meter.
        if (!lens.raw) return
        // Video sessions have no raw stream to meter.
        if (controller.videoSession) return
        // The raw viewfinder meters the raw itself: nothing to calibrate.
        if (_frame.value?.raw == true) return
        // There the calibration is ~1 on every lens, the default, while a raw frame this soon after a lens starts can
        // catch AE unsettled (numbers in the OnePlus layer).
        if (platform.preview.level == PreviewLevel.STILL_WHITE_BALANCED) return
        rawMetered += key
        meterJob = viewModelScope.launch {
            delay(RAW_METER_DELAY_MS)
            if (info !== lens || activeCaptures > 0 || meterArea() != METER_CENTRE || _exposureLocked.value || activeManual() != null) {
                rawMetered -= key
                return@launch
            }
            val scale = _settings.value.previewScale(false)
            val before = live?.stats?.key
            val rawKey = withContext(Dispatchers.Default) { controller.meterRaw(METER_CENTRE) }
            val after = live?.stats?.key
            // The viewfinder's key around the metered frame (analysed every ~300 ms).
            val viewfinderKey = if (before != null && after != null) kotlin.math.sqrt(before * after) else before ?: after
            if (info !== lens || rawKey == null || viewfinderKey == null || !(rawKey > 0f) || !(viewfinderKey > 0f)) {
                Log.d(TAG, "raw meter $key: no calibration (raw key $rawKey, viewfinder key $viewfinderKey)")
                return@launch
            }
            if (key in _settings.value.previewScales) return@launch // a shot calibrated it meanwhile
            val estimate = scale * (rawKey / viewfinderKey).coerceIn(1f / 64, 64f)
            val calibrated = withContext(Dispatchers.IO) { CameraSettingsStore.updatePreviewScale(app, platform.calibrationSlot, platform.preview.level, key, estimate) }
            Log.d(TAG, "raw meter $key: raw key $rawKey, viewfinder key $viewfinderKey (raw/viewfinder ${rawKey / viewfinderKey}) -> preview scale $calibrated")
            _settings.value = _settings.value.let { it.copy(previewScales = it.previewScales + (key to calibrated)) }
            republish()
        }
    }

    /**
     * A greyscale copy of the viewfinder frame (GL thread), while [CameraSettings.scanQr] is on: look for a QR code
     * unless the last read is still running. Skipped while a burst merges, which needs the CPU and memory.
     */
    fun onViewfinderLuma(width: Int, height: Int, luma: ByteArray) {
        if (_merging.value || !qrBusy.compareAndSet(false, true)) return
        qrExecutor.execute {
            try {
                val text = runCatching { QrReader.read(width, height, luma) }.getOrNull()
                synchronized(qrTracker) {
                    if (qrTracker.update(text, SystemClock.uptimeMillis()) && _settings.value.scanQr) _qrCode.value = qrTracker.shown
                }
            } finally {
                qrBusy.set(false)
            }
        }
    }

    /** The chip's ✕: hides the code until it has left the view. */
    fun dismissQr() {
        synchronized(qrTracker) {
            qrTracker.dismiss(SystemClock.uptimeMillis())
            _qrCode.value = null
        }
    }

    private fun clearQr() {
        synchronized(qrTracker) {
            qrTracker.clear()
            _qrCode.value = null
        }
    }

    /** Viewfinder uniforms for the latest frame and the current controls. */
    private suspend fun publish() {
        val l = live ?: return
        val f = _frame.value ?: return
        val s = current
        val inVideo = _videoMode.value
        val based = if (inVideo) {
            val tier = if (f.hlg10) VideoTier.HLG10 else VideoTier.SDR
            val manual = if (controller.rawVideoSession) activeManual() else null
            val appliedBias = if (manual != null) 0f else videoAppliedBiasEv(s)
            val policy = VideoDevelopPolicy.baseParams(
                tier = tier,
                asShot = l.defaults,
                isFilmLook = s.look.film != null,
                appliedHardwareBiasEv = appliedBias,
            )
            // Graded RAW video is as bright as a photo of the scene: the photo's compensation-free lift (AE's, lifted
            // where it put the scene dark), held for the whole take. The develop below adds the whole Exposure; what the
            // camera carries of it comes off here, so that what is left is [videoDigitalEv]. Flat's screen the same.
            val baseVideo = if (controller.rawVideoSession) {
                val lift = gradedRawVideoBaseEv(s) ?: 0f
                val digital = videoDigitalEv(s)
                logVideoExposure(s.exposureEv, appliedBias, digital, lift)
                policy.copy(exposure = lift + digital - s.exposureEv)
            } else {
                policy
            }
            // Manual ISO/shutter in RAW video: hold the takeover develop EV so brightness doesn't jump when AE_MODE_OFF
            // drops postRawBoost back to 1.0x or clamps ISO/shutter; EV slider is inactive while manual is on.
            if (manual != null) baseVideo.copy(exposure = manual.developEv) else baseVideo
        } else l.auto
        // White balance held by hand or locked: the develop's white, in place of the as-shot one (frames and shot alike).
        val white = _manualWhite.value
        val base = if (white != null) based.copy(temperature = white.kelvin, tint = white.tint) else based
        publishReadout(l)
        val developed = if (_compare.value) base else s.develop(base, l.stats.hasFace, platform.noise).let { d ->
            val lifted = if (l.shadowLift > 0f && !inVideo) d.copy(shadows = maxOf(d.shadows, l.shadowLift)) else d
            // A RAW interval series has no glow either: its frames are developed without the halo source.
            if (inVideo || seriesModeOn()) lifted.copy(extremeHalation = false) else lifted
        }
        // The ISP has already denoised and sharpened the preview stream: the looks' colour denoise changed nothing that can be
        // seen in it, even at ISO 3200 (docs/high-iso-denoise.md), and its up to 147 taps a pixel took most of a frame. The raw's
        // own colour noise goes with the live denoise below. Photos keep the full one.
        // Clean's local-contrast smoothing is a whole-shader pass the live path leaves out; photos keep it.
        val light = developed.copy(denoise = 0f, sharpening = 0f, skinRetouch = 0f, colorDenoise = 0f, localContrast = 0f)
        // A hot phone: the heaviest viewfinder-only effects go (the photo is developed from the raw with all of them).
        // Not in video mode, where the viewfinder's develop is what the file records.
        val p = if (_heat.value.lightPreview && !inVideo) {
            light.copy(grain = 0f, filmGrain = 0f, bloom = 0f, halation = 0f, extremeHalation = false)
        } else {
            light
        }
        val lut = p.lut?.let { id -> runCatching { ShotSaver.loadLut(app, id) }.getOrNull() }
        val film = p.film?.let { id -> runCatching { ShotSaver.loadFilm(app, id) }.getOrNull() }
        val lens = LensTransform(LensInfo.none(f.fullWidth, f.fullHeight), p)
        val grainScale = if (inVideo) VideoDevelopPolicy.GRAIN_SIZE_SCALE else grainSizeScale(s)
        val videoChroma = videoNoise(if (s.flatVideo) 0f else p.exposure, s.flatVideo, s.videoDenoise)
        val rawPhoto = f.raw && !inVideo
        val params = ShaderParams.from(
            p, l.defaults, lut, lens, l.base.base, null, null, grainScale, grainStrength(s), film = film,
            liveChroma = if (rawPhoto) rawViewfinderChroma(developed) else videoChroma,
            liveChromaFootprint = if (rawPhoto) RAW_VIEWFINDER_CHROMA.footprint else s.videoDenoise.footprint,
            stillGrain = !inVideo,
        )
        _shaderParams.value = params
        if (_recordingMs.value == null) updateHistogram(params, l.base.base, s.showHistogram)
    }

    /**
     * Histogram of the live develop at [HISTOGRAM_SIZE] px, from the same base copy and params as the viewfinder.
     * Skipped while the previous one is still rendering: the next live update brings a newer one anyway.
     */
    private fun updateHistogram(params: ShaderParams, base: PreviewImage, on: Boolean) {
        if (!on) {
            _histogram.value = null
            return
        }
        if (histogramJob?.isActive == true) return
        histogramJob = viewModelScope.launch(Dispatchers.Default) {
            try {
                val bitmap = histogramRenderer.render(params, base, HISTOGRAM_SIZE)
                val pixels = IntArray(bitmap.width * bitmap.height)
                bitmap.getPixels(pixels, 0, bitmap.width, 0, 0, bitmap.width, bitmap.height)
                bitmap.recycle()
                // Switched off while rendering: don't bring it back.
                if (current.showHistogram) _histogram.value = Histogram.fromArgb(pixels)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Log.w(TAG, "Histogram failed", e)
            }
        }
    }

    /**
     * Video's live noise gate (docs/high-iso-denoise.md): from each frame's own noise profile, so low ISO costs
     * nothing. On, it asks the ISP for its HIGH_QUALITY noise reduction in ISP video, and gives graded RAW video (no
     * ISP denoise at all) a colour-only denoise from the 512 px live copy. The viewfinder's analysis pauses while
     * recording, so a take keeps the strength it started with ([LiveNoiseGate.settle] at the start). How hard and from
     * what noise: [CameraSettings.videoDenoise]. Guarded by [noiseLock].
     */
    private val noiseLock = Any()
    private var noiseLevel = VideoDenoiseLevel.OPTIMAL
    private var noiseGate = gateFor(noiseLevel)
    private var noiseLogAt = 0L

    private fun gateFor(level: VideoDenoiseLevel) = LiveNoiseGate(onAt = level.onAt, offAt = level.onAt * 0.7f)

    /**
     * Updates [noiseGate] from the newest frame at [level]; the live colour denoise (0..[ShaderParams.LIVE_CHROMA_MAX])
     * for graded RAW video, else 0.
     */
    private fun videoNoise(exposureEv: Float, flat: Boolean, level: VideoDenoiseLevel): Float = synchronized(noiseLock) {
        if (level != noiseLevel) {
            noiseLevel = level
            noiseGate = gateFor(level)
            controller.setIspNoiseReductionHq(false)
        }
        val st = controller.frames.value
        if (!_videoMode.value || st == null || level == VideoDenoiseLevel.OFF) {
            if (noiseGate.active || noiseGate.strength > 0f) {
                noiseGate.reset()
                controller.setIspNoiseReductionHq(false)
            }
            return@synchronized 0f
        }
        val boost = st.postRawBoost.coerceIn(1f, 8f)
        val reading = LiveNoise.colorDenoise(st.noiseS, st.noiseO, boost, exposureEv)
        val now = SystemClock.uptimeMillis()
        val strength = noiseGate.update(reading, now)
        val raw = controller.rawVideoSession
        // Flat video has no develop and records as the camera sees it: no denoise of either kind.
        controller.setIspNoiseReductionHq(!raw && !flat && noiseGate.active)
        if (now - noiseLogAt >= NOISE_LOG_MS) {
            noiseLogAt = now
            val stage = when {
                !noiseGate.active -> "off"
                flat -> "off (Flat)"
                !raw -> "ISP HIGH_QUALITY"
                else -> "colour ${strength.roundToInt()} x ${level.strength}"
            }
            Log.d(NOISE_TAG, "$level ISO ${st.iso.roundToInt()} boost $boost S ${st.noiseS} O ${st.noiseO} exposure $exposureEv: " +
                "reading ${reading.roundToInt()}, median ${noiseGate.median.roundToInt()} -> $stage")
        }
        if (raw && !flat) strength / 100f * level.strength else 0f
    }

    /** [gradedRawVideoEv] as the take started: one exposure for the whole take, so the recording never pumps. */
    @Volatile
    private var takeExposureEv: Float? = null

    /**
     * Compensation-free develop lift of graded RAW video: the live auto develop's lift (`auto.exposure + captureEv`),
     * held from the start of a take to its end so hardware AE compensation can change smoothly mid-take without
     * double-applying exposure. Null for Flat (Apple Log, graded at 0 EV) and ISP video.
     */
    private fun gradedRawVideoBaseEv(s: CameraSettings): Float? {
        if (!_videoMode.value || !controller.rawVideoSession || s.flatVideo) {
            takeExposureEv = null
            return null
        }
        val base = live?.let { VideoExposure.gradedRawTakeBaseEv(it.auto.exposure, it.captureEv) }
        if (_recordingMs.value == null) {
            takeExposureEv = null
            return base
        }
        return takeExposureEv ?: base?.also { takeExposureEv = it }
    }

    /** Hardware AE bias cancelled in the video shader (see [VideoExposure.appliedBiasEv]). */
    private fun videoAppliedBiasEv(s: CameraSettings, aeLocked: Boolean = _exposureLocked.value): Float {
        val hw = controller.compensationRangeEv()
        return VideoExposure.appliedBiasEv(
            exposureEv = s.exposureEv,
            flatRaiseEv = flatVideoRaiseEv(s),
            hwMinEv = hw.start,
            hwMaxEv = hw.endInclusive,
            aeLocked = aeLocked,
            lockedBiasEv = lockedVideoBiasEv,
            digitalLift = controller.rawVideoSession,
        )
    }

    /** What a RAW take shows of [videoDigitalEv] now, while it eases there ([easeVideoDigital]). */
    @Volatile
    private var takeDigitalEv = 0f
    private var takeDigitalJob: Job? = null

    /**
     * RAW video: the part of Exposure that the camera doesn't carry, a gain of our own. In the develop for a look and for
     * Flat's screen, in the recorder for Flat's file ([RawVideoTake.Request.flatGainEv]). At once in standby, eased in a take.
     */
    private fun videoDigitalEv(s: CameraSettings): Float {
        if (_recordingMs.value == null) takeDigitalEv = s.exposureEv - videoAppliedBiasEv(s)
        return takeDigitalEv
    }

    private var videoExposureLogAt = 0L

    /** Who carries RAW video's Exposure, next to what AE did (at most every 2 s; tag [TAG]). */
    private fun logVideoExposure(ev: Float, cameraEv: Float, ownEv: Float, liftEv: Float) {
        val now = SystemClock.uptimeMillis()
        if (now - videoExposureLogAt < VIDEO_EXPOSURE_LOG_MS) return
        videoExposureLogAt = now
        val f = controller.frames.value
        Log.d(TAG, "video Exposure %.2f: camera %.2f, own %.2f, lift %.2f; %.1f ms ISO %.0f boost %.0f, got %s steps".format(
            Locale.ROOT, ev, cameraEv, ownEv, liftEv, (f?.exposureNs ?: 0L) / 1e6, f?.iso ?: 0f, f?.postRawBoost ?: 0f, f?.compensationSteps))
    }

    /** During a RAW take: moves [takeDigitalEv] to where Exposure is now, over a few frames. Main thread. */
    private fun easeVideoDigital() {
        if (_recordingMs.value == null || !controller.rawVideoSession || takeDigitalJob?.isActive == true) return
        takeDigitalJob = viewModelScope.launch {
            var last = SystemClock.uptimeMillis()
            while (_recordingMs.value != null) {
                val s = current
                val to = s.exposureEv - videoAppliedBiasEv(s)
                if (takeDigitalEv == to) break
                delay(EASE_TICK_MS)
                val now = SystemClock.uptimeMillis()
                takeDigitalEv = VideoExposure.ease(takeDigitalEv, to, (now - last) / 1000f)
                last = now
                republish()
            }
        }
    }

    /**
     * Extra AE raise for 8-bit Flat video from the ISP (10-bit HLG10 already has scene-linear highlight/shadow
     * headroom; RAW video encodes Apple Log from the raw itself, named and graded at 0 EV).
     */
    private fun flatVideoRaiseEv(s: CameraSettings): Float =
        if (_videoMode.value && s.flatVideo && !controller.hlg10Session && !controller.rawVideoSession) VideoRecorder.FLAT_RAISE_EV else 0f

    /**
     * AE compensation the preview runs with.
     * - Photo mode: AE meters every frame at 0; the viewfinder previews Exposure digitally and stills apply manual EV.
     * - Video mode: Exposure drives hardware AE compensation directly (real shutter/ISO, no digital clipping) plus the
     *   8-bit Flat raise when not on 10-bit HLG10. RAW video asks the camera only for a darker one ([VideoExposure]).
     */
    private fun exposureBias(s: CameraSettings): Float =
        if (_videoMode.value) {
            VideoExposure.requestedBiasEv(s.exposureEv, flatVideoRaiseEv(s), _exposureLocked.value, lockedVideoBiasEv, controller.rawVideoSession)
        } else {
            0f
        }

    /** Only the newest control values matter: a newer publish replaces one still running. */
    private fun republish() {
        publishJob?.cancel()
        publishJob = viewModelScope.launch(Dispatchers.Default) { publish() }
    }
    private var publishJob: Job? = null

    // ---- Controls ----

    /** Picks [id] for the current mode: B&W mode's stock, Film mode's stock or the colour look. */
    fun setLook(id: String) {
        neighborPreloadJob?.cancel()
        change {
            when {
                it.monoMode -> it.copy(monoLookId = id)
                it.filmMode -> it.copy(filmLookId = id)
                else -> it.copy(lookId = id)
            }
        }
        scheduleNeighborPreload(current)
    }

    /** Steps [delta] positions (+1 next, -1 previous, wrapping) through the active mode's looks. Disabled in Easy/Street and while recording. */
    fun stepLook(delta: Int): Look? {
        val s = current
        if (s.easy || isStreetActive || _recordingMs.value != null || seriesBusy()) return null
        val next = Looks.step(s.activeLooks, s.look.id, delta, wrap = true) ?: return null
        setLook(next.id)
        return next
    }

    fun setMono(on: Boolean) {
        neighborPreloadJob?.cancel()
        change { it.copy(mono = on) }
        scheduleNeighborPreload(current)
    }
    /** The Film toggle: colour photos on the film stocks or on the LUT looks. */
    fun setFilm(on: Boolean) {
        neighborPreloadJob?.cancel()
        change { it.copy(film = on) }
        scheduleNeighborPreload(current)
    }
    fun setFilter(f: BwFilter) = change { it.copy(filter = f) }
    fun setStrength(v: Float) = change { it.copy(strength = v) }
    /**
     * Exposure: off (held at 0) while ISO and shutter are set by hand, whose values hold it themselves.
     * Photo mode snaps to thirds of a stop; video mode keeps continuous EV for gradual hardware AE ramps.
     */
    fun setExposure(ev: Float) {
        if (activeManual() != null && ev != 0f) return
        val next = if (_videoMode.value) VideoExposure.clamp(ev) else CameraSettings.snapExposure(ev)
        if (next == _settings.value.exposureEv) return
        change { it.copy(exposureEv = next) }
    }
    fun setWarmth(v: Float) = change { it.copy(warmth = v) }
    fun setJpegQuality(q: Int) = change { it.copy(jpegQuality = q.coerceIn(CameraSettings.MIN_QUALITY, 100)) }
    fun setSaveHeic(on: Boolean) = change { it.copy(saveHeic = on) }
    fun setOnlyInApp(on: Boolean) = change { it.copy(onlyInApp = on) }

    /** How many files are only in RawBoy, and their size; counted again when Settings asks. */
    private val _privateSpace = MutableStateFlow(0 to 0L)
    val privateSpace = _privateSpace.asStateFlow()

    fun countPrivate() {
        viewModelScope.launch { _privateSpace.value = withContext(Dispatchers.IO) { PrivatePhotos.space(app) } }
    }

    /** Moves everything that is only in RawBoy to the phone's gallery; never over the lock screen, where earlier photos stay private. */
    fun movePrivateToPhotos() {
        if (_sessionOnlyGallery.value) return
        viewModelScope.launch {
            val all = withContext(Dispatchers.IO) { GalleryPairing.pair(PrivatePhotos.entries(app), Edition.JPEG_SUFFIX) }
            // The wait may be long: the camera may have been opened over the lock screen meanwhile.
            ShotSaver.pending.first { it == 0 }
            if (_sessionOnlyGallery.value) return@launch
            val moved = gallery.moveToPhotos(all)
            if (_sessionOnlyGallery.value) {
                gallery.restrictTo(_sessionGalleryUris.value)
                return@launch
            }
            _message.value = if (moved == all.size) tr("Moved to Photos: %s", moved) else tr("Moved to Photos: %s of %s", moved, all.size)
            countPrivate()
        }
    }

    fun setKeepDng(keep: Boolean) = change { it.copy(keepDng = keep) }
    fun setRawWithJpeg(on: Boolean) = change { it.copy(rawWithJpeg = on) }
    fun setStackRawJpeg(on: Boolean) = change { it.copy(stackRawJpeg = on) }
    fun setRawPreview(preview: RawPreview) = change { it.copy(rawPreview = preview) }
    fun setLossyDng(on: Boolean) = change { it.copy(lossyDng = on) }
    fun setLossyDngWhenCharging(on: Boolean) = change { it.copy(lossyDngWhenCharging = on) }
    fun setSmallExport(on: Boolean) = change { it.copy(smallExport = on) }

    /** Switches to the maximum-resolution sensor mode (or back); the lenses are listed again with the new size and the camera restarts. */
    fun setMaxRes(on: Boolean) {
        if (on == _settings.value.maxRes) return
        change { it.copy(maxRes = on) }
        lensesBySide = null
        lensPrefetch = null
        info = null
        live = null
        _shaderParams.value = null
        if (activeCaptures == 0) restartCamera() else restartAfterCapture = true
    }

    /**
     * Lists cameras without RAW too (or hides them again): they shoot the phone's JPEG, developed like a JPEG in Auto
     * (Settings warns before turning it on). The lenses are listed again and the camera restarts.
     */
    fun setNonRawLenses(on: Boolean) {
        if (on == _settings.value.nonRawLenses) return
        change { it.copy(nonRawLenses = on) }
        lensesBySide = null
        lensPrefetch = null
        info = null
        live = null
        _shaderParams.value = null
        if (activeCaptures == 0) restartCamera() else restartAfterCapture = true
    }
    fun setRememberLast(on: Boolean) = change { it.copy(rememberLast = on) }
    fun setNoSavingOnCharger(on: Boolean) {
        change { it.copy(noSavingOnCharger = on) }
        onUserActivity()
    }
    fun setShowHistogram(on: Boolean) {
        if (!on) _histogram.value = null
        change { it.copy(showHistogram = on) }
    }
    fun setShowZoomControl(on: Boolean) = change { it.copy(showZoomControl = on) }
    fun setLanguage(language: AppLanguage) = change { it.copy(language = language) }
    fun setShowGrid(on: Boolean) = change { it.copy(showGrid = on) }
    fun setShowLevel(on: Boolean) {
        if (!on) {
            tiltFilter.reset()
            _tilt.value = null
        }
        change { it.copy(showLevel = on) }
    }
    fun setBurstMode(mode: BurstMode) = change { it.copy(burstMode = mode) }
    fun setBurstFrameCount(count: Int) {
        if (_merging.value || count !in CameraSettings.BURST_FRAME_COUNTS) return
        change { it.copy(burstFrameCount = count) }
    }
    /** Seconds the shutter waits, one of [CameraSettings.SELF_TIMERS]. */
    fun setSelfTimer(seconds: Int) = change {
        if (seconds in CameraSettings.SELF_TIMERS) it.copy(selfTimer = seconds) else it
    }
    /** LONG mode's length in seconds, one of [CameraSettings.LONG_EXPOSURES]. */
    fun setLongExposure(seconds: Int) = change {
        if (seconds in CameraSettings.LONG_EXPOSURES) it.copy(longExposure = seconds) else it
    }
    /** A new preset brings its own length (as on the iPhone); picking the same one again keeps the length. */
    fun setLongExposureStack(stack: app.rawboy.camera.capture.LongExposureStack) = change {
        if (it.longExposureStack == stack) it else it.copy(longExposureStack = stack, longExposure = stack.defaultSeconds)
    }
    fun setShutterSound(on: Boolean) = change { it.copy(shutterSound = on) }
    fun setHdrGainMap(on: Boolean) = change { it.copy(hdrGainMap = on) }
    fun setMirrorSelfie(on: Boolean) = change { it.copy(mirrorSelfie = on) }
    fun setRandomLightLeak(on: Boolean) = change { it.copy(randomLightLeak = on) }

    fun setRandomLightLeakRate(rate: Int) = change {
        it.copy(randomLightLeakRate = rate.coerceIn(1, CameraSettings.LIGHT_LEAK_SEQUENCE_SIZE))
    }

    fun setShortSideSprockets(on: Boolean) = change { it.copy(shortSideSprockets = on) }
    fun setExtremeHalation(on: Boolean) = change { it.copy(extremeHalation = on) }
    fun setFrameAspect(aspect: app.rawboy.lens.FrameAspect) = change { it.copy(frameAspect = aspect) }
    /** The shape video records; fixed while a take runs. */
    fun setVideoAspect(aspect: app.rawboy.lens.FrameAspect) {
        if (_recordingMs.value != null) return
        change { it.copy(videoAspect = aspect) }
        // RAW video's viewfinder is cut to the take's shape when the session starts.
        syncVideoSession()
    }
    fun setPhotoFrame(frame: PhotoFrame) = change {
        it.copy(
            photoFrame = frame,
            lastPhotoFrame = if (frame != PhotoFrame.NONE) frame else it.lastPhotoFrame,
            // The date stamp has no "jan 26" layout (only the Pentax/Contax rebate does).
            dateStampFormat = if (frame == PhotoFrame.DATE_STAMP && it.dateStampFormat == DateStampFormat.MMM_YY) DateStampFormat.DMY else it.dateStampFormat,
        )
    }
    /** Toggles frames off or back on using the last enabled frame (Pentax 645 by default). */
    fun togglePhotoFrame() = change {
        if (it.photoFrame == PhotoFrame.NONE) {
            val frame = it.lastPhotoFrame.takeIf { f -> f != PhotoFrame.NONE } ?: PhotoFrame.PENTAX_645
            it.copy(
                photoFrame = frame,
                dateStampFormat = if (frame == PhotoFrame.DATE_STAMP && it.dateStampFormat == DateStampFormat.MMM_YY) DateStampFormat.DMY else it.dateStampFormat,
            )
        } else {
            it.copy(lastPhotoFrame = it.photoFrame, photoFrame = PhotoFrame.NONE)
        }
    }
    fun setDateStampFormat(format: DateStampFormat) = change { it.copy(dateStampFormat = format) }
    fun setDateStampStyle(style: DateStampStyle) = change { it.copy(dateStampStyle = style) }
    fun setTimeStampFormat(format: TimeStampFormat) = change { it.copy(timeStampFormat = format) }
    fun setFrameColor(color: FilmFrameColor) = change { it.copy(frameColor = color) }
    fun setFrameColorAuto(on: Boolean) = change { it.copy(frameColorAuto = on) }
    fun setFrameColorMatch(on: Boolean) = change { it.copy(frameColorMatch = on) }
    fun setPentax645Flip(on: Boolean) = change { it.copy(pentax645Flip = on) }
    fun togglePentax645Field(field: Pentax645Field) = change {
        val next = if (field in it.pentax645Fields) it.pentax645Fields - field else it.pentax645Fields + field
        it.copy(pentax645Fields = next)
    }
    fun movePentax645Field(fromIndex: Int, toIndex: Int) = change {
        val list = it.pentax645Order.toMutableList()
        if (fromIndex !in list.indices || toIndex !in list.indices || fromIndex == toIndex) return@change it
        val item = list.removeAt(fromIndex)
        list.add(toIndex, item)
        it.copy(pentax645Order = list)
    }
    fun setTrackFocus(on: Boolean) {
        change { it.copy(trackFocus = on) }
        // A subject being followed: a plain lock where it is now.
        if (!on && _tracking.value) _focusPoint.value?.let { (x, y) -> focusAt(x, y) }
    }

    /** Experimental features (self-timer, long exposure) on or off. */
    fun setExperimental(on: Boolean) {
        change { it.copy(experimental = on) }
        if (!on) cancelSelfTimer()
    }

    /**
     * Easy mode on or off ([CameraSettings.easy]). Only what it forces changes, so this undoes what those settings had
     * running: a self-timer, subject tracking, the histogram and level, and video's motion data.
     */
    fun setEasy(on: Boolean) {
        if (_recordingMs.value != null || _longExposing.value || seriesBusy() || doubleBusy) return
        val prev = current
        if (on) {
            _streetSession.value = false
            setExposureLock(false)
            discardDoubleExposure()
        }
        change { it.copy(easy = on, street = if (on) false else it.street) }
        val next = current
        if (prev.activeSelfTimer > 0 && next.activeSelfTimer == 0) cancelSelfTimer()
        if (prev.trackFocus && !next.trackFocus && _tracking.value) _focusPoint.value?.let { (x, y) -> focusAt(x, y) }
        if (on) endTrackingIfNotAllowed()
        if (!next.showHistogram) _histogram.value = null
        if (!next.showLevel) {
            tiltFilter.reset()
            _tilt.value = null
        }
        if (prev.videoMotionData != next.videoMotionData) applyStabilization()
        // Easy mode records 16:9 without motion data, whatever is stored.
        if (_recordingMs.value == null && (prev.videoMotionData != next.videoMotionData || prev.videoShape != next.videoShape)) {
            syncVideoSession()
        }
        syncSnapFocus()
        syncRawRing()
    }

    /** Easy mode's Colour / B&W switch ([CameraSettings.easyMono]). */
    fun setEasyMono(on: Boolean) = change { it.copy(easyMono = on) }

    /** Persistent Street mode toggle in Settings (mutually exclusive with Easy mode). */
    fun setStreet(on: Boolean) {
        if (_recordingMs.value != null || _longExposing.value || seriesBusy() || doubleBusy) return
        val prev = current
        val wasActive = isStreetActive
        if (on) discardDoubleExposure()
        if (!on) _streetSession.value = false
        change { it.copy(street = on, easy = if (on) false else it.easy) }
        val nowActive = isStreetActive
        if (wasActive != nowActive) applyStreetTransition(prev, current, nowActive)
    }

    /** Double-pressing the power button launches RawBoy Camera directly in Street mode. */
    fun setStreetOnPowerLaunch(on: Boolean) = change { it.copy(streetOnPowerLaunch = on) }

    /** Which camera opens on a power-button double press: back `W` by default, another selected camera, or last opened. */
    fun setPowerLaunchCamera(camera: PowerLaunchCamera) = change { it.copy(powerLaunchCamera = camera) }

    /** Street mode's Colour / B&W switch (Easy-mode default film / mono stocks). */
    fun setStreetMono(on: Boolean) {
        change { it.copy(streetMono = on) }
        preloadActiveLook()
    }

    /** Street mode's Snap Focus distance preset (AF, 1.5m, 2.5m, 5m, ∞). */
    fun setStreetSnapFocus(focus: SnapFocus) {
        change { it.copy(streetSnapFocus = focus) }
        if (focus != SnapFocus.AF) {
            stopTracking(clearPoint = true)
            _dragPoint.value = null
        }
        syncSnapFocus()
    }

    /** Cycles through Street mode's Snap Focus presets (AF -> 1.5m -> 2.5m -> 5m -> ∞ -> AF). */
    fun cycleStreetSnapFocus() = setStreetSnapFocus(_settings.value.streetSnapFocus.next())

    /** Street mode's minimum shutter speed target. */
    fun setStreetShutter(shutter: StreetShutter) = change { it.copy(streetShutter = shutter) }

    /** Street mode: tapping anywhere on the viewfinder shoots immediately. */
    fun setStreetTapToShoot(on: Boolean) = change { it.copy(streetTapToShoot = on) }

    /** Street mode: lightweight 3-frame continuous RAW ring buffer for 0 ms shutter lag. */
    fun setStreetZsl(on: Boolean) {
        if (_recordingMs.value != null) return
        change { it.copy(streetZsl = on) }
        syncRawRing()
        if (isStreetActive) {
            if (activeCaptures == 0) restartCamera() else restartAfterCapture = true
        }
    }

    /** Raw viewfinder (prototype) on or off; the camera restarts so the stream and the viewfinder change together. */
    fun setRawViewfinder(on: Boolean) {
        change { it.copy(rawViewfinder = on) }
        controller.setRawViewfinder(rawViewfinderOn(_settings.value))
        if (activeCaptures == 0) restartCamera() else restartAfterCapture = true
    }

    /** Continuous RAW ring buffer (zero-shutter-lag burst stacking) on or off. */
    fun setZslBurst(on: Boolean) {
        if (_recordingMs.value != null) return
        change { it.copy(zslBurst = on) }
        syncRawRing()
        if (activeCaptures == 0) restartCamera() else restartAfterCapture = true
    }

    /** Experimental: include 2 underexposed (-2 EV) frames in burst merges for linear highlight headroom. */
    fun setBurstHighlightBracket(on: Boolean) = change { it.copy(burstHighlightBracket = on) }
    fun setBinnedHighIso4k(on: Boolean) = change { it.copy(binnedHighIso4k = on) }

    fun setVideoDenoise(level: VideoDenoiseLevel) = change { it.copy(videoDenoise = level) }

    /** Settings offers *Video from RAW* under Experimental: the phone's profile doesn't allow it by itself. */
    val rawVideoUntestedOffered: Boolean get() = !platform.preview.rawVideo

    /** Experimental video from RAW on an untested phone; video mode picks its engine again. Not while recording. */
    fun setRawVideoUntested(on: Boolean) {
        if (_recordingMs.value != null) return
        change { it.copy(rawVideoUntested = on) }
        syncVideoSession()
    }

    fun setGrain(on: Boolean) {
        change { it.copy(grain = on) }
    }

    fun setScanQr(on: Boolean) {
        change { it.copy(scanQr = on) }
        if (!on) clearQr()
    }

    /** Turning it on needs location access first: the UI asks for it, then calls [onLocationPermission]. */
    fun setGeotag(on: Boolean) {
        change { it.copy(geotag = on && location.hasPermission()) }
        updateLocation()
    }

    fun onLocationPermission(granted: Boolean) {
        if (granted) setGeotag(true) else _message.value = tr("No location access: photos aren't geotagged")
    }

    /** Listens for the position only while it is used: geotagging on and the camera in front. */
    private fun updateLocation() {
        if (_settings.value.geotag && resumed) location.start() else location.stop()
    }

    /** Off <-> Focus-flash. */
    fun cycleFlash() = change { it.copy(flash = FlashMode.entries[(it.flash.ordinal + 1) % FlashMode.entries.size]) }

    fun setCompare(on: Boolean) {
        _compare.value = on
        republish()
    }

    /** Resets all user-configurable settings to defaults while keeping learned camera calibration. */
    fun resetSettings() {
        val prev = _settings.value
        val wasStreet = isStreetActive
        val recording = _recordingMs.value != null
        _streetSession.value = false
        val next = prev.resetToDefaults().let {
            if (recording) it.copy(
                maxRes = prev.maxRes, front = prev.front, lens = prev.lens,
                flatVideo = prev.flatVideo, videoQuality = prev.videoQuality,
                videoStabilizationMode = prev.videoStabilizationMode, video4k = prev.video4k,
                videoFps = prev.videoFps, videoTenBit = prev.videoTenBit,
                videoHorizonLock = prev.videoHorizonLock, videoSavedFiles = prev.videoSavedFiles,
                videoAspect = prev.videoAspect,
            ) else it
        }
        change { next }
        syncSnapFocus()
        if (!recording) {
            if (prev.maxRes != next.maxRes || prev.nonRawLenses != next.nonRawLenses) {
                lensesBySide = null
                lensPrefetch = null
                info = null
                live = null
                _shaderParams.value = null
                if (activeCaptures == 0) restartCamera() else restartAfterCapture = true
            } else if (prev.front != next.front || prev.lens != next.lens) {
                val all = lensesBySide?.get(next.front).orEmpty()
                if (prev.front != next.front) _lenses.value = all
                val target = all.firstOrNull { it.label == next.lens } ?: all.firstOrNull()
                if (target != null) {
                    if (target !== info) switchTo(target)
                    if (target.label != next.lens) change { it.copy(lens = target.label) }
                }
            }
        }
        if (prev.showHistogram && !next.showHistogram) {
            _histogram.value = null
        }
        if (prev.showLevel && !next.showLevel) {
            tiltFilter.reset()
            _tilt.value = null
        }
        if (prev.trackFocus && !next.trackFocus && _tracking.value) {
            _focusPoint.value?.let { (x, y) -> focusAt(x, y) }
        }
        if (prev.experimental && !next.experimental) {
            cancelSelfTimer()
        }
        if (prev.scanQr && !next.scanQr) {
            clearQr()
        }
        if (prev.geotag != next.geotag) {
            updateLocation()
        }
        if (prev.gimbal != next.gimbal) {
            updateGimbal()
        }
        if ((prev.videoStabilizationMode != next.videoStabilizationMode || prev.videoMotionData != next.videoMotionData) && !recording) {
            applyStabilization()
        }
        if (!recording) {
            if (prev.videoFps != next.videoFps) controller.setVideoFps(activeVideoFps())
            if (prev.video4k != next.video4k || prev.videoTenBit != next.videoTenBit ||
                prev.videoMotionData != next.videoMotionData || prev.videoShape != next.videoShape
            ) {
                syncVideoSession()
            }
        }
        if ((prev.saveDepth != next.saveDepth || prev.depthSource != next.depthSource) && !recording) {
            controller.setCaptureDepth(depthStream(next))
            if (activeCaptures == 0) restartCamera() else restartAfterCapture = true
        }
        if ((prev.rawViewfinder != next.rawViewfinder || prev.zslBurst != next.zslBurst || wasStreet != isStreetActive || prev.streetZsl != next.streetZsl) && !recording) {
            controller.setRawViewfinder(rawViewfinderOn(next))
            syncRawRing()
            if (activeCaptures == 0) restartCamera() else restartAfterCapture = true
        }
    }

    private fun change(edit: (CameraSettings) -> CameraSettings) {
        val s = edit(_settings.value)
        _settings.value = s
        Strings.choose(s.language)
        controller.setExposureBias(exposureBias(s.effectiveFor(isStreetActive)))
        syncRawRing()
        _canSetExposure.value = manualAllowed()
        controller.setManualExposure(activeManual()?.exposure)
        // A slider drag changes settings every frame: save once it rests.
        saveJob?.cancel()
        saveJob = viewModelScope.launch {
            delay(SAVE_DELAY_MS)
            CameraSettingsStore.save(app, _settings.value)
        }
        easeVideoDigital()
        republish()
    }
    private var saveJob: Job? = null

    fun consumeMessage() {
        _message.value = null
    }

    fun showMessage(text: String) {
        _message.value = text
    }

    // ---- Capture ----

    private val _selfTimerLeft = MutableStateFlow<Int?>(null)

    /** Seconds left on the self-timer's countdown, or null when none runs. */
    val selfTimerLeft = _selfTimerLeft.asStateFlow()
    private var selfTimerJob: Job? = null

    /** A long exposure is being shot: the shutter ends it early instead of starting another shot. */
    private val _longExposing = MutableStateFlow(false)
    val longExposing = _longExposing.asStateFlow()

    /** Progress 0..1 of the running long exposure. */
    val longExposureProgress = controller.longExposureProgress

    /** Progress of the burst being merged, 0..1; null when none. */
    val burstProgress = controller.burstProgress
    val burstStatus = controller.burstStatus

    private fun cancelSelfTimer() {
        selfTimerJob?.cancel()
        selfTimerJob = null
        _selfTimerLeft.value = null
    }

    /**
     * The shutter: with the self-timer (Experimental) set, it counts down first so the phone can settle on a tripod,
     * and a second press cancels the countdown; during a long exposure it ends the exposure early.
     * Pressing shutter or volume while the camera is still [CameraStatus.OPENING] queues one shot to fire as soon as
     * the session delivers its first frame.
     */
    fun shutter() {
        if (seriesModeOn()) return seriesShutter()
        if (_longExposing.value) {
            _longExposing.value = false
            controller.stopLongExposure()
            return
        }
        if (selfTimerJob != null) {
            cancelSelfTimer()
            return
        }
        val seconds = current.activeSelfTimer
        if (seconds <= 0 || _videoMode.value) {
            if (resumed && _status.value == CameraStatus.OPENING && !_videoMode.value) {
                queuedShutterAt = SystemClock.uptimeMillis()
                _shutterQueued.value = true
                StartupTrace.mark("shutterQueued")
                return
            }
            shootNow()
            return
        }
        if (!resumed || _status.value != CameraStatus.READY || _merging.value) return
        selfTimerJob = viewModelScope.launch {
            try {
                for (left in seconds downTo 1) {
                    _selfTimerLeft.value = left
                    delay(1000)
                }
            } finally {
                _selfTimerLeft.value = null
            }
            selfTimerJob = null
            shootNow()
        }
    }

    /** Takes a raw now; it is developed into a JPEG in the background. */
    private fun shootNow() {
        if (!resumed || _status.value != CameraStatus.READY || _merging.value) return
        if (_videoMode.value) {
            toggleRecording()
            return
        }
        val shutterStartMs = SystemClock.elapsedRealtime()
        val street = isStreetActive
        val settings = current
        // A lens without RAW (Settings › Cameras without RAW): one JPEG frame exposed by AE, nothing raw-only.
        val jpegLens = info?.raw == false
        // The double exposure: the first press holds a raw (single or merged RAW stack), the second lays its own over it
        // (no flash, long exposure or maximum resolution).
        val doubleOn = doubleModeOn()
        if (doubleOn) {
            if (doubleBusy) return
            if (jpegLens || info?.hiRes == true) {
                _message.value = tr("Double exposure needs a lens with RAW at its normal size")
                return
            }
            if (!controller.doubleFirstHeld.value) {
                shootDoubleFirst(settings, shutterStartMs)
                return
            }
        }
        val perRequestHiRes = !doubleOn && shotMaxRes(settings) && info?.hiRes != true && controller.supportsPerRequestMaxRes && info?.maxResSize != null
        val hiRes = info?.hiRes == true || perRequestHiRes
        // LONG and the double exposure: no flash (it waits, as on the iPhone).
        val longOn = longModeOn()
        val flash = settings.flash.takeIf { info?.hasFlash == true && !longOn && !doubleOn } ?: FlashMode.OFF
        // The selfie camera: the screen's frame is the light, the shot itself is an ordinary one exposed by AE.
        val screenFlash = settings.flash != FlashMode.OFF && _screenFlashCamera.value && !longOn && !doubleOn
        // Flash and maximum-resolution shots are single frames (CameraController.captureDng).
        // ISO and shutter by hand: a fresh still at them (no long exposure, no ring buffer frames, no calibration).
        val manual = activeManual()
        val longExposure = settings.longExposureSpec(longOn, sceneKey(), platform.preview.level, neutralFloor(controller.frames.value), _tripod.value).takeIf { !hiRes && !screenFlash && flash == FlashMode.OFF && !jpegLens && manual == null }
        val lightNow = lightLevel.value
        val burstFrames = if (hiRes || screenFlash || longExposure != null || jpegLens) 1 else settings.burstFrames(lightNow)
        // A long exposure holds the shutter like a merging burst does (the stack and its DNG write).
        val burst = (burstFrames > 1 || longExposure != null) && flash == FlashMode.OFF
        val preferRing = !jpegLens && manual == null && if (street) {
            streetZslOn(_settings.value) && flash == FlashMode.OFF && !screenFlash && !hiRes && longExposure == null
        } else {
            zslBurstOn(settings, lightNow.isLowLight) && burstFrames > 1 && flash == FlashMode.OFF && !screenFlash && !hiRes && longExposure == null
        }
        val streetShutter = if (street) _settings.value.streetShutter else StreetShutter.AUTO
        if (street) ShotSaver.noteStreetCapture()
        // Debug note for the saved files' ImageDescription (CameraController.captureDng adds the frames actually merged).
        val mergeNote = "mode=${settings.burstMode.name.lowercase()} lowLight=${if (lightNow.isLowLight) 1 else 0} light=${lightNow.name.lowercase()}" +
            (if (street) " street=1" else "") +
            when {
                burstFrames > 1 -> ""
                jpegLens -> " reason=jpeg"
                settings.burstMode == BurstMode.OFF -> " reason=mode-off"
                hiRes -> " reason=max-res"
                screenFlash -> " reason=screen-flash"
                else -> " reason=not-low-light"
            } +
            " ${settings.descriptionNote()}"
        // A flash shot's raw is lit by the flash, the viewfinder wasn't: no calibration from it.
        // A long exposure's raw is lifted away from what the viewfinder predicted for a still: it must not calibrate the preview.
        // The raw viewfinder needs no preview calibration (its learned scale would mean nothing for the ISP's preview).
        // A ZSL ring shot comes from TEMPLATE_PREVIEW frames, not TEMPLATE_STILL_CAPTURE, so don't calibrate previewScale from it.
        // A shot at Exposure != 0 is exposed by hand away from the metered exposure the viewfinder shows: no calibration.
        // A JPEG lens's photo is the phone's render taken back to light, not a raw: it doesn't calibrate either.
        val viewfinderKey = if (!jpegLens && !doubleOn && flash == FlashMode.OFF && !screenFlash && longExposure == null && !preferRing && _frame.value?.raw != true &&
            settings.exposureEv == 0f && manual == null) live?.takeIf { !it.blended }?.let { calibrationKey(it, settings.previewScale(hiRes)) } else null
        val mayHaveFace = info?.hasFaceDetection != true || controller.frames.value?.faces?.isNotEmpty() != false
        controller.frames.value?.let { f ->
            Log.d(TAG, "shutter ${settings.lensKey(hiRes)}: preview ISO ${f.iso.toInt()}, ${f.exposureNs / 1000} µs, boost ${f.postRawBoost}, " +
                "tonemap ${f.tonemapMode}, viewfinder key $viewfinderKey, preview scale ${settings.previewScale(hiRes)}, " +
                "colour ${f.previewColor?.joinToString(" ") { "%.3f".format(it) } ?: "sRGB"}, " +
                "wb ${live?.defaults?.let { "${it.temperature.toInt()}K/${it.tint.toInt()}" }} -> " +
                "${live?.auto?.let { "${it.temperature.toInt()}K/${it.tint.toInt()}" }}, live exposure ${live?.auto?.exposure} + Exposure " +
                "${settings.exposureEv} EV")
        }
        val shotId = ShotSaver.beginCapture(app)
        DebugProbe.describe(controller.lastPreviewResult, always = TuningData.collecting).takeIf { it.isNotEmpty() }?.let { probe ->
            Log.d(TAG, "shutter $shotId ${settings.lensKey(hiRes)} result: $probe")
            live?.let { l ->
                val note = "lens ${settings.lensKey(hiRes)} scale ${l.scale} key ${l.stats.key} colour ${_frame.value?.color?.joinToString(" ")} $probe"
                DebugProbe.dump(app, "$shotId-vf", l.base.base, note)
                TuningData.saveViewfinder(app, shotId, l.base.base, note)
            }
        }
        if (doubleOn) doubleBusy = true
        activeCaptures++
        _capturing.value = activeCaptures
        if (burst) {
            _merging.value = true
            ShotSaver.beginMerge()
        }
        if (longExposure != null) {
            controller.prepareLongExposure()
            _longExposing.value = true
        }
        // Runs in ShotSaver.scope so finishing the lock screen camera never cancels an in-flight capture.
        ShotSaver.scope.launch {
            try {
                if (screenFlash) {
                    // Light the frame and let the screen and AE come up before the exposure.
                    _screenFlashLit.value = true
                    delay(SCREEN_FLASH_SETTLE_MS)
                }
                val pureRawThumb = if (settings.pureRaw && !jpegLens) live?.let { viewfinderThumbnail(it.base.base, it.auto.exposure) } else null
                val lockedEv = manual?.developEv
                    ?: if (_exposureLocked.value && flash == FlashMode.OFF && !screenFlash && longExposure == null) lockedExposureEv else null
                val shot = capture(
                    shotId, settings, hiRes, viewfinderKey, flash, burstFrames, preferRing, screenFlash,
                    mergeNote, longExposure, streetMode = street, streetShutter = streetShutter, shutterStartMs = shutterStartMs,
                    manual = manual?.let { CameraController.Program(it.exposure, it.meteredGain) },
                    doubleExposure = if (doubleOn) settings.doubleExposureBlend else null,
                ).copy(mayHaveFace = mayHaveFace, pureRawThumbnail = pureRawThumb, lockedExposureEv = lockedEv, manualWhite = _manualWhite.value)
                ShotSaver.enqueue(app, shot)
            } catch (e: Throwable) {
                Log.w(TAG, "capture", e)
                if (e !is CancellationException) {
                    _message.value = tr("Capture failed: %s", e.message ?: e.javaClass.simpleName)
                }
                ShotSaver.cancelCapture()
            } finally {
                _screenFlashLit.value = false
                _longExposing.value = false
                // The controller let go of the first shot, saved or not: the next press starts a new pair.
                if (doubleOn) {
                    doubleBusy = false
                    doubleHeld = null
                    refreshDoublePreview()
                }
                if (burst) {
                    _merging.value = false
                    ShotSaver.endMerge()
                }
                activeCaptures--
                captureEndedAt = SystemClock.uptimeMillis()
                if (activeCaptures == 0) {
                    if (!resumed) stopCamera() else if (restartAfterCapture) restartCamera()
                    if (covered) applyCovered()
                }
                _capturing.value = activeCaptures
            }
        }
    }

    /**
     * The double exposure's first press: one raw (single or merged RAW stack) is taken and held by the controller,
     * nothing is saved, and the viewfinder's linear copy at the shutter is kept and blended into the viewfinder
     * ([doublePreview]) while the second shot is framed.
     */
    private fun shootDoubleFirst(settings: CameraSettings, shutterStartMs: Long) {
        // A copy that still has the last pair's first shot in it (read back just before that one ended) isn't the scene.
        val ghost = live?.takeIf { !it.blended }?.base?.base?.let { image ->
            DoubleHeld(
                image, ++doubleHeldIds,
                DoubleExposurePreview.View(image.fullWidth, image.fullHeight, deviceDegrees, flip = _frame.value?.mirror == true && !settings.mirrorSelfie),
            )
        }
        val orientation = controller.exifOrientation(deviceDegrees, settings.mirrorSelfie)
        val lightNow = lightLevel.value
        val burstFrames = settings.burstFrames(lightNow)
        val burst = burstFrames > 1
        val preferRing = zslBurstOn(settings, lightNow.isLowLight) && burst
        doubleBusy = true
        activeCaptures++
        _capturing.value = activeCaptures
        if (burst) {
            _merging.value = true
            ShotSaver.beginMerge()
        }
        ShotSaver.scope.launch {
            try {
                controller.captureDoubleFirst(
                    orientation, settings.exposureEv, burstFrames = burstFrames, preferRing = preferRing,
                ) { onShutter(shutterStartMs = shutterStartMs) }
                if (doubleModeOn()) {
                    doubleHeld = ghost
                    refreshDoublePreview()
                } else {
                    controller.discardDoubleFirst()
                }
            } catch (e: Throwable) {
                Log.w(TAG, "double exposure first shot", e)
                controller.discardDoubleFirst()
                if (e !is CancellationException) {
                    _message.value = tr("Capture failed: %s", e.message ?: e.javaClass.simpleName)
                }
            } finally {
                doubleBusy = false
                if (burst) {
                    _merging.value = false
                    ShotSaver.endMerge()
                }
                activeCaptures--
                captureEndedAt = SystemClock.uptimeMillis()
                if (activeCaptures == 0) {
                    if (!resumed) stopCamera() else if (restartAfterCapture) restartCamera()
                    if (covered) applyCovered()
                }
                _capturing.value = activeCaptures
            }
        }
    }

    /** As the request goes to the camera: the click (if on, or required here) and the UI's shutter feedback. */
    private fun onShutter(screenFlash: Boolean = false, exposed: Deferred<Unit>? = null, shutterStartMs: Long = 0L) {
        if (shutterStartMs > 0L) {
            StartupTrace.markShutter("submitted", SystemClock.elapsedRealtime() - shutterStartMs)
        }
        if (_settings.value.shutterSound || shutterSoundRequired) shutterSound.play()
        _shutterEvents.tryEmit(Unit)
        // The exposure runs right after the request goes out: keep the frame lit through it, then switch it off. Where
        // the HAL starts it later (OnePlus 11: 0.36 s after the request), also until the still's result has come.
        if (screenFlash) viewModelScope.launch {
            val sent = SystemClock.elapsedRealtime()
            delay(SCREEN_FLASH_HOLD_MS)
            if (platform.flash.screenFlashUntilExposed) withTimeoutOrNull(SCREEN_FLASH_MAX_WAIT_MS) { exposed?.await() }
            _screenFlashLit.value = false
            Log.d(TAG, "screen flash: dark ${SystemClock.elapsedRealtime() - sent} ms after the request, exposure ${if (exposed?.isCompleted == true) "over" else "not over"}")
        }
    }

    /** Captures a raw and saves it as DNG (in Pictures/<Edition.FOLDER>/RAW, or a temporary file). */
    private suspend fun capture(
        shotId: Long,
        settings: CameraSettings,
        hiRes: Boolean,
        viewfinderKey: Float?,
        flash: FlashMode,
        burstFrames: Int,
        preferRing: Boolean = false,
        screenFlash: Boolean = false,
        mergeNote: String = "",
        longExposure: app.rawboy.camera.capture.LongExposure? = null,
        streetMode: Boolean = false,
        streetShutter: StreetShutter = StreetShutter.AUTO,
        shutterStartMs: Long = 0L,
        manual: CameraController.Program? = null,
        doubleExposure: app.rawboy.camera.capture.DoubleExposureBlend? = null,
    ): Shot {
        val resolver = app.contentResolver
        val baseName = "IMG_" + SimpleDateFormat("yyyyMMdd_HHmmss", Locale.ROOT).format(Date())
        val degrees = deviceDegrees
        val orientation = controller.exifOrientation(degrees, settings.mirrorSelfie)
        // The photo is level with the horizon; the tap was on the (portrait) viewfinder.
        val shotZoom = if (settings.zoomMode == ZoomMode.ZOOM) _zoom.value else 1f
        val meter = meterArea().let { if (it is MeterArea.Spot) it.turned(degrees) else it }.zoomed(shotZoom)
        val fix = if (settings.geotag) location.current() else null
        val frameNumber = CameraSettingsStore.nextFrameNumber(app)
        // The still's exposure is over: screen flash may go dark (FlashProfile.screenFlashUntilExposed).
        val exposed = CompletableDeferred<Unit>()
        // The stand-alone or physical camera that shoots it, for the profile's per-camera sensor numbers.
        val cameraId = info?.let { it.physicalId ?: it.openId }
        // A failed capture never reports its exposure: let a waiting screen flash go dark now, not up to 2 s later.
        return try {
            if (info?.raw == false) {
                // A lens without RAW: the phone's JPEG into a temporary file, developed like a JPEG in Auto; a JPEG
                // is always saved (there is no raw to keep, so "Keep raw" and Pure RAW don't apply).
                val file = File(app.cacheDir, "$baseName-$shotId.jpg")
                val result = try {
                    withContext(Dispatchers.IO) {
                        val result = file.outputStream().buffered(1 shl 20).use {
                            controller.captureDng(
                                orientation, it, location = fix, note = mergeNote, exposureEv = settings.exposureEv,
                                onExposed = { exposed.complete(Unit) },
                            ) { onShutter(screenFlash, exposed, shutterStartMs) }
                        }
                        tagJpeg(file, orientation, fix)
                        result
                    }
                } catch (t: Throwable) {
                    file.delete()
                    throw t
                }
                val exposureNs = result.result.get(CaptureResult.SENSOR_EXPOSURE_TIME) ?: 0L
                val postRawBoost = (result.result.get(CaptureResult.CONTROL_POST_RAW_SENSITIVITY_BOOST) ?: 100) / 100f
                Shot(shotId, Uri.fromFile(file), "$baseName.jpg", file, settings.copy(keepDng = false), platform = platform, viewfinderKey = null, iso = isoOf(result.result), exposureNs = exposureNs, postRawBoost = postRawBoost, meter = meter, compensationEv = result.compensationEv, description = result.description, frameNumber = frameNumber, cameraId = cameraId, digitalZoom = shotZoom)
            } else if (settings.keepDng) {
                val (uri, name) = withContext(Dispatchers.IO) {
                    val naming = if (settings.stacked) StackedNames.ORIGINAL_NAMING else RAW_NAMING
                    MediaStoreOutput.create(resolver, baseName, "dng", DNG_MIME, PrivatePhotos.naming(app, naming, settings.onlyInApp))
                }
                val dngStart = System.nanoTime()
                val dngPending = settings.embedDngPreview
                val result = try {
                    withContext(Dispatchers.IO) {
                        val out = resolver.openOutputStream(uri, "w") ?: throw java.io.IOException("Cannot write $name")
                        val result = out.buffered(1 shl 20).use {
                            controller.captureDng(
                                orientation, it, flash, settings.flashGuide(hiRes), burstFrames, preferRing, fix,
                                longExposure, mergeNote, streetMode = streetMode, streetShutter = streetShutter,
                                exposureEv = settings.exposureEv, manual = manual, highlightBracket = settings.burstHighlightBracket,
                                useMaxRes = hiRes && info?.hiRes != true, doubleExposure = doubleExposure,
                                onExposed = { exposed.complete(Unit); _longExposing.value = false },
                            ) { onShutter(screenFlash, exposed, shutterStartMs) }
                        }
                        fix?.let { addGps(uri, it) }
                        if (!dngPending) MediaStoreOutput.publish(resolver, uri)
                        result
                    }
                } catch (t: Throwable) {
                    withContext(Dispatchers.IO + NonCancellable) { MediaStoreOutput.delete(resolver, uri) }
                    throw t
                }
                Log.d(TAG, "$name: capture + DNG write ${(System.nanoTime() - dngStart) / 1_000_000} ms")
                if (shutterStartMs > 0L) StartupTrace.markShutter("dngReady", SystemClock.elapsedRealtime() - shutterStartMs, name)
                val exposureNs = result.result.get(CaptureResult.SENSOR_EXPOSURE_TIME) ?: 0L
                val postRawBoost = (result.result.get(CaptureResult.CONTROL_POST_RAW_SENSITIVITY_BOOST) ?: 100) / 100f
                Shot(shotId, uri, name, null, settings, platform = platform, viewfinderKey = viewfinderKey, iso = isoOf(result.result), exposureNs = exposureNs, postRawBoost = postRawBoost, flashGuide = result.flashGuide, flashDistanceKnown = result.distanceKnown, meter = meter, effectiveFrames = result.effectiveFrames, highlightHeadroomEv = result.highlightHeadroomEv, hiRes = hiRes, compensationEv = result.compensationEv, description = result.description, frameNumber = frameNumber, cameraId = cameraId, hardwareDepth = result.depth, dualPixel = result.dualPixel, focusDiopters = result.result.get(CaptureResult.LENS_FOCUS_DISTANCE), dngPending = dngPending, digitalZoom = shotZoom)
            } else {
                val file = File(app.cacheDir, "$baseName-$shotId.dng")
                val result = try {
                    withContext(Dispatchers.IO) {
                        val result = file.outputStream().buffered(1 shl 20).use {
                            controller.captureDng(
                                orientation, it, flash, settings.flashGuide(hiRes), burstFrames, preferRing, fix,
                                longExposure, mergeNote, streetMode = streetMode, streetShutter = streetShutter,
                                exposureEv = settings.exposureEv, manual = manual, highlightBracket = settings.burstHighlightBracket,
                                useMaxRes = hiRes && info?.hiRes != true, doubleExposure = doubleExposure,
                                onExposed = { exposed.complete(Unit); _longExposing.value = false },
                            ) { onShutter(screenFlash, exposed, shutterStartMs) }
                        }
                        fix?.let { addGps(Uri.fromFile(file), it) }
                        result
                    }
                } catch (t: Throwable) {
                    file.delete()
                    throw t
                }
                if (shutterStartMs > 0L) StartupTrace.markShutter("dngReady", SystemClock.elapsedRealtime() - shutterStartMs, "$baseName.dng")
                val exposureNs = result.result.get(CaptureResult.SENSOR_EXPOSURE_TIME) ?: 0L
                val postRawBoost = (result.result.get(CaptureResult.CONTROL_POST_RAW_SENSITIVITY_BOOST) ?: 100) / 100f
                Shot(shotId, Uri.fromFile(file), "$baseName.dng", file, settings, platform = platform, viewfinderKey = viewfinderKey, iso = isoOf(result.result), exposureNs = exposureNs, postRawBoost = postRawBoost, flashGuide = result.flashGuide, flashDistanceKnown = result.distanceKnown, meter = meter, effectiveFrames = result.effectiveFrames, highlightHeadroomEv = result.highlightHeadroomEv, hiRes = hiRes, compensationEv = result.compensationEv, description = result.description, frameNumber = frameNumber, cameraId = cameraId, hardwareDepth = result.depth, dualPixel = result.dualPixel, focusDiopters = result.result.get(CaptureResult.LENS_FOCUS_DISTANCE), digitalZoom = shotZoom)
            }
        } finally {
            exposed.complete(Unit)
        }
    }

    /**
     * Tags a lens without RAW's JPEG (still in sensor orientation, see CameraController.jpegStill) with the photo's
     * EXIF orientation, mirrored selfies included, and the location, as DngCreator tags a DNG. IO thread.
     */
    private fun tagJpeg(file: File, exifOrientation: Int, fix: Location?) {
        val exif = androidx.exifinterface.media.ExifInterface(file)
        exif.setAttribute(androidx.exifinterface.media.ExifInterface.TAG_ORIENTATION, exifOrientation.toString())
        fix?.let { exif.setGpsInfo(it) }
        exif.saveAttributes()
    }

    /**
     * Completes the DNG's GPS tags with the altitude, which DngCreator leaves out (see DngGps); the JPEG copies them
     * from the DNG. Best effort: DngCreator's latitude, longitude and time stay if this fails. IO thread.
     */
    private fun addGps(dng: Uri, fix: Location) {
        try {
            app.contentResolver.openFileDescriptor(dng, "rw")?.use { pfd ->
                val fd = pfd.fileDescriptor
                val done = DngGps.write(
                    gpsOf(fix), Os.fstat(fd).st_size,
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
                    write = { offset, bytes ->
                        var n = 0
                        while (n < bytes.size) n += Os.pwrite(fd, bytes, n, bytes.size - n, offset + n)
                    },
                )
                if (!done) Log.w(TAG, "DNG GPS: no GPS IFD to replace")
            }
        } catch (e: Exception) {
            Log.w(TAG, "DNG GPS", e)
        }
    }

    /**
     * Builds a small ([maxSide], ~160 px by default) sRGB copy of the live 512 px linear Rec.2020 viewfinder frame in <1 ms,
     * so Pure RAW shots still update the shutter thumbnail without decoding the DNG.
     */
    private fun viewfinderThumbnail(preview: app.rawboy.gl.PreviewImage, exposureEv: Float, maxSide: Int = 160): android.graphics.Bitmap? = runCatching {
        val srcW = preview.width
        val srcH = preview.height
        if (srcW <= 0 || srcH <= 0) return null
        val step = (maxOf(srcW, srcH) / maxSide).coerceAtLeast(1)
        val dstW = (srcW + step - 1) / step
        val dstH = (srcH + step - 1) / step
        val gain = 2f.pow(exposureEv)
        val buf = preview.pixels.duplicate().order(java.nio.ByteOrder.LITTLE_ENDIAN)
        val argb = IntArray(dstW * dstH)
        var out = 0
        for (y in 0 until dstH) {
            val sy = (y * step).coerceAtMost(srcH - 1)
            for (x in 0 until dstW) {
                val sx = (x * step).coerceAtMost(srcW - 1)
                val off = (sy * srcW + sx) * 6
                val r2020 = android.util.Half.toFloat(buf.getShort(off)) * gain
                val g2020 = android.util.Half.toFloat(buf.getShort(off + 2)) * gain
                val b2020 = android.util.Half.toFloat(buf.getShort(off + 4)) * gain
                // Linear Rec.2020 -> sRGB, soft Reinhard roll-off, sRGB gamma.
                val r = (1.6605f * r2020 - 0.5876f * g2020 - 0.0728f * b2020).coerceAtLeast(0f)
                val g = (-0.1246f * r2020 + 1.1329f * g2020 - 0.0083f * b2020).coerceAtLeast(0f)
                val b = (-0.0182f * r2020 - 0.1006f * g2020 + 1.1187f * b2020).coerceAtLeast(0f)
                val ri = (255f * (r / (1f + r)).pow(1f / 2.2f)).roundToInt().coerceIn(0, 255)
                val gi = (255f * (g / (1f + g)).pow(1f / 2.2f)).roundToInt().coerceIn(0, 255)
                val bi = (255f * (b / (1f + b)).pow(1f / 2.2f)).roundToInt().coerceIn(0, 255)
                argb[out++] = (0xff shl 24) or (ri shl 16) or (gi shl 8) or bi
            }
        }
        android.graphics.Bitmap.createBitmap(argb, dstW, dstH, android.graphics.Bitmap.Config.ARGB_8888)
    }.getOrNull()

    /** [fix] as GPS tags. Altitude above sea level: Android 14+ converts the fix's height above the ellipsoid. */
    private fun gpsOf(fix: Location): ExifMetadata.Gps {
        val altitude = when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE && fix.hasMslAltitude() -> fix.mslAltitudeMeters
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE && fix.hasAltitude() -> try {
                Location(fix).also { AltitudeConverter().addMslAltitudeToLocation(app, it) }.mslAltitudeMeters
            } catch (e: Exception) {
                fix.altitude
            }
            fix.hasAltitude() -> fix.altitude
            else -> Double.NaN
        }
        return ExifMetadata.Gps.of(fix.latitude, fix.longitude, altitude, fix.time)
    }

    override fun onCleared() {
        if (saveJob?.isActive == true) {
            saveJob?.cancel()
            CameraSettingsStore.save(app, _settings.value) // still pending: save now
        }
        location.stop()
        gimbal.close()
        thermal.stop()
        shutterSound.release()
        // Normally ended by stopRecording; never leave a take or the sensors running.
        rawTake?.let { take ->
            controller.rawVideoRecorder = null
            controller.motionListener = null
            runCatching { take.stop() }
        }
        motionFor?.let { r -> endMotion(r)?.finish(r.startNs, r.clockOffsetNs.takeIf { it != Long.MIN_VALUE } ?: 0L) }
        motionSensors?.stop()
        controller.close()
        histogramRenderer.close()
        qrExecutor.shutdown()
        trackExecutor.shutdown()
        subjectFinder.close()
        ShotSaver.detachView()
    }

    companion object {
        private const val TAG = "RawBoyCamera"
        /** A volume key and the gimbal's button closer together than this are one press sent twice. */
        private const val REMOTE_SAME_PRESS_MS = 400L
        private const val GLIDE_TICK_MS = 33L
        private const val VIDEO_EXPOSURE_LOG_MS = 2000L
        /** How often a RAW take's own gain moves while it eases ([easeVideoDigital]): about once a frame. */
        private const val EASE_TICK_MS = 33L
        /** Roughly how old a viewfinder copy is when the tracker has searched it (exposure, preview, readback). */
        private const val TRACK_COPY_AGE_NS = 70_000_000L
        /** How often heat and battery are read while the video torch is on. */
        private const val TORCH_CHECK_MS = 5_000L
        /** Logcat tag of the live noise gate's once-a-second line ([videoNoise]). */
        private const val NOISE_TAG = "RawBoyNoise"
        /** Subject tracking: starts, hiding, finding again, losses. */
        private const val TRACK_TAG = "RawBoyTrack"
        private const val NOISE_LOG_MS = 1000L
        internal const val TILT_ALPHA = 0.3f
        internal const val TILT_DEADBAND = 0.4f
        private const val DNG_MIME = "image/x-adobe-dng"
        /** Shown on switching to a lens without RAW (Settings › Cameras without RAW). */
        private const val NON_RAW_LENS_NOTE = "%s has no RAW: photos are developed from the phone's JPEG, lower quality than RAW"
        private const val SAVE_DELAY_MS = 500L
        /** How often the idle stage is checked ([IdlePolicy]). */
        private const val IDLE_TICK_MS = 1_000L
        /** How long a queued early shutter waits for the first AE frame after READY, and max age before expiring. */
        private const val EARLY_SHUTTER_FRAME_WAIT_MS = 350L
        private const val EARLY_SHUTTER_EXPIRY_MS = 1500L

        /** Screen flash: how long the frame is lit before the shot (screen at full brightness, AE caught up), and after the request. */
        private const val SCREEN_FLASH_SETTLE_MS = 450L

        private const val SCREEN_FLASH_HOLD_MS = 250L
        /** FlashProfile.screenFlashUntilExposed: at most this much longer for the still's result (a stuck capture). */
        private const val SCREEN_FLASH_MAX_WAIT_MS = 2000L
        /** After a lens's first analysed viewfinder frame, how long AE gets to settle before its raw is metered. */
        private const val RAW_METER_DELAY_MS = 300L

        /** Analysed frames (~300 ms each) a new lens meters before a carried AE LOCK locks again. */
        private const val RELOCK_AFTER_FRAMES = 4
        /** Smallest move of a tracked subject (share of the frame) that moves the focus point. */
        private const val MIN_FOCUS_MOVE = 0.004f
        /** At most this often a tracked subject's move goes to the camera as a new AF region. */
        private const val FOCUS_MOVE_INTERVAL_MS = 100L
        /** A second tap this soon (ms) and this near (share of the picture) is a double-tap: track. */
        private const val DOUBLE_TAP_MS = 300L
        private const val DOUBLE_TAP_REACH = 0.08f
        /** Most the live develop's exposure moves per update (~3 a second), EV. */
        /** After a shot the viewfinder's frames are still the exposure's manual ones for a moment: don't meter the scene from them. */
        /** The most the viewfinder's gain moves per analysed frame (about every 300 ms): 0.25 EV, so a stop takes over a second. */
        private val SCALE_FADE_STEP = 2f.pow(0.25f)
        private const val SCENE_KEY_SETTLE_MS = 2000L

        /** [seriesSessionKind]: finished photos, or raws at the sensor's usual size without depth. */
        private const val SERIES_JPEG = "jpeg"
        private const val SERIES_RAW = "raw"
        private const val SERIES_SETTLE_MS = 1000L
        private const val SERIES_HOLD_MS = 400L
        private const val SERIES_WARM_UP = 3
        private const val SERIES_WARM_UP_MS = 700L
        private const val MAX_EV_STEP = 0.3f

        /** Time constants (seconds) of the live as-shot white's ease: the phone's AWB swings faster than a picture should. */
        private const val PHOTO_WHITE_TAU = 1.5f
        private const val VIDEO_WHITE_TAU = 3f

        /**
         * The as-shot (temperature K, tint) eased from [last] towards [target] over [tau] seconds after [dtMs] (an
         * exponential approach, so any update rate gives the same pace). Temperature moves in mireds, which is how a
         * colour shift reads evenly. No [last] = the target at once.
         */
        internal fun easedWhite(last: Pair<Float, Float>?, target: Pair<Float, Float>, dtMs: Long, tau: Float): Pair<Float, Float> {
            if (last == null) return target
            val k = 1f - kotlin.math.exp(-(dtMs.coerceIn(0L, 5000L) / 1000f) / tau)
            val m0 = 1e6f / last.first.coerceAtLeast(1f)
            val m1 = 1e6f / target.first.coerceAtLeast(1f)
            return 1e6f / (m0 + (m1 - m0) * k) to (last.second + (target.second - last.second) * k)
        }

        /** The most the viewfinder's backlight lift moves per update (Shadows units): 0 to the full 80 in ~1.6 s. */
        private const val SHADOW_LIFT_STEP = 15f

        const val MIN_ZOOM = 1f

        /** Far-away viewing: 10x of the frame (digital, on top of the lens). */
        const val MAX_ZOOM = 10f

        /** Video: the most the viewfinder's exposure moves per update (~3 a second), so about 0.15 EV a second. */
        private const val VIDEO_EV_STEP = 0.05f

        /** Exposure is metered on the middle half of the frame's width and height (owner's choice), unless tapped. */
        internal val METER_CENTRE = MeterArea.Centre(0.5f)

        /** Camera grain is twice as fine as the film-scaled default (owner's preference). */
        internal const val GRAIN_SIZE_SCALE = 0.5f

        /** The soft B&W stocks have finer grain. */
        /** How the viewfinder from RAW takes out the colour noise that a photo of [developed] gets the whole denoise for. */
        internal val RAW_VIEWFINDER_CHROMA = VideoDenoiseLevel.OPTIMAL

        internal fun rawViewfinderChroma(developed: DevelopParams): Float =
            developed.effectiveColorDenoise / 100f * RAW_VIEWFINDER_CHROMA.strength

        internal fun grainSizeScale(s: CameraSettings): Float {
            val soft = s.monoMode && (s.look.id == Looks.TRIX_SOFT.id || s.look.id == Looks.DOUBLE_X_SOFT.id)
            return if (soft) GRAIN_SIZE_SCALE * 0.7f else GRAIN_SIZE_SCALE
        }

        /** Long side of the live histogram's copy: enough pixels for 64 bins, cheap every update. */
        private const val HISTOGRAM_SIZE = 128

        /** Brief settle delay before background-preloading adjacent stocks so startup and active swipes run uncontended. */
        private const val NEIGHBOR_PRELOAD_DELAY_MS = 150L

        /**
         * Half-size grain partly averages out when the photo is saved at 3000 px (area downscale ×1.36): measured
         * std 0.83 -> 0.62 (simulation of the shader's grain), so it's raised to look as strong as before.
         * At full size each pixel is a point sample: no loss. B&W mode has [MONO_GRAIN] times the grain, and
         * [FILM_MONO_GRAIN] times that with Film on too.
         */
        internal fun grainStrength(s: CameraSettings) = (if (s.smallExport) 1.34f else 1f) *
            (if (s.monoMode) MONO_GRAIN else 1f) * (if (s.filmMono) FILM_MONO_GRAIN else 1f)

        /** B&W mode's grain on top of the mono stock's (owner's choice, 2026-10-31: the looks' own read too clean). */
        internal const val MONO_GRAIN = 3f

        /** Film + B&W: [MONO_GRAIN] times this (owner's choice, 2026-10-31: grainier than plain B&W). */
        internal const val FILM_MONO_GRAIN = 1.5f

        private fun isoOf(r: android.hardware.camera2.CaptureResult): Float =
            (r.get(android.hardware.camera2.CaptureResult.SENSOR_SENSITIVITY) ?: 0).toFloat()
        val JPEG_NAMING = OutputNaming(folder = Edition.FOLDER, suffix = Edition.JPEG_SUFFIX)
        private val pendingSwept = java.util.concurrent.atomic.AtomicBoolean(false)
        val RAW_NAMING = OutputNaming(folder = Edition.FOLDER + "/RAW", suffix = "")

        /**
         * Camera face rectangles as a coarse skin mask for metering (SceneAnalyzer meters skin and
         * sizes faces from it): an ellipse in the middle of each face box.
         */
        private fun faceMask(faces: List<android.graphics.RectF>, base: ViewfinderBase): SkinMask {
            val w = 64
            val h = max(1, (64f * base.base.height / base.base.width).toInt())
            val data = ByteBuffer.allocateDirect(w * h * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
            var diameter = 0f
            for (face in faces) {
                diameter = max(diameter, face.width() * base.base.fullWidth)
                val cx = face.centerX() * w
                val cy = face.centerY() * h
                val rx = face.width() * w * 0.35f
                val ry = face.height() * h * 0.35f
                if (rx <= 0f || ry <= 0f) continue
                for (y in 0 until h) for (x in 0 until w) {
                    val dx = (x + 0.5f - cx) / rx
                    val dy = (y + 0.5f - cy) / ry
                    if (dx.pow(2) + dy.pow(2) <= 1f) data.put(y * w + x, 1f)
                }
            }
            return SkinMask(w, h, data, sigmaPx = 3f, hasSkin = diameter > 0f, faceDiameterPx = diameter)
        }
    }
}

/**
 * Smooths device tilt readings ([degrees] clockwise from upright portrait, 0..359, or null when flat) into a
 * continuous angle in degrees (tenths of a degree, snapped within [deadband] of each 90° upright) without wrapping
 * modulo 90° or jumping across 360°.
 */
internal class TiltFilter(
    private val alpha: Float = CameraViewModel.TILT_ALPHA,
    private val deadband: Float = CameraViewModel.TILT_DEADBAND,
) {
    private var sinSum = Float.NaN
    private var cosSum = 0f
    private var last = 0f

    fun reset() {
        sinSum = Float.NaN
    }

    fun update(degrees: Int?): Float? {
        if (degrees == null) {
            reset()
            return null
        }
        // Low-pass the raw angle as a unit vector (so 359 -> 1 degrees doesn't average through 180): an exponential
        // filter, alpha 0.3 per ~60 ms sensor step (about a 0.2 s time constant): steady, still follows a turn.
        val r = Math.toRadians(degrees.toDouble())
        if (sinSum.isNaN()) {
            sinSum = sin(r).toFloat()
            cosSum = cos(r).toFloat()
        } else {
            sinSum += alpha * (sin(r).toFloat() - sinSum)
            cosSum += alpha * (cos(r).toFloat() - cosSum)
        }
        val smooth = Math.toDegrees(atan2(sinSum.toDouble(), cosSum.toDouble())).toFloat()
        val nearest = (smooth / 90f).roundToInt() * 90f
        // Deadband: a hair either side of straight reads as straight, so the line doesn't tremble at zero.
        val snapped = if (abs(smooth - nearest) < deadband) nearest else smooth
        var delta = (snapped - last) % 360f
        if (delta > 180f) delta -= 360f else if (delta <= -180f) delta += 360f
        // Tenths of a degree: the screen isn't redrawn for sensor noise below that.
        val next = ((last + delta) * 10f).roundToInt() / 10f
        last = next
        return next
    }
}
