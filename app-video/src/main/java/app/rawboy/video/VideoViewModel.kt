package app.rawboy.video

import android.Manifest
import android.app.Application
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.SurfaceTexture
import android.net.Uri
import android.os.BatteryManager
import android.os.Environment
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import app.rawboy.auto.looks.FilmLooks
import app.rawboy.auto.looks.Look
import app.rawboy.develop.DevelopParams
import app.rawboy.film.FilmData
import app.rawboy.film.FilmStocks
import app.rawboy.rawvideo.TorchRules
import app.rawboy.rawvideo.VideoDenoise
import app.rawboy.track.SubjectFinder
import app.rawboy.track.SubjectTracker
import app.rawboy.gimbal.ExposureGlide
import app.rawboy.gimbal.Gimbal
import app.rawboy.gimbal.GimbalEvent
import app.rawboy.gimbal.ViewAngles
import app.rawboy.gl.GlProgramCache
import app.rawboy.gl.RawPreviewFrames
import app.rawboy.gl.ShaderParams
import app.rawboy.gl.VideoTransfer
import app.rawboy.gl.ViewfinderRenderer
import app.rawboy.lens.LensInfo
import app.rawboy.lens.LensTransform
import app.rawboy.video.capture.AudioWavRecorder
import app.rawboy.video.capture.LiveHwVideoRecorder
import app.rawboy.video.capture.RawVideoCameraController
import app.rawboy.video.capture.SsdRules
import app.rawboy.video.capture.SsdStore
import app.rawboy.video.capture.SubjectFollower
import app.rawboy.video.capture.TakeStore
import app.rawboy.video.capture.TakeSummary
import app.rawboy.video.capture.ThermalMonitor
import app.rawboy.video.diagnostics.OnboardingProbeRunner
import app.rawboy.video.diagnostics.VerdictItem
import app.rawboy.video.playback.ExportResolution
import app.rawboy.video.playback.ExportSettings
import app.rawboy.video.playback.GradedClipExporter
import app.rawboy.video.playback.GradedMp4Exporter
import app.rawboy.video.playback.VideoClip
import app.rawboy.video.playback.VideoClipLibrary
import app.rawboy.video.playback.VideoClipPlayer
import app.rawboy.video.playback.VideoClipRules
import app.rawboy.video.playback.StabilizedMp4Exporter
import app.rawboy.video.playback.PublicTakeExporter
import app.rawboy.video.transfer.TransferSession
import app.rawboy.video.playback.RawClipPlayer
import app.rawboy.video.raw.RawVideoNative
import app.rawboy.video.raw.RbrawFormat
import app.rawboy.video.raw.RbrawFrameMeta
import app.rawboy.video.raw.RbrawWriterStats
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.log2
import kotlin.math.pow
import kotlin.math.round
import kotlin.math.roundToInt

/** [VIDEO]: grading a recorded MP4 (a Log HEVC/AV1 clip or any video picked), see [VideoClipPlayer]. */
enum class AppScreen { CAPTURE, CLIPS, PLAYER, VIDEO, TRANSFER }

enum class MonitorMode(val label: String, val chipLabel: String) {
    /** Full Film/AgX shader live in standby and while recording. */
    GRADED("Film Look", "MON Film"),

    /** Full Film/AgX look while framing; switches to low-power ungraded 12 fps preview while recording. */
    FAST_ON_REC("Fast on REC", "MON Auto"),

    /** Always use low-power ungraded Rec.709 preview (and 12 fps preview while recording). */
    FAST_ALWAYS("Fast Raw", "MON Fast"),
    ;

    /** Every how many preview frames are shown while recording. */
    val previewStride: Int get() = if (this == GRADED) 1 else 2
}

/** What a new install monitors with: the full look while framing, the fast preview while recording. */
val DEFAULT_MONITOR_MODE = MonitorMode.FAST_ON_REC

data class VideoUiState(
    val screen: AppScreen = AppScreen.CAPTURE,
    val lenses: List<RawVideoCameraController.RawLens> = emptyList(),
    val activeLens: RawVideoCameraController.RawLens? = null,
    val cropPreset: RbrawFormat.CropPreset = RbrawFormat.CropPreset.UHD_4K_16_9,
    /** Recording codec / compression mode (default: L10 Lossless — current behavior). */
    val recordingCodec: RbrawFormat.RecordingCodec = RbrawFormat.RecordingCodec.LOSSLESS10,
    /** Bitrate / GOP preset when [recordingCodec] is live hardware Apple Log (HEVC / AV1). */
    val hwBitratePreset: RbrawFormat.HwBitratePreset = RbrawFormat.HwBitratePreset.STANDARD,
    /** Camera2 sensor bus format (default: RAW16 `RAW_SENSOR`). */
    val sensorBusFormat: RbrawFormat.SensorBusFormat = RbrawFormat.SensorBusFormat.RAW16,
    /** True when the device exposes a hardware AV1 video encoder (e.g. Pixel 8/9/10). */
    val hwAv1Supported: Boolean = false,
    /** True when [activeLens] advertises `ImageFormat.RAW10` at its full RAW size. */
    val activeLensSupportsRaw10: Boolean = false,
    /** Recording rate: 24 (cinema) or 30 fps. */
    val frameRate: RbrawFormat.FrameRate = RbrawFormat.FrameRate.FPS_24,
    /** Record gyro/OIS motion data beside each take (needed for stabilized export). Off: it slowed capture down. */
    val motionData: Boolean = false,
    /** Lock exposure and white balance when a take starts (unlocked again when it stops, if it was unlocked before). */
    val lockOnRecord: Boolean = false,
    /** The lock came from a long press on the viewfinder (the HUD shows it on the spot). */
    val lockedAtSpot: Boolean = false,
    val monitorMode: MonitorMode = DEFAULT_MONITOR_MODE,
    val exposure: RawVideoCameraController.ExposureControl = RawVideoCameraController.ExposureControl(),
    val telemetry: RawVideoCameraController.LiveTelemetry = RawVideoCameraController.LiveTelemetry(),
    val viewfinderFrame: ViewfinderRenderer.Frame? = null,
    val shaderParams: ShaderParams? = null,
    val looks: List<Look> = FilmLooks.ALL,
    val selectedLook: Look = FilmLooks.ALL.firstOrNull { it.id == "vision250d" } ?: FilmLooks.PORTRA_400,
    /** Capture's Mon EV: brightens the viewfinder only, never a recording or an export. */
    val monitorExposureEv: Float = 0.0f,
    /** The player's Exposure: part of the grade, so it goes into MP4 exports (kept apart from [monitorExposureEv]). */
    val playerExposureEv: Float = 0.0f,
    /** The player's Warmth (the grade's white balance shift). */
    val monitorWarmth: Float = 0.0f,
    val recording: Boolean = false,
    val recordingElapsedSec: Long = 0L,
    val writerStats: RbrawWriterStats = RbrawWriterStats(),
    val audioLeftDb: Float = -60f,
    val audioRightDb: Float = -60f,
    val audioEnabled: Boolean = true,
    val audioActiveSource: String = "",
    /** The active lens has a torch (flash LED). */
    val torchAvailable: Boolean = false,
    /** The torch is on ([TorchRules]); never remembered, it goes out whenever the camera closes. */
    val torchOn: Boolean = false,
    val thermalLevel: ThermalMonitor.Level = ThermalMonitor.Level.COOL,
    /** Phone (battery) temperature in °C, NaN until read. */
    val temperatureC: Float = Float.NaN,
    /** Android's thermal headroom (1.0 = heavy throttling ahead), NaN when the phone doesn't report it. */
    val thermalHeadroom: Float = Float.NaN,
    /** Highest temperature during the take being recorded. */
    val takeMaxTemperatureC: Float = Float.NaN,
    /** Free space where the next take goes (the drive when [recordToSsd]). */
    val availableBytes: Long = 0L,
    /** Free space on the phone itself. */
    val phoneFreeBytes: Long = 0L,
    val remainingSec: Long = 0L,
    val estimatedMBps: Double = 132.0,
    val takes: List<TakeSummary> = emptyList(),
    /** Record new takes to the external drive (SSD) instead of the phone. */
    val recordToSsd: Boolean = false,
    /** The drive folder takes go to ("T7/RawBoy"), or null before one is chosen. */
    val ssdLabel: String? = null,
    val ssdConnected: Boolean = false,
    /** Free space on the drive, or -1 when unknown. */
    val ssdFreeBytes: Long = -1L,
    /** Last drive speed test (MiB/s), or null. */
    val ssdMeasuredMBps: Double? = null,
    /** Takes in the drive folder (shown in Clips while it is plugged in). */
    val ssdTakes: List<TakeSummary> = emptyList(),
    /** With the drive missing, record to the phone (true) or don't record. */
    val ssdFallbackToPhone: Boolean = true,
    val ssdBenchmarkRunning: Boolean = false,
    val ssdBenchmarkText: String? = null,
    /** Speed over the last second of the drive test, shown while it runs. */
    val ssdLiveMBps: Double? = null,
    // Playback state
    val playerTake: TakeSummary? = null,
    val playerFrameCount: Int = 0,
    val playerFrameIndex: Int = 0,
    val playerFrameMeta: RbrawFrameMeta? = null,
    val playerPlaying: Boolean = false,
    val playerFastPreview: Boolean = false,
    val playerViewfinderFrame: ViewfinderRenderer.Frame? = null,
    val exportStatus: String? = null,
    /** The take whose MP4 export options are showing, with the choices. */
    val exportDialogTake: TakeSummary? = null,
    val exportSettings: ExportSettings = ExportSettings(),
    val exportStabilizeUnavailableReason: String? = null,
    /** Shown under Stabilization when it is on and the take will be stabilized from the picture (no gyro data). */
    val exportStabilizeNote: String? = null,
    // Recorded MP4s (AppScreen.VIDEO)
    /** Videos in Movies/RawBoy Video (Log recordings and graded exports), newest first. */
    val videoClips: List<VideoClip> = emptyList(),
    val clip: VideoClip? = null,
    /** How the open clip is decoded (guessed from its name and tags; the input chips change it). */
    val clipTransfer: VideoTransfer = VideoTransfer.APPLE_LOG,
    val clipDurationMs: Long = 0L,
    val clipPositionMs: Long = 0L,
    val clipPlaying: Boolean = false,
    val clipFrame: ViewfinderRenderer.Frame? = null,
    /** The clip whose MP4 export options are showing. */
    val exportDialogClip: VideoClip? = null,
    // Diagnostics / Phase 0 & Phone Onboarding Probe
    val showDiagnostics: Boolean = false,
    val diagnosticsText: String = "",
    val benchmarkRunning: Boolean = false,
    val benchmarkMBps: Double? = null,
    val fuseBenchmarkMBps: Double? = null,
    val probeRunning: Boolean = false,
    val darkProbeRunning: Boolean = false,
    val probeProgress: Float = 0f,
    val probeStatus: String? = null,
    val probeVerdicts: List<VerdictItem> = emptyList(),
    val probeBundleReady: Boolean = false,
    val probeIncludeSampleDng: Boolean = false,
    /** Send to PC (AppScreen.TRANSFER). */
    val transfer: TransferSession.State = TransferSession.State(),
    /** The Osmo Mobile gimbal is switched on (Format tray); remembered. */
    val gimbalOn: Boolean = false,
    val gimbalStatus: Gimbal.Status = Gimbal.Status.OFF,
    /** Name of the gimbal connected last, which is the one waited for. */
    val gimbalName: String? = null,
    /** A subject is being followed: focus stays on it, and the gimbal turns after it. */
    val following: Boolean = false,
    /** The gimbal's slider moves the exposure now, or did a moment ago. */
    val exposureGliding: Boolean = false,
    val toastMessage: String? = null,
) {
    val isCaptureFastActive: Boolean
        get() = monitorMode == MonitorMode.FAST_ALWAYS || (monitorMode == MonitorMode.FAST_ON_REC && recording)

    val captureDisplayFrame: ViewfinderRenderer.Frame?
        get() = if (isCaptureFastActive) {
            viewfinderFrame?.copy(scale = fastPreviewGain(telemetry.postRawBoost, monitorExposureEv))
        } else {
            viewfinderFrame
        }

    val captureDisplayParams: ShaderParams?
        get() = if (isCaptureFastActive) null else shaderParams

    val playerDisplayFrame: ViewfinderRenderer.Frame?
        get() = if (playerFastPreview) {
            playerViewfinderFrame?.copy(scale = fastPreviewGain(playerFrameMeta?.postRawBoost ?: 100, playerExposureEv))
        } else {
            playerViewfinderFrame
        }

    val playerDisplayParams: ShaderParams?
        get() = if (playerFastPreview) null else shaderParams

    private fun fastPreviewGain(postRawBoost: Int, exposureEv: Float): Float {
        val boost = (postRawBoost / 100.0).coerceIn(1.0, 8.0)
        return (boost * 2.0.pow(exposureEv.toDouble())).toFloat().coerceIn(0.125f, 16f)
    }
}

class VideoViewModel(private val app: Application) : AndroidViewModel(app) {
    val captureRawFrames = RawPreviewFrames(poolSize = 3)
    val playerRawFrames = RawPreviewFrames(poolSize = 2)

    private val takeStore = TakeStore(app)
    private val ssdStore = SsdStore(app)
    private val transfer = TransferSession(app, ssdStore, viewModelScope)
    private val onboardingProbe = OnboardingProbeRunner(app, takeStore, ssdStore)
    private var probeCancelFlag = AtomicBoolean(false)
    private var lastProbeOutcome: OnboardingProbeRunner.Outcome? = null

    /** Between onActivityResume and onActivityPause (main thread). */
    private var activityResumed = false

    /**
     * An onboarding or dark-frame probe has the camera (main thread): the live camera stays stopped, and the probe
     * starts it again when it ends, if the app is in front then. A start while it runs would fight the probe for the
     * device; a start from the probe while the app is in the background would leave `started` set with no camera
     * open, so the next resume's start did nothing and the viewfinder stayed black.
     */
    private var probeHoldsCamera = false

    /** Starts the live camera unless a probe has it. */
    private fun startLiveCamera() {
        if (!probeHoldsCamera) camera.start()
    }
    /** The drive take being recorded, or null when recording to the phone. */
    private var activeSsd: SsdStore.Recording? = null
    private val camera = RawVideoCameraController(app, captureRawFrames)
    private val thermal = ThermalMonitor(app, onStatus = { level ->
        _ui.update { it.copy(thermalLevel = level) }
        follower.saving = level >= ThermalMonitor.Level.SEVERE
        if (level.isWarning && _ui.value.torchOn) turnTorchOff(TorchRules.Off.HOT)
        if (level.shouldStop && _ui.value.recording) {
            stopRecording(reason = "Stopped: device reached thermal limit")
        }
    }, onTemperature = { r ->
        _ui.update {
            it.copy(
                temperatureC = r.batteryC,
                thermalHeadroom = r.headroom,
                takeMaxTemperatureC = if (it.recording && !r.batteryC.isNaN()) {
                    if (it.takeMaxTemperatureC.isNaN()) r.batteryC else maxOf(it.takeMaxTemperatureC, r.batteryC)
                } else it.takeMaxTemperatureC,
            )
        }
    })

    private val filmCache = ConcurrentHashMap<String, FilmData>()
    /** [rebuildShaderParams] runs overlap (the first one loads the film from storage), and an older one must not replace a newer one's. */
    private val shaderParamsOrder = NewestWins()
    private val _ui = MutableStateFlow(VideoUiState())
    val ui: StateFlow<VideoUiState> = _ui.asStateFlow()

    private var audioRecorder: AudioWavRecorder? = null
    private var activeTakeDir: File? = null
    private var activeRbrawFile: File? = null
    private var activeWavFile: File? = null
    private var recordingStartMs: Long = 0L
    private var statsJob: Job? = null

    private var clipPlayer: RawClipPlayer? = null

    /** The recorded MP4 being graded, its viewfinder texture (kept for a player made after it) and position poll. */
    private var videoPlayer: VideoClipPlayer? = null
    private var videoSurface: SurfaceTexture? = null
    private var videoPollJob: Job? = null

    private val settings = app.getSharedPreferences("video_settings", android.content.Context.MODE_PRIVATE)
    /** The lock was switched on by [lockOnRecord] for this take, so stopping it unlocks. */
    private var lockedForTake = false
    private var lockJob: Job? = null

    /** Physical clockwise device rotation (0, 90, 180, 270), updated by OrientationEventListener even when auto-rotate is off. */
    @Volatile
    var deviceDegrees: Int = 0

    @Volatile
    private var lastAppliedBoostEv: Float = 0f

    /** A DJI Osmo Mobile: its buttons work the camera, and it turns after the followed subject. */
    val gimbal = Gimbal(app) { event -> viewModelScope.launch { onGimbalEvent(event) } }

    private val followExecutor = Executors.newSingleThreadExecutor { r -> Thread(r, "RawBoy-track") }

    /** Finds people and animals for the [follower]. */
    private val subjectFinder = SubjectFinder(app)

    /** Follows a subject in the viewfinder: focus stays on it, and the gimbal turns after it. */
    val follower = SubjectFollower(
        listener = object : SubjectFollower.Listener {
            override fun onSeen(sight: SubjectTracker.Sight) = turnGimbal(sight)
            override fun onFocus(x: Float, y: Float) = camera.followFocus(x, y)
            override fun onEnded(why: SubjectFollower.End) {
                gimbal.unfollow()
                camera.clearFocusLock()
                showToast(if (why == SubjectFollower.End.LOST) "Subject lost: autofocus" else "Not enough detail to track")
            }
        },
        executor = followExecutor,
        clock = SystemClock::uptimeMillis,
        log = { Log.i(TRACK_TAG, it) },
        finder = subjectFinder,
        looks = subjectFinder.looks,
    )

    // Both are set in `init` by restoreSettings, so they have to be declared above it.
    /** Remembers the crop preset active before turning GYRO on, so turning GYRO off restores it unless the user changed crop manually. */
    private var cropPresetBeforeGyro: RbrawFormat.CropPreset? = null

    /** The saved lens, when this phone still has it. */
    private var restoredLens: RawVideoCameraController.RawLens? = null

    init {
        viewModelScope.launch { transfer.state.collect { s -> _ui.update { it.copy(transfer = s) } } }
        // Linked shader binaries on disk: without them every viewfinder (Capture, Player, each clip opened) compiled the
        // develop shader again, ~2.5 s of black on a Pixel 9 Pro.
        GlProgramCache.init(app.cacheDir)
        _ui.update {
            it.copy(
                lockOnRecord = settings.getBoolean(KEY_LOCK_ON_RECORD, false),
                gimbalOn = settings.getBoolean(KEY_GIMBAL, false) && gimbal.hasPermission(),
            )
        }
        viewModelScope.launch { gimbal.known.collect { name -> _ui.update { it.copy(gimbalName = name) } } }
        viewModelScope.launch {
            gimbal.status.collect { status ->
                _ui.update { it.copy(gimbalStatus = status) }
                if (status == Gimbal.Status.CONNECTED) {
                    showToast("Gimbal connected")
                    // The trigger comes next: the models would take a moment to load then.
                    subjectFinder.warmUp()
                }
            }
        }
        viewModelScope.launch { follower.following.collect { on -> _ui.update { it.copy(following = on) } } }
        restoreSettings()
        // Denoise on export is opt-in and remembered: the last choice comes back, Off the first time.
        val savedDenoise = VideoDenoise.Level.entries.firstOrNull { it.name == settings.getString(KEY_EXPORT_DENOISE, null) }
        if (savedDenoise != null) _ui.update { it.copy(exportSettings = it.exportSettings.copy(denoise = savedDenoise)) }
        camera.onTelemetry = { tel ->
            _ui.update { it.copy(telemetry = tel) }
            val boostEv = boostToEv(tel.postRawBoost)
            if (kotlin.math.abs(boostEv - lastAppliedBoostEv) >= 0.08f && _ui.value.screen == AppScreen.CAPTURE) {
                lastAppliedBoostEv = boostEv
                rebuildShaderParams()
            }
        }
        camera.onViewfinderFrame = { frame ->
            _ui.update { it.copy(viewfinderFrame = frame) }
            rebuildShaderParams()
        }
        camera.onError = { msg ->
            showToast(msg)
        }

        val initialLens = restoredLens ?: camera.activeLens
        val hwCaps = runCatching { LiveHwVideoRecorder.queryHardwareEncoders() }.getOrNull()
        _ui.update {
            it.copy(
                lenses = camera.lenses,
                activeLens = initialLens,
                torchAvailable = initialLens?.let(camera::hasTorch) == true,
                hwAv1Supported = hwCaps?.av1Name != null,
                activeLensSupportsRaw10 = initialLens?.let(camera::supportsRaw10) == true,
                takes = takeStore.listTakes(),
            )
        }
        _ui.update { it.copy(
                recordToSsd = ssdStore.recordToSsd,
                ssdMeasuredMBps = ssdStore.measuredMBps,
                ssdFallbackToPhone = ssdStore.fallbackToPhone,
            ) }
        restoreCameraSettings(initialLens)
        saveSettingsOnChange()
        refreshStorageEstimate()
        refreshSsd()
        rebuildShaderParams()
        thermal.start()
    }

    /** Puts the choices of the last run into the UI state, before the camera is told about them. */
    private fun restoreSettings() {
        val saved = SavedSettings.from { settings.getString(it, null) }
        restoredLens = camera.lenses.firstOrNull { SavedSettings.lensKey(it.cameraId, it.physicalId) == saved.lens }
        cropPresetBeforeGyro = saved.cropBeforeGyro
        _ui.update {
            it.copy(
                cropPreset = saved.crop,
                recordingCodec = saved.codec,
                hwBitratePreset = saved.hwBitrate,
                sensorBusFormat = saved.sensorBus,
                frameRate = saved.frameRate,
                motionData = saved.motionData,
                monitorMode = saved.monitorMode,
                selectedLook = it.looks.firstOrNull { look -> look.id == saved.look } ?: it.selectedLook,
                exportSettings = it.exportSettings.copy(
                    resolution = SavedSettings.exportResolution(settings.getString(SavedSettings.EXPORT_RESOLUTION, null))
                        ?: it.exportSettings.resolution,
                    bitrate = SavedSettings.exportBitrate(settings.getString(SavedSettings.EXPORT_BITRATE, null))
                        ?: it.exportSettings.bitrate,
                    stabilize = settings.getBoolean(SavedSettings.EXPORT_STABILIZE, it.exportSettings.stabilize),
                ),
            )
        }
    }

    /** Hands the restored choices to the camera, dropping what [lens] (or the phone) can't do. */
    private fun restoreCameraSettings(lens: RawVideoCameraController.RawLens?) {
        val state = _ui.value
        val codec = state.recordingCodec.takeIf { it != RbrawFormat.RecordingCodec.LOG_AV1 || state.hwAv1Supported }
            ?: RbrawFormat.RecordingCodec.LOSSLESS10
        val bus = state.sensorBusFormat.takeIf { lens != null && camera.supportsRaw10(lens) } ?: RbrawFormat.SensorBusFormat.RAW16
        val rate = state.frameRate.takeIf { lens == null || camera.supports(lens, it) } ?: RbrawFormat.FrameRate.FPS_24
        restoredLens?.let(camera::selectLens)
        camera.setCropPreset(state.cropPreset)
        camera.setSensorBusFormat(bus)
        camera.setFrameRate(rate)
        camera.setMotionData(state.motionData)
        camera.previewStrideWhileRecording = state.monitorMode.previewStride
        _ui.update { it.copy(recordingCodec = codec, sensorBusFormat = bus, frameRate = rate) }
    }

    /** Saves the capture choices whenever one of them changes, whatever changed it. */
    private fun saveSettingsOnChange() {
        viewModelScope.launch {
            _ui.map { state ->
                SavedSettings(
                    lens = state.activeLens?.let { SavedSettings.lensKey(it.cameraId, it.physicalId) },
                    crop = state.cropPreset,
                    codec = state.recordingCodec,
                    hwBitrate = state.hwBitratePreset,
                    sensorBus = state.sensorBusFormat,
                    frameRate = state.frameRate,
                    motionData = state.motionData,
                    cropBeforeGyro = cropPresetBeforeGyro,
                    monitorMode = state.monitorMode,
                    look = state.selectedLook.id,
                )
            }.distinctUntilChanged().collect { saved ->
                val edit = settings.edit()
                saved.toStrings().forEach { (key, value) -> edit.putString(key, value) }
                edit.apply()
            }
        }
    }

    fun onPermissionsReady(hasAudio: Boolean) {
        _ui.update { it.copy(audioEnabled = hasAudio) }
        if (_ui.value.screen == AppScreen.CAPTURE) {
            startLiveCamera()
        }
    }

    fun onSurfaceTexture(st: SurfaceTexture) {
        camera.setSurfaceTexture(st)
    }

    fun onActivityPause() {
        activityResumed = false
        probeCancelFlag.set(true)
        if (_ui.value.recording) {
            stopRecording(reason = "Recording finalized on pause")
        }
        clipPlayer?.pause()
        videoPlayer?.pause()
        stopCamera()
        updateGimbal()
    }

    fun onActivityResume(hasCamera: Boolean) {
        activityResumed = true
        updateGimbal()
        refreshStorageEstimate()
        if (!_ui.value.recording) refreshSsd()
        if (hasCamera && _ui.value.screen == AppScreen.CAPTURE) {
            startLiveCamera()
        }
    }

    fun selectLens(lens: RawVideoCameraController.RawLens) {
        if (_ui.value.recording) return
        if (lens != _ui.value.activeLens) stopFollowing()
        val supportsRaw10 = camera.supportsRaw10(lens)
        val bus = if (supportsRaw10) _ui.value.sensorBusFormat else RbrawFormat.SensorBusFormat.RAW16
        camera.setSensorBusFormat(bus)
        camera.selectLens(lens)
        // A lens that can't stream raw at 30 fps goes back to 24.
        val rate = _ui.value.frameRate.takeIf { camera.supports(lens, it) } ?: RbrawFormat.FrameRate.FPS_24
        camera.setFrameRate(rate)
        val hasTorch = camera.hasTorch(lens)
        if (!hasTorch && _ui.value.torchOn) setTorch(false)
        _ui.update {
            it.copy(
                activeLens = lens,
                torchAvailable = hasTorch,
                frameRate = rate,
                sensorBusFormat = bus,
                activeLensSupportsRaw10 = supportsRaw10,
            )
        }
        refreshStorageEstimate()
    }

    /** Switches between 24 and 30 fps (only to a rate the lens streams raw at). */
    fun toggleFrameRate() {
        if (_ui.value.recording) return
        val next = if (_ui.value.frameRate == RbrawFormat.FrameRate.FPS_24) RbrawFormat.FrameRate.FPS_30 else RbrawFormat.FrameRate.FPS_24
        val lens = _ui.value.activeLens
        if (lens != null && !camera.supports(lens, next)) {
            showToast("${lens.label} can't record raw at ${next.fps} fps")
            return
        }
        camera.setFrameRate(next)
        _ui.update { it.copy(frameRate = next) }
        refreshStorageEstimate()
    }

    fun selectCrop(preset: RbrawFormat.CropPreset) {
        if (_ui.value.recording) return
        cropPresetBeforeGyro = null
        if (preset != _ui.value.cropPreset) stopFollowing()
        camera.setCropPreset(preset)
        _ui.update { it.copy(cropPreset = preset) }
        refreshStorageEstimate()
    }

    fun selectRecordingCodec(codec: RbrawFormat.RecordingCodec) {
        if (_ui.value.recording) return
        if (codec == RbrawFormat.RecordingCodec.LOG_AV1 && !_ui.value.hwAv1Supported) {
            showToast("This phone has no hardware AV1 encoder")
            return
        }
        _ui.update { it.copy(recordingCodec = codec) }
        refreshStorageEstimate()
    }

    fun selectHwBitrate(preset: RbrawFormat.HwBitratePreset) {
        if (_ui.value.recording) return
        _ui.update { it.copy(hwBitratePreset = preset) }
        refreshStorageEstimate()
    }

    fun selectSensorBus(format: RbrawFormat.SensorBusFormat) {
        if (_ui.value.recording) return
        val lens = _ui.value.activeLens
        if (format == RbrawFormat.SensorBusFormat.RAW10 && (lens == null || !camera.supportsRaw10(lens))) {
            showToast("This lens does not support RAW10 bus")
            return
        }
        camera.setSensorBusFormat(format)
        _ui.update { it.copy(sensorBusFormat = format) }
    }

    /** Resets all capture, format, bandwidth, monitor, and exposure options back to their defaults. */
    fun restoreDefaults() {
        if (_ui.value.recording) return
        lockJob?.cancel()
        lockedForTake = false
        val defaultCrop = RbrawFormat.CropPreset.UHD_4K_16_9
        val defaultRate = RbrawFormat.FrameRate.FPS_24
        val defaultCodec = RbrawFormat.RecordingCodec.LOSSLESS10
        val defaultHwBitrate = RbrawFormat.HwBitratePreset.STANDARD
        val defaultBus = RbrawFormat.SensorBusFormat.RAW16
        val defaultExp = RawVideoCameraController.ExposureControl()
        val defaultLook = FilmLooks.ALL.firstOrNull { it.id == "vision250d" } ?: FilmLooks.PORTRA_400

        cropPresetBeforeGyro = null
        stopFollowing()
        camera.setCropPreset(defaultCrop)
        camera.setFrameRate(defaultRate)
        camera.setSensorBusFormat(defaultBus)
        camera.setMotionData(false)
        camera.previewStrideWhileRecording = DEFAULT_MONITOR_MODE.previewStride
        camera.updateExposure(defaultExp)
        ssdStore.recordToSsd = false
        settings.edit()
            .putBoolean(KEY_LOCK_ON_RECORD, false)
            .remove(SavedSettings.EXPORT_RESOLUTION)
            .remove(SavedSettings.EXPORT_BITRATE)
            .remove(SavedSettings.EXPORT_STABILIZE)
            .apply()

        _ui.update {
            it.copy(
                cropPreset = defaultCrop,
                recordingCodec = defaultCodec,
                hwBitratePreset = defaultHwBitrate,
                sensorBusFormat = defaultBus,
                frameRate = defaultRate,
                recordToSsd = false,
                motionData = false,
                lockOnRecord = false,
                lockedAtSpot = false,
                monitorMode = DEFAULT_MONITOR_MODE,
                exposure = defaultExp,
                selectedLook = defaultLook,
                monitorExposureEv = 0f,
                monitorWarmth = 0f,
                exportSettings = ExportSettings(denoise = it.exportSettings.denoise),
            )
        }
        refreshStorageEstimate()
        rebuildShaderParams()
        showToast("Restored default settings")
    }

    fun toggleMotionData() {
        if (_ui.value.recording) return
        val cur = _ui.value
        val on = !cur.motionData
        camera.setMotionData(on)
        val nextCrop = if (on) {
            if (cur.cropPreset != RbrawFormat.CropPreset.OPEN_GATE) {
                cropPresetBeforeGyro = cur.cropPreset
                RbrawFormat.CropPreset.OPEN_GATE
            } else cur.cropPreset
        } else {
            val saved = cropPresetBeforeGyro
            cropPresetBeforeGyro = null
            if (saved != null && cur.cropPreset == RbrawFormat.CropPreset.OPEN_GATE) saved else cur.cropPreset
        }
        if (nextCrop != cur.cropPreset) {
            stopFollowing()
            camera.setCropPreset(nextCrop)
        }
        _ui.update { it.copy(motionData = on, cropPreset = nextCrop) }
        if (nextCrop != cur.cropPreset) {
            refreshStorageEstimate()
            if (on) showToast("Gyro on · Open Gate 4:3 for 16:9 stabilization headroom")
        }
    }

    fun setMonitorMode(mode: MonitorMode) {
        camera.previewStrideWhileRecording = mode.previewStride
        _ui.update { it.copy(monitorMode = mode) }
    }

    fun togglePlayerFastPreview() {
        _ui.update { it.copy(playerFastPreview = !it.playerFastPreview) }
    }

    private fun activePixelFormat(): Int = _ui.value.recordingCodec.pixelFormat

    fun selectShutter(preset: RbrawFormat.ShutterPreset) {
        val cur = _ui.value.exposure
        val updated = if (preset == RbrawFormat.ShutterPreset.AUTO) {
            cur.copy(shutterPreset = preset, manualIso = null)
        } else {
            cur.copy(shutterPreset = preset, manualIso = cur.manualIso ?: _ui.value.telemetry.iso.coerceIn(50, 3200))
        }
        camera.updateExposure(updated)
        _ui.update { it.copy(exposure = updated) }
    }

    fun setManualIso(iso: Int?) {
        val cur = _ui.value.exposure
        val updated = if (iso == null) {
            cur.copy(manualIso = null, shutterPreset = RbrawFormat.ShutterPreset.AUTO)
        } else {
            val shutter = if (cur.shutterPreset == RbrawFormat.ShutterPreset.AUTO) {
                RbrawFormat.ShutterPreset.ANGLE_180
            } else cur.shutterPreset
            cur.copy(manualIso = iso, shutterPreset = shutter)
        }
        camera.updateExposure(updated)
        _ui.update { it.copy(exposure = updated) }
    }

    fun toggleAeLock() {
        lockJob?.cancel()
        setLock(!_ui.value.exposure.aeLocked)
    }

    private fun setLock(on: Boolean, atSpot: Boolean = false) {
        val cur = _ui.value.exposure
        if (!on) lockedForTake = false
        val updated = cur.copy(aeLocked = on)
        camera.updateExposure(updated)
        _ui.update { it.copy(exposure = updated, lockedAtSpot = on && atSpot) }
    }

    /**
     * Long press on the viewfinder: focus and expose for that spot, then lock exposure, focus and white balance there
     * once auto exposure has settled on it (~0.7 s, about 17 frames).
     */
    fun lockAt(nx: Float, ny: Float) {
        lockJob?.cancel()
        if (_ui.value.exposure.aeLocked) setLock(false)
        stopFollowing()
        camera.focusAt(nx, ny)
        lockJob = viewModelScope.launch {
            delay(LOCK_SETTLE_MS)
            setLock(true, atSpot = true)
        }
    }

    fun toggleLockOnRecord() {
        val on = !_ui.value.lockOnRecord
        settings.edit().putBoolean(KEY_LOCK_ON_RECORD, on).apply()
        _ui.update { it.copy(lockOnRecord = on) }
    }

    fun setEvCompensation(ev: Float) {
        val clamped = kotlin.math.round(ev.coerceIn(-3f, 3f) * 3f) / 3f
        val cur = _ui.value.exposure
        val updated = cur.copy(evCompensation = clamped)
        camera.updateExposure(updated)
        _ui.update { it.copy(exposure = updated) }
    }

    /** Closes the camera; the torch goes out with it and stays out when the camera opens again. */
    private fun stopCamera() {
        stopFollowing()
        if (_ui.value.torchOn) setTorch(false)
        camera.stop()
    }

    /** Watches the battery while the torch is on (heat comes through [thermal]). */
    private var torchGuard: Job? = null

    /** The torch button: the flash LED on or off, also mid-take. Refused when the phone is hot or the battery low. */
    fun toggleTorch() {
        val on = !_ui.value.torchOn
        if (on) {
            if (!_ui.value.torchAvailable) return
            torchOffReason()?.let {
                showToast(it.message)
                return
            }
        }
        setTorch(on)
    }

    private fun setTorch(on: Boolean) {
        camera.setTorch(on)
        _ui.update { it.copy(torchOn = on) }
        torchGuard?.cancel()
        torchGuard = if (on) viewModelScope.launch {
            while (isActive) {
                delay(TORCH_CHECK_MS)
                torchOffReason()?.let {
                    turnTorchOff(it)
                    break
                }
            }
        } else null
    }

    private fun turnTorchOff(why: TorchRules.Off) {
        Log.i(TAG, "torch off: $why")
        setTorch(false)
        showToast(why.message)
    }

    /** Why the torch can't be on now (heat, low battery unplugged), or null. */
    private fun torchOffReason(): TorchRules.Off? {
        val power = app.getSystemService(PowerManager::class.java)
        val battery = app.getSystemService(BatteryManager::class.java)
        return TorchRules.mustBeOff(
            runCatching { power.currentThermalStatus }.getOrDefault(-1),
            runCatching { battery.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) }.getOrDefault(-1),
            runCatching { battery.isCharging }.getOrDefault(false),
        )
    }

    fun toggleOis() {
        val cur = _ui.value.exposure
        val updated = cur.copy(oisEnabled = !cur.oisEnabled)
        camera.updateExposure(updated)
        _ui.update { it.copy(exposure = updated) }
    }

    /** A tap; a second one near it, with the gimbal connected, follows what is there. */
    fun focusAt(nx: Float, ny: Float) {
        val now = SystemClock.uptimeMillis()
        val last = lastTap
        val double = last != null && now - last.third <= DOUBLE_TAP_MS && hypot(nx - last.first, ny - last.second) <= DOUBLE_TAP_REACH
        lastTap = if (double) null else Triple(nx, ny, now)
        if (double && gimbal.status.value == Gimbal.Status.CONNECTED) {
            follower.start(nx, ny)
            return
        }
        stopFollowing()
        // A tap moves focus and the exposure point; a lock set by a long press stays (toggle AE LOCK to release it).
        camera.focusAt(nx, ny)
    }

    // ---- Gimbal ----

    /** The last tap on the picture (x, y, uptime ms), for the double tap. */
    private var lastTap: Triple<Float, Float, Long>? = null

    /** Turning it on needs the Bluetooth permission first: the activity asks for it, then calls this. */
    fun setGimbal(on: Boolean) {
        val allowed = on && gimbal.hasPermission()
        if (on && !allowed) showToast("No Bluetooth access: the gimbal can't connect")
        settings.edit().putBoolean(KEY_GIMBAL, allowed).apply()
        _ui.update { it.copy(gimbalOn = allowed) }
        updateGimbal()
    }

    /** Connected only while it is used: switched on and the app in front (or gone for a moment). */
    private fun updateGimbal() {
        when {
            !_ui.value.gimbalOn -> gimbal.stop()
            activityResumed -> gimbal.start()
            else -> gimbal.stop(soon = false)
        }
    }

    /** The viewfinder's small grey copies (GL thread), while a subject is followed. */
    fun onTrackLuma(width: Int, height: Int, luma: ByteArray) = follower.onLuma(width, height, luma, deviceDegrees)

    /** Stops following a subject; focus and exposure go back to the whole picture. */
    fun stopFollowing() {
        if (!follower.following.value) return
        follower.stop()
        gimbal.unfollow()
        camera.clearFocusLock()
    }

    /** The gimbal turns to keep the followed subject, now at [sight] of the picture, where it was; to another one it glides. */
    private fun turnGimbal(sight: SubjectTracker.Sight) {
        val state = _ui.value
        val lens = state.activeLens ?: return
        val frame = state.viewfinderFrame ?: return
        val (tanWidth, tanHeight) = ViewAngles.tangents(
            frame.fullWidth, frame.fullHeight, hypot(lens.rawSize.width.toFloat(), lens.rawSize.height.toFloat()), lens.eqFocalMm, 1f,
        )
        val degrees = deviceDegrees
        gimbal.see(
            ViewAngles.of(sight.x, sight.y, tanWidth, tanHeight, degrees, sight.sureX, sight.sureY),
            System.nanoTime() - TRACK_COPY_AGE_NS - sight.ageMs * 1_000_000, front = false, degrees, sight.changed,
        )
    }

    /** The last press of a record button that isn't on the screen (uptime ms), and whether the gimbal sent it. */
    private var lastRemoteRecord = 0L
    private var lastRemoteWasGimbal = false

    /**
     * Record from a volume key or the gimbal's red button. A gimbal paired in the phone's settings may send both for one
     * press: the second is dropped, or it would stop the take just started.
     */
    fun remoteRecord(fromGimbal: Boolean) {
        val now = SystemClock.uptimeMillis()
        val same = fromGimbal != lastRemoteWasGimbal && now - lastRemoteRecord < REMOTE_SAME_PRESS_MS
        lastRemoteRecord = now
        lastRemoteWasGimbal = fromGimbal
        if (same) return
        toggleRecording(ContextCompat.checkSelfPermission(app, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED)
    }

    private fun onGimbalEvent(event: GimbalEvent) {
        if (event == GimbalEvent.SliderHold(0)) {
            exposureGlide?.hold(0)
            return
        }
        val state = _ui.value
        if (!activityResumed || probeHoldsCamera || state.screen != AppScreen.CAPTURE || state.showDiagnostics) return
        when (event) {
            GimbalEvent.Shutter -> remoteRecord(fromGimbal = true)
            GimbalEvent.Track -> if (state.following) stopFollowing() else follower.start(0.5f, 0.5f, any = true)
            GimbalEvent.SwitchCamera -> {
                val next = state.lenses.indexOf(state.activeLens) + 1
                if (state.lenses.size > 1) selectLens(state.lenses[next % state.lenses.size])
            }
            GimbalEvent.SwitchMode -> Unit
            is GimbalEvent.SliderPush -> glideExposure { push(event.direction) }
            is GimbalEvent.SliderHold -> glideExposure { hold(event.direction) }
        }
    }

    private var exposureGlide: ExposureGlide? = null
    private var exposureGlideJob: Job? = null

    /**
     * The gimbal's slider moves the exposure gradually ([ExposureGlide]): the compensation of auto exposure, or with the
     * shutter set by hand the ISO.
     */
    private fun glideExposure(ask: ExposureGlide.() -> Unit) {
        exposureGlide?.takeIf { exposureGlideJob?.isActive == true }?.let {
            it.ask()
            return
        }
        val state = _ui.value
        val lens = state.activeLens ?: return
        val start = state.exposure
        val manual = start.manualIso != null || start.shutterPreset.isManual
        val iso = (start.manualIso ?: state.telemetry.iso).coerceIn(lens.isoRange.lower, lens.isoRange.upper)
        val step = lens.compensationStep
        val glide = if (manual) {
            ExposureGlide(0f, log2(lens.isoRange.lower / iso.toFloat())..log2(lens.isoRange.upper / iso.toFloat()), 0f)
        } else {
            ExposureGlide(start.evCompensation.coerceIn(lens.compensationRange), lens.compensationRange, step)
        }
        glide.ask()
        exposureGlide = glide
        exposureGlideJob?.cancel()
        exposureGlideJob = viewModelScope.launch {
            var set = start
            var last = SystemClock.uptimeMillis()
            _ui.update { it.copy(exposureGliding = true) }
            while (!glide.done) {
                delay(GLIDE_TICK_MS)
                // A finger, another lens or another screen has taken the exposure over.
                val now = _ui.value
                val same = now.exposure.evCompensation == set.evCompensation && now.exposure.manualIso == set.manualIso &&
                    now.exposure.shutterPreset == set.shutterPreset
                if (!same || now.activeLens != lens || now.screen != AppScreen.CAPTURE || !activityResumed) break
                val time = SystemClock.uptimeMillis()
                val ev = glide.advance(((time - last) / 1000f).coerceAtMost(0.1f))
                last = time
                // Only what the camera can tell apart: each change is a new request, while a take may be recording.
                val next = if (manual) {
                    val value = (iso * 2f.pow(ev)).roundToInt()
                    val from = set.manualIso ?: iso
                    if (abs(value - from) < from * MIN_ISO_CHANGE && !glide.done) continue
                    now.exposure.copy(manualIso = value.coerceIn(lens.isoRange.lower, lens.isoRange.upper))
                } else {
                    now.exposure.copy(evCompensation = round(ev / step) * step)
                }
                if (next == now.exposure) continue
                set = next
                camera.updateExposure(next)
                _ui.update { it.copy(exposure = next) }
            }
            exposureGlide = null
            delay(GLIDE_LINGER_MS)
            _ui.update { it.copy(exposureGliding = false) }
        }
    }

    fun selectLook(look: Look) {
        _ui.update { it.copy(selectedLook = look) }
        rebuildShaderParams()
    }

    fun setMonitorExposure(ev: Float) {
        _ui.update { it.copy(monitorExposureEv = ev.coerceIn(-2f, 2f)) }
        rebuildShaderParams()
    }

    fun setPlayerExposure(ev: Float) {
        _ui.update { it.copy(playerExposureEv = ev.coerceIn(-2f, 2f)) }
        rebuildShaderParams()
    }

    fun setMonitorWarmth(warmth: Float) {
        _ui.update { it.copy(monitorWarmth = warmth.coerceIn(-30f, 30f)) }
        rebuildShaderParams()
    }

    fun toggleRecording(hasAudioPermission: Boolean) {
        if (_ui.value.recording) {
            stopRecording()
        } else {
            startRecording(hasAudioPermission)
        }
    }

    private var recordingHwLog = false

    private fun startRecording(hasAudioPermission: Boolean) {
        if (_ui.value.recording) return
        val codec = _ui.value.recordingCodec
        if (codec.isHardwareLog) {
            val avail = takeStore.availableBytes()
            if (avail < MIN_FREE_BYTES) {
                showToast("Low storage (< 1 GB free)")
                return
            }
            if (_ui.value.lockOnRecord && !_ui.value.exposure.aeLocked) {
                lockJob?.cancel()
                setLock(true)
                lockedForTake = true
            }
            val ok = camera.startHwLogRecording(codec, _ui.value.hwBitratePreset, deviceDegrees, hasAudioPermission)
            if (!ok) {
                if (lockedForTake) setLock(false)
                return
            }
            recordingHwLog = true
            recordingStartMs = SystemClock.elapsedRealtime()
            _ui.update {
                it.copy(
                    recording = true,
                    recordingElapsedSec = 0L,
                    takeMaxTemperatureC = it.temperatureC,
                    writerStats = RbrawWriterStats(ringCapacity = 4),
                    audioActiveSource = if (hasAudioPermission) "AAC" else "OFF",
                )
            }
            statsJob?.cancel()
            statsJob = viewModelScope.launch {
                while (isActive && _ui.value.recording) {
                    delay(200)
                    val st = camera.currentWriterStats()
                    val elapsed = (SystemClock.elapsedRealtime() - recordingStartMs) / 1000L
                    val free = takeStore.availableBytes()
                    val lens = _ui.value.activeLens
                    val remSec = if (lens != null) {
                        RbrawFormat.estimatedRemainingSeconds(
                            free,
                            RbrawFormat.computeCrop(lens.rawSize.width, lens.rawSize.height, _ui.value.cropPreset),
                            fps = _ui.value.frameRate.fps,
                            codec = codec,
                            hwBitrate = _ui.value.hwBitratePreset,
                        )
                    } else 0L
                    _ui.update { cur ->
                        cur.copy(
                            recordingElapsedSec = elapsed,
                            writerStats = st ?: cur.writerStats,
                            availableBytes = free,
                            remainingSec = remSec,
                        )
                    }
                    if (st?.ioError == true) {
                        stopRecording(reason = "Stopped: hardware encoder error")
                        break
                    }
                    if (free in 0 until MIN_FREE_BYTES / 2) {
                        stopRecording(reason = "Stopped: storage full")
                        break
                    }
                }
            }
            return
        }

        recordingHwLog = false
        var chosen: SsdStore.Recording? = null
        val dir: File
        if (_ui.value.recordToSsd) {
            // The .rbraw goes straight to the drive; WAV, manifest and motion data are written on the phone and
            // copied next to it when the take stops (they are small, and the WAV header is patched at the end).
            var problem: String? = null
            chosen = ssdStore.startTake { problem = it }
            if (chosen != null && SsdRules.isFat32(chosen.fileSystemType)) {
                abandonSsdTake(chosen)
                chosen = null
                problem = "The SSD is FAT32, which stops every file at 4 GB (~30 s of 4K). Format it as exFAT."
            }
            val free = chosen?.freeBytes() ?: -1L
            if (chosen != null && free in 0 until MIN_FREE_BYTES) {
                abandonSsdTake(chosen)
                chosen = null
                problem = "SSD is almost full (< 1 GB free)"
            }
            val target = SsdRules.target(true, chosen != null, ssdStore.fallbackToPhone)
            if (target == SsdRules.Target.NOT_RECORDING) {
                showToast(problem ?: "SSD not available")
                refreshSsd()
                return
            }
            if (target == SsdRules.Target.PHONE_INSTEAD_OF_SSD) {
                showToast("${problem ?: "SSD not available"} Recording to the phone instead.")
                refreshSsd()
            }
            chosen?.let { ssd ->
                SsdRules.tooFastWarning(_ui.value.estimatedMBps, ssdStore.measuredMBps)?.let(::showToast)
                Log.i(TAG, "Recording to SSD ${ssd.name}, ${SsdRules.fileSystemName(ssd.fileSystemType)}, free $free")
            }
        }
        val ssd: SsdStore.Recording? = chosen
        if (ssd != null) {
            dir = takeStore.createTakeDir(takeStore.ssdStagingRoot, ssd.name)
        } else {
            val avail = takeStore.availableBytes()
            if (avail < MIN_FREE_BYTES) {
                showToast("Low storage (< 1 GB free)")
                return
            }
            dir = takeStore.createTakeDir()
        }
        val rbraw = File(dir, "take.rbraw")
        val wav = File(dir, "take.wav")

        // Start audio first so CLOCK_BOOTTIME audio samples cover frame 0 cleanly (trimmed via audioOffsetUs).
        var audioRec: AudioWavRecorder? = null
        var audioSr = AudioWavRecorder.SAMPLE_RATE
        var audioCh = 2
        var audioSrc = "OFF"
        if (hasAudioPermission) {
            val rec = AudioWavRecorder(wav) { lDb, rDb ->
                _ui.update { it.copy(audioLeftDb = lDb, audioRightDb = rDb) }
            }
            if (rec.start()) {
                audioRec = rec
                audioSr = rec.sampleRate
                audioCh = rec.channels
                audioSrc = rec.sourceName
            } else {
                showToast("Mic unavailable — recording silent RAW")
            }
        }

        if (_ui.value.lockOnRecord && !_ui.value.exposure.aeLocked) {
            lockJob?.cancel()
            setLock(true)
            lockedForTake = true
        }
        val pxFmt = activePixelFormat()
        val hdr = camera.startRecording(rbraw, audioSr, audioCh, pxFmt, deviceDegrees, rbrawFd = ssd?.rbrawFd ?: -1)
        if (hdr == null) {
            if (lockedForTake) setLock(false)
            audioRec?.stop()
            dir.deleteRecursively()
            ssd?.let(::abandonSsdTake)
            showToast(if (ssd != null) "Failed to start RAW writer on the SSD" else "Failed to start RAW writer")
            return
        }

        activeSsd = ssd
        audioRecorder = audioRec
        activeTakeDir = dir
        activeRbrawFile = rbraw
        activeWavFile = wav
        recordingStartMs = SystemClock.elapsedRealtime()

        _ui.update {
            it.copy(
                recording = true,
                recordingElapsedSec = 0L,
                takeMaxTemperatureC = it.temperatureC,
                writerStats = RbrawWriterStats(ringCapacity = camera.recommendedRingCapacity(
                    RbrawFormat.computeCrop(hdr.sensorWidth, hdr.sensorHeight, it.cropPreset),
                    pxFmt,
                )),
                audioActiveSource = audioSrc,
            )
        }

        statsJob?.cancel()
        statsJob = viewModelScope.launch {
            while (isActive && _ui.value.recording) {
                delay(200)
                val st = camera.currentWriterStats()
                val elapsed = (SystemClock.elapsedRealtime() - recordingStartMs) / 1000L
                val free = ssd?.freeBytes() ?: takeStore.availableBytes()
                val lens = _ui.value.activeLens
                val remSec = if (lens != null) {
                    RbrawFormat.estimatedRemainingSeconds(
                        free,
                        RbrawFormat.computeCrop(lens.rawSize.width, lens.rawSize.height, _ui.value.cropPreset),
                        fps = _ui.value.frameRate.fps,
                        pixelFormat = pxFmt,
                    )
                } else 0L

                _ui.update { cur ->
                    cur.copy(
                        recordingElapsedSec = elapsed,
                        writerStats = st ?: cur.writerStats,
                        availableBytes = free,
                        remainingSec = remSec,
                    )
                }
                if (st?.ioError == true) {
                    stopRecording(
                        reason = if (ssd != null) {
                            "Stopped: SSD write failed (unplugged, full, or a loose cable?). Frames so far are kept."
                        } else "Stopped: storage write error",
                    )
                    break
                }
                if (free in 0 until MIN_FREE_BYTES / 2) {
                    stopRecording(reason = "Stopped: storage full")
                    break
                }
            }
        }
    }

    fun stopRecording(reason: String? = null) {
        if (!_ui.value.recording) return
        statsJob?.cancel()
        statsJob = null
        _ui.update { it.copy(recording = false, audioLeftDb = -60f, audioRightDb = -60f) }
        if (lockedForTake) setLock(false)

        if (recordingHwLog) {
            recordingHwLog = false
            viewModelScope.launch(Dispatchers.IO) {
                val res = camera.stopHwLogRecording()
                // The recorder's own error (out of memory, nothing encoded) says more than the poller's generic reason.
                val msg = when {
                    res?.error != null -> res.error
                    reason != null -> reason
                    res == null -> "Hardware recording stopped"
                    else -> String.format(
                        Locale.US,
                        "Saved %s (%d frames, %.1f fps, %.1f MB/s, %d drops) in Movies/RawBoy Video",
                        res.displayName,
                        res.framesWritten,
                        res.actualFps,
                        res.avgMBps,
                        res.droppedFrames,
                    )
                }
                withContext(Dispatchers.Main) {
                    refreshStorageEstimate()
                    showToast(msg)
                }
            }
            return
        }

        val dir = activeTakeDir
        val rbraw = activeRbrawFile
        val wav = activeWavFile
        val aRec = audioRecorder
        val maxTempC = _ui.value.takeMaxTemperatureC
        val ssd = activeSsd
        activeSsd = null
        audioRecorder = null
        activeTakeDir = null
        activeRbrawFile = null
        activeWavFile = null

        viewModelScope.launch(Dispatchers.IO) {
            var audioRes: AudioWavRecorder.Result? = null
            val outcome = camera.stopRecording { endBootNs ->
                audioRes = if (endBootNs != null) aRec?.stop(endBootNs) else aRec?.stop()
                audioRes
            }
            if (outcome != null && dir != null && rbraw != null) {
                val summary = TakeSummary(
                    id = dir.name,
                    dir = dir,
                    rbrawFile = rbraw,
                    wavFile = wav?.takeIf { it.exists() && it.length() > 44 },
                    createdMs = System.currentTimeMillis(),
                    lensLabel = outcome.header.lensLabel,
                    width = outcome.header.cropWidth,
                    height = outcome.header.cropHeight,
                    frameCount = outcome.stats.framesWritten,
                    droppedFrames = outcome.stats.droppedFrames,
                    targetFps = outcome.header.targetFpsNum,
                    actualFps = outcome.actualFps,
                    durationSec = outcome.durationSec,
                    totalBytes = (if (ssd != null) outcome.stats.bytesWritten else rbraw.length()) +
                        (wav?.takeIf { it.exists() }?.length() ?: 0L),
                    audioOffsetUs = outcome.audioOffsetUs,
                    hasAudio = audioRes != null && wav != null && wav.exists(),
                    avgWriteMBps = outcome.stats.throughputMBps,
                    audioSource = audioRes?.sourceName ?: "NONE",
                    maxTemperatureC = maxTempC,
                )
                takeStore.writeManifest(summary)
                val copyNote = if (ssd != null) finishSsdTake(ssd, dir) else null
                val msg = reason ?: outcome.error ?: copyNote ?: String.format(
                    Locale.US,
                    "Saved %d frames (%.2f fps, %d drops, sync %+.1f ms)",
                    summary.frameCount,
                    summary.actualFps,
                    summary.droppedFrames,
                    summary.audioOffsetUs / 1000.0,
                )
                withContext(Dispatchers.Main) {
                    _ui.update { it.copy(takes = takeStore.listTakes()) }
                    refreshStorageEstimate()
                    if (ssd != null) refreshSsd()
                    showToast(if (ssd != null && copyNote == null) "$msg · on the SSD" else msg)
                }
            } else {
                ssd?.close()
            }
        }
    }

    /** Copies a stopped drive take's side files next to its `.rbraw`. Null when done, else what went wrong. */
    private fun finishSsdTake(ssd: SsdStore.Recording, stagingDir: File): String? {
        ssd.close()
        val parts = listOf(
            SsdStore.WAV_NAME to "audio/x-wav",
            SsdStore.JSON_NAME to "application/json",
            SsdStore.MOTION_NAME to SsdStore.MIME_BINARY,
        )
        var failed = false
        for ((name, mime) in parts) {
            val f = File(stagingDir, name)
            if (f.exists() && !ssdStore.copyInto(ssd.dirUri, f, name, mime)) failed = true
        }
        if (failed) {
            Log.w(TAG, "Kept the side files of ${ssd.name} in ${stagingDir.absolutePath}")
            return "Saved the RAW to the SSD, but couldn't copy its sound and info there (unplugged?)"
        }
        stagingDir.deleteRecursively()
        return null
    }

    /** Removes a drive take that never started (its descriptor and folder). */
    private fun abandonSsdTake(ssd: SsdStore.Recording) {
        runCatching { android.os.ParcelFileDescriptor.adoptFd(ssd.rbrawFd).close() }
        ssd.close()
        ssdStore.deleteQuietly(ssd.dirUri)
    }

    // --- External drive (SSD) ---

    /** True when no drive folder is chosen yet: the screen then opens the system folder picker. */
    fun needsSsdFolder(): Boolean = ssdStore.treeUri == null

    /** Switches where new takes are recorded (phone / SSD). */
    fun toggleRecordTarget() {
        if (_ui.value.recording) return
        val on = !_ui.value.recordToSsd && ssdStore.treeUri != null
        ssdStore.recordToSsd = on
        _ui.update { it.copy(recordToSsd = on) }
        refreshStorageEstimate()
        if (on) refreshSsd()
    }

    /** Chooses what happens when the drive is missing at the start of a take: record to the phone, or not at all. */
    fun setSsdFallbackToPhone(on: Boolean) {
        ssdStore.fallbackToPhone = on
        _ui.update { it.copy(ssdFallbackToPhone = on) }
        refreshStorageEstimate()
    }

    /** The user picked a folder on the drive in the system picker. */
    fun onSsdFolderChosen(tree: Uri?) {
        if (tree == null) return
        runCatching { ssdStore.choose(tree) }.onFailure {
            Log.w(TAG, "SSD folder not kept", it)
            showToast("Couldn't keep access to that folder")
            return
        }
        _ui.update { it.copy(recordToSsd = true, ssdMeasuredMBps = null, ssdBenchmarkText = null) }
        refreshStorageEstimate()
        refreshSsd()
    }

    /** Reads the drive's state and takes off the main thread. */
    fun refreshSsd() {
        if (ssdStore.treeUri == null) {
            _ui.update { it.copy(ssdLabel = null, ssdConnected = false, ssdFreeBytes = -1L, ssdTakes = emptyList()) }
            return
        }
        viewModelScope.launch(Dispatchers.IO) {
            val status = runCatching { ssdStore.status() }.getOrNull()
            val takes = if (status?.connected == true) runCatching { ssdStore.listTakes() }.getOrDefault(emptyList()) else emptyList()
            withContext(Dispatchers.Main) {
                _ui.update {
                    it.copy(
                        ssdLabel = status?.label,
                        ssdConnected = status?.connected == true,
                        ssdFreeBytes = if (status?.connected == true) status.freeBytes else -1L,
                        ssdTakes = takes,
                    )
                }
                refreshStorageEstimate()
            }
        }
    }

    /** Writes a 1 GB test file to the drive folder and keeps the speed (Diagnostics). */
    fun runSsdBenchmark() {
        if (_ui.value.ssdBenchmarkRunning || _ui.value.recording) return
        _ui.update { it.copy(ssdBenchmarkRunning = true, ssdLiveMBps = null, ssdBenchmarkText = "Testing SSD: measuring…") }
        viewModelScope.launch(Dispatchers.IO) {
            val r = ssdStore.benchmark { mb, live ->
                val speed = live?.let { String.format(Locale.US, "%.0f MB/s", it) } ?: "measuring…"
                _ui.update {
                    it.copy(ssdBenchmarkText = "Testing SSD: $speed ($mb of ${SsdRules.BENCHMARK_MB} MB)", ssdLiveMBps = live)
                }
            }
            val text = if (r.mbps > 0) {
                String.format(
                    Locale.US,
                    "SSD: %.0f MB/s sustained (%s) — %s",
                    r.mbps,
                    SsdRules.fileSystemName(r.fileSystemType),
                    SsdRules.verdict(r.mbps),
                ) + if (SsdRules.isFat32(r.fileSystemType)) ". FAT32: format it as exFAT before recording." else ""
            } else {
                "SSD test failed: ${r.error ?: "unknown error"}"
            }
            withContext(Dispatchers.Main) {
                _ui.update {
                    it.copy(
                        ssdBenchmarkRunning = false,
                        ssdBenchmarkText = text,
                        ssdLiveMBps = null,
                        ssdMeasuredMBps = ssdStore.measuredMBps,
                    )
                }
                refreshSsd()
            }
        }
    }

    /** Copies a drive take to the phone, where MP4 / DNG export, sharing and stabilization work on it. */
    fun copySsdTakeToPhone(take: TakeSummary) {
        val ssd = take.ssd ?: return
        if (_ui.value.exportStatus != null || _ui.value.recording) return
        val free = takeStore.availableBytes()
        if (free - take.totalBytes < MIN_FREE_BYTES) {
            showToast(String.format(Locale.US, "Not enough room on the phone (%.1f GB needed)", take.totalBytes / 1e9))
            return
        }
        viewModelScope.launch(Dispatchers.IO) {
            val totalMb = (take.totalBytes / (1024.0 * 1024.0)).coerceAtLeast(0.1)
            val dest = takeStore.copyTargetDir(take.id)
            var lastMb = -1L
            val ok = ssdStore.copyToPhone(ssd, dest) { copied ->
                val mb = copied / (1024L * 1024L)
                if (mb / 64 != lastMb / 64) {
                    lastMb = mb
                    _ui.update { it.copy(exportStatus = String.format(Locale.US, "Copying to the phone %d / %.0f MB…", mb, totalMb)) }
                }
            }
            if (ok) {
                // The manifest keeps the take's id: make it the folder's, so a second copy is a separate take.
                runCatching {
                    val json = File(dest, SsdStore.JSON_NAME)
                    if (json.exists()) {
                        val j = org.json.JSONObject(json.readText()).put("id", dest.name)
                        json.writeText(j.toString(2))
                    }
                }
            }
            withContext(Dispatchers.Main) {
                _ui.update { it.copy(exportStatus = null, takes = takeStore.listTakes()) }
                refreshStorageEstimate()
                showToast(if (ok) "Copied ${take.id} to the phone" else "Copy failed (SSD unplugged or phone full?)")
            }
        }
    }

    /** Phone-only actions on a drive take: says how to get there instead. True when [take] is on the drive. */
    private fun refuseOnSsd(take: TakeSummary): Boolean {
        if (!take.onSsd) return false
        showToast("This take is on the SSD: tap Copy to phone first, or export it on a computer with RawBoy Video (web)")
        return true
    }

    // --- Navigation & Clips / Playback ---

    /** Send to PC: shares every RAW take (phone and SSD) over the local network until the screen is left. */
    fun openTransfer() {
        if (_ui.value.exportStatus != null) return
        _ui.update { it.copy(screen = AppScreen.TRANSFER) }
        transfer.start(_ui.value.takes + _ui.value.ssdTakes)
    }

    fun closeTransfer() {
        transfer.stop()
        _ui.update { it.copy(screen = AppScreen.CLIPS) }
    }

    fun openClips() {
        if (_ui.value.recording) return
        closePlayer()
        closeVideo()
        stopCamera()
        _ui.update { it.copy(screen = AppScreen.CLIPS, takes = takeStore.listTakes()) }
        refreshStorageEstimate()
        refreshSsd()
        refreshVideoClips()
    }

    /** Re-reads the MP4s in Movies/RawBoy Video for the Clips screen. */
    fun refreshVideoClips() {
        viewModelScope.launch(Dispatchers.IO) {
            val clips = VideoClipLibrary.list(app)
            _ui.update { it.copy(videoClips = clips) }
        }
    }

    // --- Recorded MP4s ---

    fun openVideoClip(clip: VideoClip) = openVideo(Uri.parse(clip.uri), clip.displayName)

    /** A video picked with the system picker. */
    fun openVideoUri(uri: Uri?) {
        if (uri == null) return
        openVideo(uri, null)
    }

    private fun openVideo(uri: Uri, name: String?) {
        if (_ui.value.recording || _ui.value.exportStatus != null) return
        closePlayer()
        closeVideo()
        stopCamera()
        viewModelScope.launch(Dispatchers.IO) {
            val clip = VideoClipLibrary.probe(app, uri, name)
            withContext(Dispatchers.Main) {
                if (clip == null) {
                    showToast("Can't open this video: no picture track the phone decodes")
                    return@withContext
                }
                if (!clip.decodable) {
                    showToast("This phone has no decoder for this ${clip.width}×${clip.height} video, so it can't show it")
                    return@withContext
                }
                val player = runCatching {
                    VideoClipPlayer(
                        context = app,
                        clip = clip,
                        onPrepared = { ms -> _ui.update { it.copy(clipDurationMs = ms) } },
                        onPlayingChanged = { playing ->
                            _ui.update { it.copy(clipPlaying = playing) }
                            if (playing) startVideoPoll() else pollVideoOnce()
                        },
                        onError = ::showToast,
                    )
                }.onFailure { Log.e(TAG, "Cannot play ${clip.displayName}", it) }.getOrNull()
                if (player == null) {
                    showToast("Can't play ${clip.displayName}")
                    return@withContext
                }
                videoPlayer = player
                videoSurface?.let(player::setSurfaceTexture)
                _ui.update {
                    it.copy(
                        screen = AppScreen.VIDEO,
                        clip = clip,
                        clipTransfer = clip.transfer,
                        clipDurationMs = clip.durationMs,
                        clipPositionMs = 0L,
                        clipPlaying = false,
                        clipFrame = clipFrameOf(clip, clip.transfer),
                    )
                }
                rebuildShaderParams()
            }
        }
    }

    /** The viewfinder's texture on the VIDEO screen (called on the GL thread). */
    fun onVideoSurfaceTexture(st: SurfaceTexture) {
        viewModelScope.launch(Dispatchers.Main) {
            videoSurface = st
            videoPlayer?.setSurfaceTexture(st)
        }
    }

    fun setClipTransfer(transfer: VideoTransfer) {
        val clip = _ui.value.clip ?: return
        _ui.update { it.copy(clipTransfer = transfer, clipFrame = clipFrameOf(clip, transfer)) }
    }

    fun toggleClipPlay() {
        val p = videoPlayer ?: return
        if (p.isPlaying) p.pause() else p.play()
    }

    fun seekClip(ms: Long) {
        val p = videoPlayer ?: return
        p.seekTo(ms)
        _ui.update { it.copy(clipPositionMs = ms.coerceIn(0L, it.clipDurationMs.coerceAtLeast(0L))) }
    }

    /** One frame back or forward (pauses first). */
    fun stepClip(delta: Int) {
        val p = videoPlayer ?: return
        val clip = _ui.value.clip ?: return
        p.pause()
        val fps = clip.fps.takeIf { it > 0f } ?: 30f
        val index = (VideoClipRules.frameAt(p.positionMs, fps) + delta).coerceAtLeast(0)
        // Half a frame in, so rounding never lands on the frame before.
        seekClip(VideoClipRules.frameTimeMs(index, fps) + (500f / fps).toLong())
    }

    private fun startVideoPoll() {
        videoPollJob?.cancel()
        videoPollJob = viewModelScope.launch(Dispatchers.Main) {
            while (isActive) {
                pollVideoOnce()
                delay(100L)
            }
        }
    }

    private fun pollVideoOnce() {
        val p = videoPlayer ?: return
        _ui.update { it.copy(clipPositionMs = p.positionMs) }
        if (!p.isPlaying) {
            videoPollJob?.cancel()
            videoPollJob = null
        }
    }

    private fun closeVideo() {
        videoPollJob?.cancel()
        videoPollJob = null
        videoPlayer?.close()
        videoPlayer = null
        // The viewfinder that made it goes with the screen; the next one hands over a new texture.
        videoSurface = null
        _ui.update { it.copy(clip = null, clipPlaying = false, clipFrame = null, clipPositionMs = 0L) }
    }

    fun openClipExportDialog() {
        val clip = _ui.value.clip ?: return
        if (_ui.value.exportStatus != null) return
        val cur = _ui.value.exportSettings
        val longEdge = maxOf(clip.width, clip.height)
        val hasMotion = StabilizedMp4Exporter.hasClipMotion(app, clip.displayName)
        _ui.update {
            it.copy(
                exportDialogClip = clip,
                exportSettings = cur.copy(
                    stabilize = if (hasMotion) cur.stabilize else false,
                    resolution = if (ExportSettings.fits(cur.resolution, longEdge)) cur.resolution else ExportResolution.HD,
                    extraRotationDeg = 0,
                ),
                exportStabilizeUnavailableReason = if (hasMotion) null
                else "Stabilizing needs the gyro data recorded with the take; this MP4 has none.",
            )
        }
        if (hasMotion) {
            viewModelScope.launch(Dispatchers.IO) {
                val reason = StabilizedMp4Exporter.clipUnavailableReason(app, clip)
                withContext(Dispatchers.Main) {
                    _ui.update { state ->
                        if (state.exportDialogClip?.uri != clip.uri) state
                        else state.copy(
                            exportStabilizeUnavailableReason = reason,
                            exportSettings = if (reason != null) state.exportSettings.copy(stabilize = false) else state.exportSettings,
                        )
                    }
                }
            }
        }
    }

    fun dismissClipExportDialog() {
        _ui.update { it.copy(exportDialogClip = null, exportStabilizeUnavailableReason = null) }
    }

    /** Grades [clip] into a new H.264 MP4 in Movies/RawBoy Video with the player's look, Exposure and Warmth. */
    fun exportClip(clip: VideoClip, settings: ExportSettings = _ui.value.exportSettings) {
        if (_ui.value.exportStatus != null) return
        videoPlayer?.pause()
        val state = _ui.value
        val transfer = state.clipTransfer
        val stabilize = settings.stabilize && StabilizedMp4Exporter.hasClipMotion(app, clip.displayName)
        val opts = GradedMp4Exporter.Options(
            look = state.selectedLook,
            exposureEv = state.playerExposureEv,
            warmth = state.monitorWarmth,
            maxLongEdge = settings.resolution.maxLongEdge,
            bitrateBps = settings.bitrateBps,
            nameTag = "_${settings.resolution.tag}",
            extraRotationDeg = settings.extraRotationDeg,
        )
        val rotated = clip.copy(rotation = ((clip.rotation + settings.extraRotationDeg) % 360 + 360) % 360)
        val what = "MP4 ${settings.resolution.label}${if (stabilize) " stabilized" else ""} (${opts.look.name})"
        viewModelScope.launch(Dispatchers.IO) {
            _ui.update { it.copy(exportStatus = "Grading $what…") }
            val result = runCatching {
                if (stabilize) {
                    StabilizedMp4Exporter.exportClipToMovies(app, clip, transfer, opts) { stage, done, total ->
                        if (done == 0 || done == 1 || done % 4 == 0 || done == total) {
                            val verb = when (stage) {
                                StabilizedMp4Exporter.Stage.GRADING -> "Grading"
                                StabilizedMp4Exporter.Stage.TRACKING -> "Tracking motion of"
                                StabilizedMp4Exporter.Stage.STABILIZING -> "Stabilizing"
                            }
                            _ui.update { it.copy(exportStatus = "$verb $what $done/$total…") }
                        }
                    }
                } else {
                    val r = GradedClipExporter.exportToMovies(app, rotated, transfer, opts) { done, total ->
                        if (done == 1 || done % 4 == 0 || done == total) {
                            _ui.update { it.copy(exportStatus = "Grading $what $done/$total…") }
                        }
                    }
                    StabilizedMp4Exporter.Result(r.displayName, r.uri, r.width, r.height, stabilized = false, note = null)
                }
            }
            withContext(Dispatchers.Main) {
                _ui.update { it.copy(exportStatus = null) }
                result.onSuccess { res ->
                    val note = res.note?.let { " ($it)" }.orEmpty()
                    showToast("Saved ${res.width}×${res.height} to Movies/RawBoy Video/${res.displayName}$note")
                    refreshVideoClips()
                }.onFailure { err ->
                    Log.e(TAG, "Clip export failed", err)
                    showToast("MP4 export failed: ${err.message ?: "unknown error"}")
                }
            }
        }
    }

    private fun clipFrameOf(clip: VideoClip, transfer: VideoTransfer) = ViewfinderRenderer.Frame(
        bufferWidth = clip.width.coerceAtLeast(16),
        bufferHeight = clip.height.coerceAtLeast(16),
        rotation = clip.rotation,
        fullWidth = clip.uprightWidth.coerceAtLeast(16),
        fullHeight = clip.uprightHeight.coerceAtLeast(16),
        scale = transfer.linearScale,
        hlg10 = transfer == VideoTransfer.HLG,
        appleLog = transfer == VideoTransfer.APPLE_LOG,
    )

    fun backToCapture() {
        closePlayer()
        closeVideo()
        _ui.update { it.copy(screen = AppScreen.CAPTURE) }
        startLiveCamera()
        refreshStorageEstimate()
    }

    fun openPlayer(take: TakeSummary) {
        closePlayer()
        stopCamera()
        viewModelScope.launch(Dispatchers.IO) {
            val player = runCatching {
                RawClipPlayer(
                    take = take,
                    rawFrames = playerRawFrames,
                    openReaderFd = take.ssd?.let { ssd -> { ssdStore.openReaderFd(ssd) } },
                    openWav = take.ssd?.let { ssd -> { ssdStore.openWav(ssd) } },
                    onProgress = { idx, meta ->
                        _ui.update { it.copy(playerFrameIndex = idx, playerFrameMeta = meta) }
                        if (meta != null) {
                            val boostEv = boostToEv(meta.postRawBoost)
                            if (kotlin.math.abs(boostEv - lastAppliedBoostEv) >= 0.08f) {
                                lastAppliedBoostEv = boostEv
                                rebuildShaderParams()
                            }
                        }
                    },
                    onPlayingChanged = { isPlaying ->
                        _ui.update { it.copy(playerPlaying = isPlaying) }
                    },
                )
            }.onFailure {
                Log.e(TAG, "Failed to open player for ${take.id}", it)
            }.getOrNull()

            withContext(Dispatchers.Main) {
                if (player == null) {
                    showToast("Cannot open ${take.id}")
                    return@withContext
                }
                clipPlayer = player
                _ui.update {
                    it.copy(
                        screen = AppScreen.PLAYER,
                        playerTake = take,
                        playerFrameCount = player.frameCount,
                        playerFrameIndex = 0,
                        playerPlaying = false,
                        playerViewfinderFrame = player.viewfinderFrame,
                    )
                }
                rebuildShaderParams()
                viewModelScope.launch(Dispatchers.IO) {
                    player.seekTo(0)
                }
            }
        }
    }

    fun togglePlayerPlay() {
        val p = clipPlayer ?: return
        if (p.isPlaying) p.pause() else p.play()
    }

    fun seekPlayer(index: Int) {
        val p = clipPlayer ?: return
        viewModelScope.launch(Dispatchers.IO) { p.seekTo(index) }
    }

    fun stepPlayer(delta: Int) {
        val p = clipPlayer ?: return
        viewModelScope.launch(Dispatchers.IO) { p.step(delta) }
    }

    fun savePlayerFrameDng() {
        val p = clipPlayer ?: return
        viewModelScope.launch(Dispatchers.IO) {
            _ui.update { it.copy(exportStatus = "Saving DNG frame…") }
            val uri = runCatching { p.saveCurrentFrameAsDng(app) }
                .onFailure { Log.e(TAG, "DNG grab failed", it) }
                .getOrNull()
            withContext(Dispatchers.Main) {
                _ui.update { it.copy(exportStatus = null) }
                showToast(if (uri != null) "Saved frame to Pictures/RawBoy Video" else "DNG save failed")
            }
        }
    }

    /** Opens the size / bitrate / stabilization choice for [take]'s MP4 export. */
    fun openExportDialog(take: TakeSummary) {
        if (_ui.value.exportStatus != null || refuseOnSsd(take)) return
        val cur = _ui.value.exportSettings
        val longEdge = maxOf(take.width, take.height)
        val hasMotionFile = StabilizedMp4Exporter.hasMotion(take)
        val settings = cur.copy(
            resolution = if (ExportSettings.fits(cur.resolution, longEdge)) cur.resolution else ExportResolution.HD,
            extraRotationDeg = 0,
        )
        _ui.update {
            it.copy(
                exportDialogTake = take,
                exportSettings = settings,
                exportStabilizeUnavailableReason = null,
                exportStabilizeNote = if (hasMotionFile) null else StabilizedMp4Exporter.PICTURE_NOTE,
            )
        }
        if (hasMotionFile) {
            viewModelScope.launch(Dispatchers.IO) {
                val reason = StabilizedMp4Exporter.unavailableReason(take)
                val pictureOnly = StabilizedMp4Exporter.pictureOnly(take)
                withContext(Dispatchers.Main) {
                    _ui.update { state ->
                        if (state.exportDialogTake?.id != take.id) state
                        else state.copy(
                            exportStabilizeUnavailableReason = reason,
                            exportStabilizeNote = if (pictureOnly) StabilizedMp4Exporter.PICTURE_NOTE else null,
                            exportSettings = if (reason != null) state.exportSettings.copy(stabilize = false) else state.exportSettings,
                        )
                    }
                }
            }
        }
    }

    fun changeExportSettings(settings: ExportSettings) {
        val before = _ui.value.exportSettings
        _ui.update { it.copy(exportSettings = settings) }
        val edit = this.settings.edit().putString(KEY_EXPORT_DENOISE, settings.denoise.name)
        // Only what was picked here: the dialog lowers resolution and stabilization for takes that can't have them.
        if (settings.resolution != before.resolution) edit.putString(SavedSettings.EXPORT_RESOLUTION, settings.resolution.name)
        if (settings.bitrate != before.bitrate) edit.putString(SavedSettings.EXPORT_BITRATE, settings.bitrate.name)
        if (settings.stabilize != before.stabilize) edit.putBoolean(SavedSettings.EXPORT_STABILIZE, settings.stabilize)
        edit.apply()
    }

    fun dismissExportDialog() {
        _ui.update { it.copy(exportDialogTake = null, exportStabilizeUnavailableReason = null, exportStabilizeNote = null) }
    }

    fun exportMp4(take: TakeSummary, settings: ExportSettings = _ui.value.exportSettings) {
        if (_ui.value.exportStatus != null || refuseOnSsd(take)) return
        clipPlayer?.pause()
        val state = _ui.value
        val stabilize = settings.stabilize
        val opts = GradedMp4Exporter.Options(
            look = state.selectedLook,
            exposureEv = state.playerExposureEv,
            warmth = state.monitorWarmth,
            maxLongEdge = settings.resolution.maxLongEdge,
            bitrateBps = settings.bitrateBps,
            nameTag = "_${settings.resolution.tag}",
            extraRotationDeg = settings.extraRotationDeg,
            denoise = settings.denoise,
        )
        val what = "MP4 ${settings.resolution.label}${if (stabilize) " stabilized" else ""} (${opts.look.name})"
        viewModelScope.launch(Dispatchers.IO) {
            _ui.update { it.copy(exportStatus = "Exporting $what 0/${take.frameCount}…") }
            val result = runCatching {
                if (stabilize) {
                    StabilizedMp4Exporter.exportToMovies(app, take, opts) { stage, done, total ->
                        if (done == 0 || done == 1 || done % 4 == 0 || done == total) {
                            val verb = when (stage) {
                                StabilizedMp4Exporter.Stage.GRADING -> "Grading"
                                StabilizedMp4Exporter.Stage.TRACKING -> "Tracking motion of"
                                StabilizedMp4Exporter.Stage.STABILIZING -> "Stabilizing"
                            }
                            _ui.update { it.copy(exportStatus = "$verb $what $done/$total…") }
                        }
                    }
                } else {
                    val r = GradedMp4Exporter.exportToMovies(context = app, take = take, options = opts) { done, total ->
                        if (done == 1 || done % 4 == 0 || done == total) {
                            _ui.update { it.copy(exportStatus = "Exporting $what $done/$total…") }
                        }
                    }
                    StabilizedMp4Exporter.Result(r.displayName, r.uri, r.width, r.height, stabilized = false, note = null)
                }
            }
            withContext(Dispatchers.Main) {
                _ui.update { it.copy(exportStatus = null) }
                result.onSuccess { res ->
                    val note = res.note?.let { " ($it)" }.orEmpty()
                    showToast("Saved ${res.width}×${res.height} to Movies/RawBoy Video/${res.displayName}$note")
                }.onFailure { err ->
                    Log.e(TAG, "MP4 export failed", err)
                    showToast("MP4 export failed: ${err.message ?: "unknown error"}")
                }
            }
        }
    }

    fun exportRawToDownloads(take: TakeSummary) {
        if (_ui.value.exportStatus != null || refuseOnSsd(take)) return
        clipPlayer?.pause()
        viewModelScope.launch(Dispatchers.IO) {
            val totalMb = (take.totalBytes / (1024.0 * 1024.0)).coerceAtLeast(0.1)
            _ui.update {
                it.copy(exportStatus = String.format(Locale.US, "Saving RAW 0 / %.0f MB to Downloads…", totalMb))
            }
            val result = runCatching {
                PublicTakeExporter.exportRawTakeToDownloads(app, take) { copied, total ->
                    val cMb = copied / (1024.0 * 1024.0)
                    val tMb = (total / (1024.0 * 1024.0)).coerceAtLeast(0.1)
                    _ui.update {
                        it.copy(exportStatus = String.format(Locale.US, "Saving RAW %.0f / %.0f MB to Downloads…", cMb, tMb))
                    }
                }
            }
            withContext(Dispatchers.Main) {
                _ui.update { it.copy(exportStatus = null) }
                result.onSuccess { path ->
                    showToast("Saved RAW + synced WAV to $path")
                }.onFailure { err ->
                    Log.e(TAG, "Downloads RAW export failed", err)
                    showToast("Downloads export failed: ${err.message ?: "unknown error"}")
                }
            }
        }
    }

    fun exportPlayerCinemaDng() {
        val p = clipPlayer ?: return
        if (_ui.value.exportStatus != null || refuseOnSsd(p.take)) return
        p.pause()
        viewModelScope.launch(Dispatchers.IO) {
            _ui.update { it.copy(exportStatus = "Exporting CinemaDNG 0/${p.frameCount} to Downloads…") }
            val result = runCatching {
                PublicTakeExporter.exportCinemaDngToDownloads(app, p.take) { done, total ->
                    if (done % 4 == 0 || done == total) {
                        _ui.update { it.copy(exportStatus = "Exporting CinemaDNG $done/$total to Downloads…") }
                    }
                }
            }
            withContext(Dispatchers.Main) {
                _ui.update { it.copy(exportStatus = null) }
                result.onSuccess { (count, path) ->
                    showToast(if (count > 0) "Exported $count DNGs + synced WAV to $path" else "Export failed")
                }.onFailure { err ->
                    Log.e(TAG, "CinemaDNG export failed", err)
                    showToast("CinemaDNG export failed: ${err.message ?: "unknown error"}")
                }
            }
        }
    }

    fun shareTakeIntent(take: TakeSummary): Intent? {
        if (refuseOnSsd(take)) return null
        return runCatching {
            val uris = ArrayList<Uri>(2)
            uris.add(FileProvider.getUriForFile(app, "${app.packageName}.files", take.rbrawFile))
            take.wavFile?.takeIf { it.exists() && it.length() > 44 }?.let { wav ->
                uris.add(FileProvider.getUriForFile(app, "${app.packageName}.files", wav))
            }
            if (uris.size == 1) {
                Intent(Intent.ACTION_SEND).apply {
                    type = "application/octet-stream"
                    putExtra(Intent.EXTRA_STREAM, uris[0])
                    putExtra(Intent.EXTRA_SUBJECT, take.id)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
            } else {
                Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                    type = "*/*"
                    putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
                    putExtra(Intent.EXTRA_SUBJECT, take.id)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
            }
        }.onFailure { Log.e(TAG, "shareTakeIntent failed for ${take.id}", it) }.getOrNull()
    }

    fun deleteTake(take: TakeSummary) {
        if (_ui.value.playerTake?.key == take.key) closePlayer()
        viewModelScope.launch(Dispatchers.IO) {
            val ssd = take.ssd
            if (ssd != null) ssdStore.delete(ssd) else takeStore.deleteTake(take)
            withContext(Dispatchers.Main) {
                _ui.update { it.copy(takes = takeStore.listTakes()) }
                refreshStorageEstimate()
                if (ssd != null) refreshSsd()
                showToast("Deleted ${take.id}")
            }
        }
    }

    // --- Diagnostics & Phase 0 Storage Benchmark ---

    fun openDiagnostics() {
        val text = camera.buildDiagnosticsReport(_ui.value.benchmarkMBps, _ui.value.fuseBenchmarkMBps)
        _ui.update { it.copy(showDiagnostics = true, diagnosticsText = text) }
    }

    fun closeDiagnostics() {
        _ui.update { it.copy(showDiagnostics = false) }
    }

    fun runStorageBenchmark() {
        if (_ui.value.benchmarkRunning) return
        _ui.update { it.copy(benchmarkRunning = true) }
        viewModelScope.launch(Dispatchers.IO) {
            val directTmp = File(takeStore.takesRoot, ".bench_256mb.tmp")
            val directMbps = runCatching { RawVideoNative.benchmarkWrite(directTmp.absolutePath, 256) }
                .getOrDefault(-1.0).takeIf { it > 0.0 }
            val fuseMbps = takeStore.externalTakesRoot?.let { ext ->
                val fuseTmp = File(ext, ".bench_128mb.tmp")
                runCatching { RawVideoNative.benchmarkWrite(fuseTmp.absolutePath, 128) }
                    .getOrDefault(-1.0).takeIf { it > 0.0 }
            }
            val report = camera.buildDiagnosticsReport(directMbps, fuseMbps)
            withContext(Dispatchers.Main) {
                _ui.update {
                    it.copy(
                        benchmarkRunning = false,
                        benchmarkMBps = directMbps,
                        fuseBenchmarkMBps = fuseMbps,
                        diagnosticsText = report,
                    )
                }
            }
        }
    }

    fun shareDiagnosticsIntent(): Intent? {
        return runCatching {
            val dir = File(app.cacheDir, "reports").apply { mkdirs() }
            val file = File(dir, "rawboy-video-diagnostics.txt")
            file.writeText(_ui.value.diagnosticsText.ifBlank {
                camera.buildDiagnosticsReport(_ui.value.benchmarkMBps, _ui.value.fuseBenchmarkMBps)
            })
            val uri: Uri = FileProvider.getUriForFile(app, "${app.packageName}.files", file)
            Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                putExtra(Intent.EXTRA_STREAM, uri)
                putExtra(Intent.EXTRA_SUBJECT, "RawBoy Video Diagnostics")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
        }.getOrNull()
    }

    fun setProbeIncludeSampleDng(include: Boolean) {
        _ui.update { it.copy(probeIncludeSampleDng = include) }
    }

    fun cancelOnboardingProbe() {
        probeCancelFlag.set(true)
    }

    /**
     * Pauses the live viewfinder camera, runs the 5-phase active phone/chipset onboarding probe,
     * bundles `report.txt`, `summary.json`, `verdict.txt`, `probe.log` (and optional sample DNGs)
     * into a shareable `.zip`, and resumes the camera when done.
     */
    fun runOnboardingProbe() {
        val st = _ui.value
        if (st.probeRunning || st.darkProbeRunning || st.recording) return
        val cancel = AtomicBoolean(false)
        probeCancelFlag = cancel
        probeHoldsCamera = true
        _ui.update {
            it.copy(
                probeRunning = true,
                probeProgress = 0.02f,
                probeStatus = "Pausing live camera…",
            )
        }
        if (_ui.value.torchOn) setTorch(false) // on the main thread, before the camera closes on IO
        viewModelScope.launch(Dispatchers.IO) {
            try {
                camera.stop()
                // Give the HAL a brief beat to release the camera device before the probe opens it.
                delay(180L)
                val outcome = onboardingProbe.runFullProbe(
                    discoveredLenses = camera.lenses,
                    includeSampleDng = st.probeIncludeSampleDng,
                    cancelled = cancel,
                    onProgress = { p ->
                        _ui.update { it.copy(probeProgress = p.progress, probeStatus = p.status) }
                    },
                )
                lastProbeOutcome = outcome
                withContext(Dispatchers.Main) {
                    _ui.update {
                        it.copy(
                            probeRunning = false,
                            probeProgress = 1f,
                            probeStatus = if (outcome.cancelled) "Cancelled (partial bundle ready)" else "Onboarding bundle ready (${outcome.zipFile.name})",
                            probeVerdicts = outcome.verdicts,
                            probeBundleReady = outcome.zipFile.exists(),
                            diagnosticsText = outcome.reportText,
                            fuseBenchmarkMBps = outcome.data.storage?.fuseMBps ?: it.fuseBenchmarkMBps,
                        )
                    }
                }
            } catch (t: Throwable) {
                Log.e(TAG, "Onboarding probe failed", t)
                withContext(Dispatchers.Main) {
                    _ui.update {
                        it.copy(
                            probeRunning = false,
                            probeStatus = "Probe failed: ${t.message ?: t.javaClass.simpleName}",
                        )
                    }
                }
            } finally {
                withContext(NonCancellable + Dispatchers.Main) { releaseProbeCamera() }
            }
        }
    }

    /** Optional Phase 6: captures covered-lens dark frames (base + high ISO) and updates the `.zip` bundle. */
    fun runDarkFrameProbe() {
        val st = _ui.value
        val prev = lastProbeOutcome ?: return
        val lens = camera.activeLens ?: camera.lenses.firstOrNull() ?: return
        if (st.probeRunning || st.darkProbeRunning || st.recording) return
        val cancel = AtomicBoolean(false)
        probeCancelFlag = cancel
        probeHoldsCamera = true
        _ui.update {
            it.copy(
                darkProbeRunning = true,
                probeProgress = 0.05f,
                probeStatus = "Keep lens covered · Capturing dark frames on ${lens.label}…",
            )
        }
        if (_ui.value.torchOn) setTorch(false) // on the main thread, before the camera closes on IO
        viewModelScope.launch(Dispatchers.IO) {
            try {
                camera.stop()
                delay(180L)
                val updated = onboardingProbe.runDarkFrameProbe(
                    previous = prev,
                    lens = lens,
                    cancelled = cancel,
                    onProgress = { p ->
                        _ui.update { it.copy(probeProgress = p.progress, probeStatus = p.status) }
                    },
                )
                lastProbeOutcome = updated
                withContext(Dispatchers.Main) {
                    _ui.update {
                        it.copy(
                            darkProbeRunning = false,
                            probeProgress = 1f,
                            probeStatus = "Dark frames added to ${updated.zipFile.name}",
                            probeVerdicts = updated.verdicts,
                            probeBundleReady = updated.zipFile.exists(),
                            diagnosticsText = updated.reportText,
                        )
                    }
                }
            } catch (t: Throwable) {
                Log.e(TAG, "Dark frame probe failed", t)
                withContext(Dispatchers.Main) {
                    _ui.update {
                        it.copy(
                            darkProbeRunning = false,
                            probeStatus = "Dark frame failed: ${t.message ?: t.javaClass.simpleName}",
                        )
                    }
                }
            } finally {
                withContext(NonCancellable + Dispatchers.Main) { releaseProbeCamera() }
            }
        }
    }

    /** A probe ended: the live camera comes back if the app is in front on the capture screen (main thread). */
    private fun releaseProbeCamera() {
        probeHoldsCamera = false
        if (activityResumed && _ui.value.screen == AppScreen.CAPTURE) camera.start()
    }

    fun shareOnboardingBundleIntent(): Intent? {
        val zip = lastProbeOutcome?.zipFile?.takeIf { it.exists() } ?: return null
        return runCatching {
            val uri: Uri = FileProvider.getUriForFile(app, "${app.packageName}.files", zip)
            Intent(Intent.ACTION_SEND).apply {
                type = "application/zip"
                putExtra(Intent.EXTRA_STREAM, uri)
                putExtra(Intent.EXTRA_SUBJECT, "RawBoy Video Onboarding Bundle (${zip.name})")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
        }.getOrNull()
    }

    fun consumeToast() {
        _ui.update { it.copy(toastMessage = null) }
    }

    private fun showToast(msg: String) {
        _ui.update { it.copy(toastMessage = msg) }
    }

    private fun closePlayer() {
        clipPlayer?.close()
        clipPlayer = null
        playerRawFrames.clear()
        _ui.update { it.copy(playerTake = null, playerPlaying = false, playerViewfinderFrame = null) }
    }

    private fun refreshStorageEstimate() {
        val state = _ui.value
        // On the drive: its free space once read (unknown counts as none, so the HUD doesn't promise hours).
        val phoneFree = takeStore.availableBytes()
        val onDrive = !state.recordingCodec.isHardwareLog && state.recordToSsd && (state.ssdConnected || !state.ssdFallbackToPhone)
        val free = if (onDrive) state.ssdFreeBytes.coerceAtLeast(0L) else phoneFree
        val lens = _ui.value.activeLens
        val crop = if (lens != null) {
            RbrawFormat.computeCrop(lens.rawSize.width, lens.rawSize.height, _ui.value.cropPreset)
        } else {
            RbrawFormat.CropRect(0, 0, 3840, 2160)
        }
        _ui.update {
            it.copy(
                availableBytes = free,
                phoneFreeBytes = phoneFree,
                estimatedMBps = RbrawFormat.estimatedMBps(
                    crop = crop,
                    fps = state.frameRate.fps,
                    codec = state.recordingCodec,
                    hwBitrate = state.hwBitratePreset,
                ),
                remainingSec = RbrawFormat.estimatedRemainingSeconds(
                    availableBytes = free,
                    crop = crop,
                    fps = state.frameRate.fps,
                    codec = state.recordingCodec,
                    hwBitrate = state.hwBitratePreset,
                ),
            )
        }
    }

    private fun rebuildShaderParams() {
        val ticket = shaderParamsOrder.ticket()
        val state = _ui.value
        // The player's grade (Exposure, Warmth) applies to RAW takes and recorded MP4s alike.
        val grading = state.screen == AppScreen.PLAYER || state.screen == AppScreen.VIDEO
        val frame = when (state.screen) {
            AppScreen.PLAYER -> state.playerViewfinderFrame
            AppScreen.VIDEO -> state.clipFrame
            else -> state.viewfinderFrame
        }
        val look = state.selectedLook

        viewModelScope.launch(Dispatchers.IO) {
            val filmData: FilmData? = look.film?.let { id ->
                filmCache[id] ?: FilmStocks.byId(app, id)?.let { stock ->
                    runCatching { FilmStocks.load(app, stock) }.getOrNull()?.also { filmCache[id] = it }
                }
            }
            // No picture yet (the app has just started): only the look's film was loaded ahead. Its size comes with the first
            // frame; a guessed one would show an upright picture lying down, its side smeared.
            if (frame == null) return@launch
            val boost = when (state.screen) {
                AppScreen.PLAYER -> state.playerFrameMeta?.postRawBoost ?: 100
                // A Log clip already holds the boost (the recorder multiplied it in); other video has none.
                AppScreen.VIDEO -> 100
                else -> state.telemetry.postRawBoost
            }
            val boostEv = boostToEv(boost)
            val baseTemp = 5500f
            val asShot = DevelopParams(temperature = baseTemp, tint = 0f)
            val userEv = if (grading) state.playerExposureEv else state.monitorExposureEv
            val p = DevelopParams(
                exposure = (userEv + boostEv).coerceIn(-5f, 5f),
                // Warmth is the player's grade; Capture has no warmth control, so its monitor stays neutral.
                temperature = (baseTemp + (if (grading) state.monitorWarmth else 0f) * 45f)
                    .coerceIn(2000f, 12000f),
                tint = 0f,
                contrast = if (filmData == null) 12f else 0f,
                saturation = if (filmData == null) 10f else 0f,
                film = filmData?.stock?.id,
                filmAmount = if (filmData != null) 100f else 0f,
                filmGrain = if (filmData != null) 45f else 0f,
                halation = if (filmData != null) 70f else 0f,
            )
            val lensTransform = LensTransform(LensInfo.none(frame.fullWidth, frame.fullHeight), p)
            val shaderParams = ShaderParams.from(
                p = p,
                asShot = asShot,
                lut = null,
                lens = lensTransform,
                base = null,
                bloomSources = null,
                skinMask = null,
                grainSizeScale = 1f,
                grainStrength = 1f,
                film = filmData,
            )
            shaderParamsOrder.publish(ticket) { _ui.update { it.copy(shaderParams = shaderParams) } }
        }
    }

    private fun boostToEv(postRawBoost: Int): Float {
        val ratio = (postRawBoost / 100f).coerceIn(1f, 8f)
        return (kotlin.math.ln(ratio.toDouble()) / kotlin.math.ln(2.0)).toFloat()
    }

    override fun onCleared() {
        statsJob?.cancel()
        transfer.stop()
        if (_ui.value.recording) {
            if (recordingHwLog) {
                camera.stopHwLogRecording()
            } else {
                audioRecorder?.stop()
                camera.stopRecording { null }
                activeSsd?.close()
            }
        }
        closePlayer()
        closeVideo()
        thermal.stop()
        gimbal.close()
        follower.stop()
        subjectFinder.close()
        followExecutor.shutdown()
        camera.release()
        super.onCleared()
    }

    companion object {
        private const val TAG = "RawBoyVideoVM"
        /** How often the battery is read while the torch is on. */
        private const val TORCH_CHECK_MS = 5_000L
        private const val MIN_FREE_BYTES = 1024L * 1024L * 1024L // 1 GB safety floor
        private const val KEY_LOCK_ON_RECORD = "lockOnRecord"
        private const val KEY_EXPORT_DENOISE = "exportDenoise"
        private const val KEY_GIMBAL = "gimbal"
        /** Logcat tag of the subject being followed: starts, hiding, finding again, losses. */
        private const val TRACK_TAG = "RawBoyTrack"
        /** Roughly how old a viewfinder copy is when the tracker has searched it (exposure, raw frame, readback at 24 fps). */
        private const val TRACK_COPY_AGE_NS = 90_000_000L
        private const val DOUBLE_TAP_MS = 300L
        /** How far apart two taps may be (fraction of the picture). */
        private const val DOUBLE_TAP_REACH = 0.08f
        /** A volume key and the gimbal's button closer together than this are one press sent twice. */
        private const val REMOTE_SAME_PRESS_MS = 400L
        /** About a frame. */
        private const val GLIDE_TICK_MS = 40L
        private const val GLIDE_LINGER_MS = 1000L
        /** ISO moves in steps of 2% while it glides: 0.03 EV, too little to see. */
        private const val MIN_ISO_CHANGE = 0.02f
        /** Time auto exposure gets to settle on a long-pressed spot before it is locked. */
        private const val LOCK_SETTLE_MS = 700L
    }
}
