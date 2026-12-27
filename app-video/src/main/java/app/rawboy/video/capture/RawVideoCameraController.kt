package app.rawboy.video.capture

import android.annotation.SuppressLint
import android.app.ActivityManager
import android.content.Context
import android.graphics.ImageFormat
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CameraMetadata
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.CaptureResult
import android.hardware.camera2.TotalCaptureResult
import android.hardware.camera2.params.ColorSpaceTransform
import android.hardware.camera2.params.MeteringRectangle
import android.hardware.camera2.params.OutputConfiguration
import android.hardware.camera2.params.SessionConfiguration
import android.media.Image
import android.media.ImageReader
import app.rawboy.motion.MotionLens
import app.rawboy.motion.MotionRecording
import app.rawboy.motion.MotionSensors
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import android.util.Range
import android.util.Size
import android.view.Surface
import app.rawboy.color.Mat3
import app.rawboy.gl.RawPreviewFrames
import app.rawboy.gl.ViewfinderRenderer
import app.rawboy.lens.LensChoice
import app.rawboy.rawvideo.TorchRules
import app.rawboy.video.raw.RawVideoNative
import app.rawboy.video.raw.RbrawFormat
import app.rawboy.video.raw.RbrawHeader
import app.rawboy.video.raw.RbrawWriterStats
import java.io.File
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.roundToInt

/**
 * Pixel 9 Pro–focused Camera2 controller for 24 / 30 fps RAW_SENSOR streaming & recording.
 *
 * Opens a RAW-only repeating session (`maxImages = 10`; a SurfaceTexture preview target is added if a device rejects
 * RAW-only, or where the ISP runs no 3A without a processed stream: see [needsPreviewStream]), locks 24 fps via
 * `[24, 24]` AE range and/or explicit `SENSOR_FRAME_DURATION = 41_666_667 ns`, feeds [RawVideoNative] on the zero-allocation hot path,
 * and feeds [RawPreviewFrames] for live RawBoy Film/AgX viewfinder monitoring.
 */
class RawVideoCameraController(
    context: Context,
    val rawFrames: RawPreviewFrames,
) {
    private val appContext = context.applicationContext

    data class RawLens(
        val label: String,
        val cameraId: String,
        val physicalId: String?,
        val characteristics: CameraCharacteristics,
        val rawSize: Size,
        val raw10Sizes: List<Size>,
        val sensorOrientation: Int,
        val focalMm: Float,
        val eqFocalMm: Float,
        val fNumber: Float,
        val cfa: Int,
        val whiteLevel: Int,
        val aeFpsRanges: List<Range<Int>>,
        val hasExact24Fps: Boolean,
        val isoRange: Range<Int>,
        val exposureRangeNs: Range<Long>,
        val minFrameDurationNs: Long,
        val timestampSource: Int,
        val hasOis: Boolean,
        val cameraToSrgb: DoubleArray,
        val extraBlack: Float,
    ) {
        /** Exposure compensation the lens accepts, in thirds of a stop, within ±3 EV; ±2 EV when it doesn't say. */
        val compensationRange: ClosedFloatingPointRange<Float> by lazy {
            val range = characteristics.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE)
            val step = characteristics.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_STEP)?.toFloat()
            if (range == null || step == null) return@lazy -2f..2f
            val lo = (ceil(range.lower * step * 3f) / 3f).coerceAtLeast(-3f)
            val hi = (floor(range.upper * step * 3f) / 3f).coerceAtMost(3f)
            if (hi > lo) lo..hi else -2f..2f
        }

        /** The smallest change of exposure compensation (EV). */
        val compensationStep: Float
            get() = characteristics.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_STEP)?.toFloat()?.takeIf { it > 0f } ?: (1f / 6f)
    }

    data class LiveTelemetry(
        val fps: Double = 0.0,
        val exposureTimeNs: Long = 0L,
        val frameDurationNs: Long = 0L,
        val iso: Int = 100,
        val postRawBoost: Int = 100,
        val focusDistance: Float = 0f,
        val aeLocked: Boolean = false,
        val manualExposure: Boolean = false,
        val timestampSource: Int = 1,
        val usingRawOnlySession: Boolean = true,
    )

    data class ExposureControl(
        val shutterPreset: RbrawFormat.ShutterPreset = RbrawFormat.ShutterPreset.AUTO,
        val manualIso: Int? = null,
        /** Auto exposure (CONTROL_AE_LOCK) and white balance (CONTROL_AWB_LOCK) held; in manual exposure only the white balance. */
        val aeLocked: Boolean = false,
        val evCompensation: Float = 0f,
        val oisEnabled: Boolean = true,
    )

    data class RecordingOutcome(
        val stats: RbrawWriterStats,
        val header: RbrawHeader,
        val firstFrameTsNs: Long,
        val lastFrameTsNs: Long,
        val actualFps: Double,
        val durationSec: Double,
        val audioOffsetUs: Long,
        val error: String?,
    )

    private class MetaSnapshot(
        val timestampNs: Long,
        val exposureTimeNs: Long,
        val frameDurationNs: Long,
        val iso: Int,
        val postRawBoost: Int,
        val focusDistance: Float,
        val black: FloatArray,
        val white: Float,
        val neutral: FloatArray,
        val noise: FloatArray,
        val shading: FloatArray?,
        val shadingCols: Int,
        val shadingRows: Int,
    )

    private val manager = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
    val ringBudgetBytes: Long = runCatching {
        val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        val mi = ActivityManager.MemoryInfo()
        if (am != null) {
            am.getMemoryInfo(mi)
            RbrawFormat.ringBudgetForTotalRam(mi.totalMem)
        } else RbrawFormat.MAX_RING_BYTES
    }.getOrDefault(RbrawFormat.MAX_RING_BYTES)

    fun recommendedRingCapacity(crop: RbrawFormat.CropRect, pixelFormat: Int): Int =
        RbrawFormat.recommendedRingCapacity(crop, pixelFormat, ringBudgetBytes)

    private val thread = HandlerThread("RawBoyVideo-cam").apply { start() }
    private val handler = Handler(thread.looper)
    private val executor = Executor { command -> handler.post(command) }

    val lenses: List<RawLens> = discoverBackRawLenses()

    @Volatile
    var activeLens: RawLens? = lenses.firstOrNull { it.label == "W" } ?: lenses.firstOrNull()
        private set

    @Volatile
    var exposureControl: ExposureControl = ExposureControl()
        private set

    @Volatile
    var cropPreset: RbrawFormat.CropPreset = RbrawFormat.CropPreset.UHD_4K_16_9
        private set

    @Volatile
    var sensorBusFormat: RbrawFormat.SensorBusFormat = RbrawFormat.SensorBusFormat.RAW16
        private set

    @Volatile
    var onTelemetry: ((LiveTelemetry) -> Unit)? = null

    @Volatile
    var onViewfinderFrame: ((ViewfinderRenderer.Frame) -> Unit)? = null

    @Volatile
    var onError: ((String) -> Unit)? = null

    /** Preview frame stride while actively recording (1 = full 24 fps monitor, 2 = 12 fps low-bandwidth monitor). */
    @Volatile
    var previewStrideWhileRecording: Int = 1

    private var cameraDevice: CameraDevice? = null
    private var session: CameraCaptureSession? = null
    private var rawReader: ImageReader? = null
    private var fallbackSurfaceTexture: SurfaceTexture? = null
    private var fallbackSurface: Surface? = null
    private var usingRawOnly = true
    private var usingRaw10Bus = false
    private var raw10UnpackBuf: java.nio.ByteBuffer? = null
    private var started = false
    private var fallbackTried = false

    /**
     * The session needs the ISP preview stream beside the raw one. OnePlus 11 (Snapdragon 8 Gen 2, stand-alone camera
     * 2): in a RAW-only session its HAL runs no 3A: AE stays at its first values (1/33 s, ISO 1521, state SEARCHING),
     * SENSOR_NEUTRAL_COLOR_POINT is 0/0 and no lens shading map comes, and the raw frames themselves sit at the black
     * level (mean 64-67 of 1023 facing a lit monitor), so viewfinder and takes were black. With a 1280x960 preview
     * target, AE converged in a second and the raw had the picture. Other phones that show the same (no usable
     * neutral for [NO_NEUTRAL_FRAMES] frames) switch over by themselves; kept for the process, so lens switches don't
     * find it out again. Google Tensor phones (the Pixel the app was tuned on) never switch: they stay RAW-only.
     */
    private var needsPreviewStream = Build.MANUFACTURER.equals("oneplus", ignoreCase = true)

    /**
     * Whether a RAW-only session may switch to [needsPreviewStream] by itself; never on Tensor, and no more once a
     * phone refused the session the switch asked for ([autoSwitched]).
     */
    private var detectsMissing3a = !(Build.VERSION.SDK_INT >= 31 && Build.SOC_MANUFACTURER.equals("Google", ignoreCase = true))

    /** [needsPreviewStream] was set by the missing-neutral check, not by the maker: a refused session undoes it. */
    private var autoSwitched = false

    /** Bumped by every [createSession]: callbacks of a session built over are ignored. Camera thread. */
    private var sessionGeneration = 0

    /** Frames in a row without a usable as-shot neutral, in a RAW-only session. Camera thread. */
    private var framesWithoutNeutral = 0

    /** The last usable as-shot neutral of this camera: frames that report none (or 0/0) keep it. Camera thread. */
    private var lastNeutral: FloatArray? = null

    // Recording state (camera thread only except handle/hwRecorder read for stats)
    @Volatile
    private var writerHandle: Long = 0L
    @Volatile
    private var hwRecorder: LiveHwVideoRecorder? = null
    private var activeHeader: RbrawHeader? = null
    private var firstRecTsNs: Long = 0L
    private var firstRecExposureNs: Long = 0L
    private var lastRecTsNs: Long = 0L
    private var recSubmittedCount: Int = 0

    /** Gyro / accelerometer / frame timing written beside the take as `take.motion` (stabilized export), or null. */
    @Volatile
    private var motion: MotionRecording? = null
    private var motionSensors: MotionSensors? = null

    /**
     * Records `take.motion` (gyro, accelerometer, OIS samples) for stabilized export. Off by default: the 400 Hz
     * sensors, the OIS sample stream and a second file being written slowed capture down on the phone. Camera thread.
     */
    private var motionDataEnabled = false

    // Per-frame metadata pairing & zero-alloc reusable JNI scratch buffers (camera thread only)
    private val metaByTimestamp = LinkedHashMap<Long, MetaSnapshot>(24)
    private var latestMeta: MetaSnapshot? = null
    private var lastShadingRef: FloatArray? = null
    private var lastShadingCols = 0
    private var lastShadingRows = 0
    private val jniMetaLongs = LongArray(3)
    private val jniMetaInts = IntArray(3)
    private val jniMetaFloats = FloatArray(10)

    // FPS tracking (camera thread)
    private var fpsWindowStartNs = 0L
    private var fpsWindowFrames = 0
    private var measuredFps = 0.0
    private var lastTelemetryReportNs = 0L

    // Focus point (normalised sensor coords, null = continuous centre)
    private var focusRegion: MeteringRectangle? = null

    /** [focusRegion] moves with a subject being followed: focus stays continuous there instead of locking. */
    private var focusFollows = false

    // Exposure point: auto exposure meters this region (the tapped spot) instead of the whole frame. Null = whole frame.
    private var meteringRegion: MeteringRectangle? = null

    fun setSurfaceTexture(st: SurfaceTexture) {
        handler.post {
            val changed = fallbackSurfaceTexture !== st
            fallbackSurfaceTexture = st
            // The camera may open before the viewfinder hands its texture over (then a session that needs the preview
            // stream waits for it, see openCamera), or the texture may be made again: such a session is built again
            // around the new one.
            val cam = cameraDevice
            val lens = activeLens
            if (changed && started && cam != null && lens != null && writerHandle == 0L &&
                (needsPreviewStream || fallbackTried || !usingRawOnly)
            ) {
                createSession(cam, lens, rawOnly = false)
            }
        }
    }

    /** The viewfinder's texture, unless it was released with its view (the next one is on its way). */
    private fun liveTexture(): SurfaceTexture? = fallbackSurfaceTexture?.takeUnless { it.isReleased }

    fun start() {
        handler.post {
            if (started) return@post
            started = true
            // Running before a take starts: its first frames then have gyro around them (MotionSensors keeps 0.5 s).
            if (motionDataEnabled && motionSensors == null) {
                motionSensors = MotionSensors.create(appContext)?.also { it.start() }
            }
            val lens = activeLens ?: run {
                onError?.invoke("No RAW-capable back camera found on this device.")
                return@post
            }
            openCamera(lens)
        }
    }

    fun stop() {
        val latch = CountDownLatch(1)
        handler.post {
            started = false
            closeSessionAndDevice()
            // Keep active motion recording intact while stopRecording() finalizes it on IO (e.g. onActivityPause).
            if (writerHandle == 0L) {
                motion?.abort()
                motion = null
            }
            motionSensors?.stop()
            motionSensors = null
            latch.countDown()
        }
        latch.await(2, TimeUnit.SECONDS)
    }

    fun selectLens(lens: RawLens) {
        handler.post {
            if (writerHandle != 0L) return@post // don't switch lenses mid-take
            if (activeLens == lens && cameraDevice != null) return@post
            activeLens = lens
            fallbackTried = false
            focusRegion = null
            meteringRegion = null
            focusFollows = false
            if (started) {
                closeSessionAndDevice()
                openCamera(lens)
            }
        }
    }

    /** Recording rate (24 or 30 fps); used for the next take and the live stream. */
    @Volatile
    var frameRate: RbrawFormat.FrameRate = RbrawFormat.FrameRate.FPS_24
        private set

    /** Switches the stream and the next take to [rate] (ignored while a take records). */
    fun setFrameRate(rate: RbrawFormat.FrameRate) {
        handler.post {
            if (writerHandle != 0L || frameRate == rate) return@post
            frameRate = rate
            if (started) applyRepeatingRequest()
        }
    }

    /** Whether [lens] streams raw at [rate]. */
    fun supports(lens: RawLens, rate: RbrawFormat.FrameRate): Boolean =
        RbrawFormat.supportsFps(lens.aeFpsRanges.map { it.lower to it.upper }, lens.minFrameDurationNs, rate.fps)

    fun setCropPreset(preset: RbrawFormat.CropPreset) {
        cropPreset = preset
        handler.post {
            activeLens?.let { publishViewfinderFrame(it) }
        }
    }

    /** Whether [lens] is a 10-bit sensor advertising MIPI `ImageFormat.RAW10` at its full RAW size. */
    fun supportsRaw10(lens: RawLens): Boolean = lens.whiteLevel <= 1023 && lens.rawSize in lens.raw10Sizes

    /** Switches the Camera2 sensor stream between 16-bit `RAW_SENSOR` (default) and 10-bit MIPI `RAW10`. */
    fun setSensorBusFormat(format: RbrawFormat.SensorBusFormat) {
        handler.post {
            if (writerHandle != 0L || hwRecorder != null || sensorBusFormat == format) return@post
            sensorBusFormat = format
            val cam = cameraDevice
            val lens = activeLens
            if (started && cam != null && lens != null) {
                createSession(cam, lens, rawOnly = !fallbackTried && !needsPreviewStream)
            }
        }
    }

    /** Turns motion data recording on or off; applies to the next take (ignored while one records). */
    fun setMotionData(on: Boolean) {
        handler.post {
            if (writerHandle != 0L || hwRecorder != null || motionDataEnabled == on) return@post
            motionDataEnabled = on
            if (on) {
                if (started && motionSensors == null) motionSensors = MotionSensors.create(appContext)?.also { it.start() }
            } else {
                motionSensors?.stop()
                motionSensors = null
            }
            if (started) applyRepeatingRequest()
        }
    }

    /** The torch (flash LED held on, `FLASH_MODE_TORCH`) in every frame's request; works in auto and manual exposure. */
    @Volatile
    var torchOn: Boolean = false
        private set

    /** Whether [lens] has a torch: the opened (logical) camera's flash unit ([TorchRules.hasTorch]). */
    fun hasTorch(lens: RawLens): Boolean = TorchRules.hasTorch(
        runCatching { manager.getCameraCharacteristics(lens.cameraId).get(CameraCharacteristics.FLASH_INFO_AVAILABLE) }.getOrNull(),
        lens.characteristics.get(CameraCharacteristics.FLASH_INFO_AVAILABLE),
    )

    /** Turns the torch on or off; only the repeating request changes, so it works mid-take. */
    fun setTorch(on: Boolean) {
        torchOn = on
        handler.post { if (started) applyRepeatingRequest() }
    }

    fun updateExposure(control: ExposureControl) {
        exposureControl = control
        handler.post {
            applyRepeatingRequest()
        }
    }

    /** Tap-to-focus in upright normalised viewfinder coordinates (0..1, y down). */
    fun focusAt(nx: Float, ny: Float) {
        handler.post {
            if (!pointAt(nx, ny)) return@post
            focusFollows = false
            triggerSingleFocus()
        }
    }

    /** A followed subject is at ([nx], [ny]) now, as [focusAt] has them: focus stays continuous, exposure meters there. */
    fun followFocus(nx: Float, ny: Float) {
        handler.post {
            if (!pointAt(nx, ny)) return@post
            focusFollows = true
            applyRepeatingRequest()
        }
    }

    /** Moves the focus and exposure regions (camera thread); false when the lens can't say where they are. */
    private fun pointAt(nx: Float, ny: Float): Boolean {
        val lens = activeLens ?: return false
        val activeArray = lens.characteristics.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE) ?: return false
        // Map upright portrait (nx, ny) -> sensor coords (inverse of clockwise sensorOrientation).
        val (px, py) = when (lens.sensorOrientation) {
            90 -> ny to (1f - nx)
            180 -> (1f - nx) to (1f - ny)
            270 -> (1f - ny) to nx
            else -> nx to ny
        }
        // The viewfinder shows the recorded crop, cut from the middle of the sensor.
        val crop = RbrawFormat.computeCrop(lens.rawSize.width, lens.rawSize.height, cropPreset)
        val sx = 0.5f + (px - 0.5f) * crop.width / lens.rawSize.width
        val sy = 0.5f + (py - 0.5f) * crop.height / lens.rawSize.height
        val cx = (activeArray.left + sx * activeArray.width()).roundToInt()
        val cy = (activeArray.top + sy * activeArray.height()).roundToInt()
        val halfW = (activeArray.width() * 0.06f).roundToInt().coerceAtLeast(32)
        val halfH = (activeArray.height() * 0.06f).roundToInt().coerceAtLeast(32)
        val left = (cx - halfW).coerceIn(activeArray.left, activeArray.right - 2)
        val top = (cy - halfH).coerceIn(activeArray.top, activeArray.bottom - 2)
        val right = (cx + halfW).coerceIn(left + 2, activeArray.right)
        val bottom = (cy + halfH).coerceIn(top + 2, activeArray.bottom)
        focusRegion = MeteringRectangle(left, top, right - left, bottom - top, MeteringRectangle.METERING_WEIGHT_MAX)
        // Expose for the same spot, over a wider box (16% of the frame, as RawBoy Camera's spot metering) so a
        // small highlight or shadow in it doesn't swing the exposure.
        val mHalfW = (activeArray.width() * 0.08f).roundToInt()
        val mHalfH = (activeArray.height() * 0.08f).roundToInt()
        val mLeft = (cx - mHalfW).coerceIn(activeArray.left, activeArray.right - 2)
        val mTop = (cy - mHalfH).coerceIn(activeArray.top, activeArray.bottom - 2)
        meteringRegion = MeteringRectangle(
            mLeft, mTop,
            (cx + mHalfW).coerceIn(mLeft + 2, activeArray.right) - mLeft,
            (cy + mHalfH).coerceIn(mTop + 2, activeArray.bottom) - mTop,
            MeteringRectangle.METERING_WEIGHT_MAX,
        )
        return true
    }

    fun clearFocusLock() {
        handler.post {
            focusRegion = null
            meteringRegion = null
            focusFollows = false
            applyRepeatingRequest()
        }
    }

    /**
     * Starts native `.rbraw` recording into [rbrawFile], or into [rbrawFd] when given (a detached descriptor on the
     * external drive, owned by the writer from here on; [rbrawFile] then only names the folder for `take.motion`).
     * Returns header if armed, or null on failure.
     */
    fun startRecording(
        rbrawFile: File,
        audioSampleRate: Int,
        audioChannels: Int,
        pixelFormat: Int = RawVideoNative.PIXEL_LOSSLESS10,
        deviceDegrees: Int = 0,
        rbrawFd: Int = -1,
    ): RbrawHeader? {
        val resultRef = AtomicReference<RbrawHeader?>(null)
        val latch = CountDownLatch(1)
        handler.post {
            try {
                val lens = activeLens
                if (lens == null || writerHandle != 0L) {
                    // The writer never took the drive's descriptor: close it here.
                    if (rbrawFd >= 0) runCatching { android.os.ParcelFileDescriptor.adoptFd(rbrawFd).close() }
                    return@post
                }

                val crop = RbrawFormat.computeCrop(lens.rawSize.width, lens.rawSize.height, cropPreset)
                val ringCap = recommendedRingCapacity(crop, pixelFormat)
                val hdr = buildHeader(lens, crop, audioSampleRate, audioChannels, pixelFormat, deviceDegrees)
                val handle = if (rbrawFd >= 0) {
                    RawVideoNative.writerOpenFd(
                        fd = rbrawFd,
                        headerInts = hdr.toIntArray(),
                        headerFloats = hdr.toFloatArray(),
                        cameraModel = hdr.cameraModel,
                        lensLabel = hdr.lensLabel,
                        ringCapacity = ringCap,
                        packThreads = 8,
                    )
                } else {
                    RawVideoNative.writerOpen(
                        path = rbrawFile.absolutePath,
                        headerInts = hdr.toIntArray(),
                        headerFloats = hdr.toFloatArray(),
                        cameraModel = hdr.cameraModel,
                        lensLabel = hdr.lensLabel,
                        ringCapacity = ringCap,
                        packThreads = 8,
                    )
                }
                if (handle == 0L) {
                    onError?.invoke("Failed to open .rbraw writer at ${rbrawFile.name}")
                    return@post
                }
                firstRecTsNs = 0L
                firstRecExposureNs = 0L
                lastRecTsNs = 0L
                recSubmittedCount = 0
                activeHeader = hdr
                motion = startMotion(lens, crop, File(rbrawFile.parentFile, MOTION_FILE_NAME), deviceDegrees)
                writerHandle = handle
                resultRef.set(hdr)
            } finally {
                latch.countDown()
            }
        }
        latch.await(3, TimeUnit.SECONDS)
        return resultRef.get()
    }

    /** Polls live native ring/write stats (or hardware Log encoder stats) safely from any thread while recording. */
    fun currentWriterStats(): RbrawWriterStats? {
        hwRecorder?.let { return it.stats() }
        val h = writerHandle
        if (h == 0L) return null
        val longs = LongArray(7)
        val doubles = DoubleArray(2)
        return if (RawVideoNative.writerStats(h, longs, doubles)) RbrawWriterStats.fromArrays(longs, doubles) else null
    }

    /** Starts live GPU Apple Log -> hardware HEVC/AV1 MP4 recording into `Movies/RawBoy Video/`. */
    fun startHwLogRecording(
        codec: RbrawFormat.RecordingCodec,
        bitratePreset: RbrawFormat.HwBitratePreset,
        deviceDegrees: Int,
        withAudio: Boolean,
    ): Boolean {
        val okRef = AtomicReference(false)
        val latch = CountDownLatch(1)
        handler.post {
            try {
                val lens = activeLens
                if (lens == null || writerHandle != 0L || hwRecorder != null) return@post
                val crop = RbrawFormat.computeCrop(lens.rawSize.width, lens.rawSize.height, cropPreset)
                val rotation = ((lens.sensorOrientation + deviceDegrees) % 360 + 360) % 360
                val rec = LiveHwVideoRecorder(
                    context = appContext,
                    codec = codec,
                    bitratePreset = bitratePreset,
                    crop = crop,
                    sensorWidth = lens.rawSize.width,
                    sensorHeight = lens.rawSize.height,
                    rotation = rotation,
                    fps = frameRate.fps,
                    withAudio = withAudio,
                    realtimeTimestamps = lens.timestampSource == CameraMetadata.SENSOR_INFO_TIMESTAMP_SOURCE_REALTIME,
                    viewfinder = rawFrames,
                )
                val motionDir = appContext.getExternalFilesDir("motion")
                val clipBase = rec.displayName.substringBeforeLast('.')
                val hwMotion = if (motionDir != null) {
                    startMotion(
                        lens = lens,
                        crop = crop,
                        file = File(motionDir, "$clipBase.motion"),
                        deviceDegrees = deviceDegrees,
                        videoName = clipBase,
                        width = rec.outputWidth,
                        height = rec.outputHeight,
                        flat = true,
                        bitrate = rec.bitrateBps,
                    )
                } else null
                hwMotion?.let { m -> rec.onPresented = m::onEncoded }
                if (rec.start()) {
                    recSubmittedCount = 0
                    motion = hwMotion
                    hwRecorder = rec
                    okRef.set(true)
                } else {
                    hwMotion?.abort()
                    onError?.invoke("Failed to start ${codec.chipLabel} hardware encoder")
                }
            } finally {
                latch.countDown()
            }
        }
        latch.await(3, TimeUnit.SECONDS)
        return okRef.get()
    }

    /** Stops live hardware Log recording and finalizes the MP4 file (and its `.motion` file when GYRO was on). */
    fun stopHwLogRecording(): LiveHwVideoRecorder.Result? {
        val recRef = AtomicReference<LiveHwVideoRecorder?>(null)
        val motionRef = AtomicReference<MotionRecording?>(null)
        val latch = CountDownLatch(1)
        handler.post {
            recRef.set(hwRecorder)
            motionRef.set(motion)
            hwRecorder = null
            motion = null
            latch.countDown()
        }
        latch.await(2, TimeUnit.SECONDS)
        val res = recRef.get()?.stop()
        motionRef.get()?.let { m ->
            if (res != null && res.uri != null && res.fileStartSensorNs > 0L && m.encodedFrames > 3) {
                m.finish(res.fileStartSensorNs, 0L)
            } else {
                m.abort()
            }
        }
        return res
    }

    /**
     * Stops recording, flushes queued frames, patches the `.rbraw` footer & A/V sync offset. [stopAudio] ends the sound
     * once no more frames are taken, given the `CLOCK_BOOTTIME` at which the picture ends (null: no frame was taken).
     */
    fun stopRecording(stopAudio: (endBootNs: Long?) -> AudioWavRecorder.Result?): RecordingOutcome? {
        val handleRef = AtomicReference<Long>(0L)
        val hdrRef = AtomicReference<RbrawHeader?>(null)
        val motionRef = AtomicReference<MotionRecording?>(null)
        var f0Ts = 0L
        var f0Exp = 0L
        var fLastTs = 0L
        val latch = CountDownLatch(1)

        handler.post {
            handleRef.set(writerHandle)
            hdrRef.set(activeHeader)
            motionRef.set(motion)
            motion = null
            f0Ts = firstRecTsNs
            f0Exp = firstRecExposureNs
            fLastTs = lastRecTsNs
            writerHandle = 0L
            activeHeader = null
            latch.countDown()
        }
        latch.await(2, TimeUnit.SECONDS)

        val h = handleRef.get()
        val motionRec = motionRef.get()
        val hdr = hdrRef.get()
        val audioResult = stopAudio(
            if (hdr != null && fLastTs > 0L) fLastTs + 1_000_000_000L / hdr.targetFpsNum.coerceAtLeast(1) else null,
        )
        if (hdr == null || h == 0L) {
            motionRec?.abort()
            return null
        }
        // Frame 0's time is the video's time 0 (RawVideoNative frame timestamps, as GradedMp4Exporter reads them).
        if (motionRec != null) {
            if (f0Ts > 0L && motionRec.encodedFrames > 3) motionRec.finish(f0Ts, 0L) else motionRec.abort()
        }

        val audioOffsetUs = if (audioResult != null && f0Ts > 0L) {
            RbrawFormat.computeAudioOffsetUs(audioResult.startBoottimeNs, f0Ts, f0Exp)
        } else 0L

        val longs = LongArray(7)
        val doubles = DoubleArray(2)
        val ok = RawVideoNative.writerFinish(h, audioOffsetUs, longs, doubles)
        val err = if (ok) null else RawVideoNative.writerLastError(h).ifBlank { "I/O error finalizing .rbraw" }
        RawVideoNative.writerDestroy(h)

        val stats = RbrawWriterStats.fromArrays(longs, doubles)
        val durationSec = if (f0Ts > 0L && fLastTs > f0Ts) {
            (fLastTs - f0Ts) / 1_000_000_000.0
        } else {
            stats.framesWritten / hdr.targetFpsNum.coerceAtLeast(1).toDouble()
        }
        val actualFps = if (durationSec > 0.05 && stats.framesWritten > 1) {
            (stats.framesWritten - 1) / durationSec
        } else hdr.targetFpsNum.toDouble()

        return RecordingOutcome(
            stats = stats,
            header = hdr.copy(
                frameCount = stats.framesWritten,
                droppedFrames = stats.droppedFrames,
                audioOffsetUs = audioOffsetUs,
            ),
            firstFrameTsNs = f0Ts,
            lastFrameTsNs = fLastTs,
            actualFps = actualFps,
            durationSec = durationSec,
            audioOffsetUs = audioOffsetUs,
            error = err,
        )
    }

    fun release() {
        stop()
        thread.quitSafely()
    }

    /** Builds a detailed Phase 0 hardware capability report for Pixel 9 Pro / current device. */
    fun buildDiagnosticsReport(directMBps: Double? = null, fuseMBps: Double? = null): String = buildString {
        appendLine("RawBoy Video Diagnostics")
        appendLine("Device: ${Build.MANUFACTURER} ${Build.MODEL} (${Build.DEVICE})")
        appendLine("Build: ${Build.DISPLAY} · SDK ${Build.VERSION.SDK_INT}")
        if (Build.VERSION.SDK_INT >= 31) {
            appendLine("SoC: ${Build.SOC_MANUFACTURER} ${Build.SOC_MODEL}")
        }
        appendLine(
            "Session mode: ${if (usingRawOnly) "RAW-only (no ISP preview)" else "RAW + preview fallback"} · " +
                "Bus: ${if (usingRaw10Bus) "MIPI RAW10" else "RAW16 (RAW_SENSOR)"}",
        )
        val hw = LiveHwVideoRecorder.queryHardwareEncoders()
        appendLine(
            "HW Encoders: HEVC=${hw.hevcName ?: "none"}${if (hw.hevc10Bit) " (10-bit)" else ""} · " +
                "AV1=${hw.av1Name ?: "none"}${if (hw.av110Bit) " (10-bit)" else ""}",
        )
        if (directMBps != null) {
            appendLine(String.format(Locale.ROOT, "Direct /data 256 MB sequential write: %.1f MB/s", directMBps))
        }
        if (fuseMBps != null) {
            appendLine(String.format(Locale.ROOT, "External FUSE 128 MB sequential write: %.1f MB/s", fuseMBps))
        }
        appendLine()
        appendLine("Back RAW Lenses (${lenses.size}):")
        for (l in lenses) {
            val idStr = if (l.physicalId != null) "${l.cameraId}/${l.physicalId}" else l.cameraId
            val maxFps = if (l.minFrameDurationNs > 0) 1_000_000_000.0 / l.minFrameDurationNs else 0.0
            val tsName = if (l.timestampSource == CameraMetadata.SENSOR_INFO_TIMESTAMP_SOURCE_REALTIME) "REALTIME" else "UNKNOWN"
            appendLine("  [${l.label}] id=$idStr · ${String.format(Locale.ROOT, "%.0fmm eq (%.2fmm f/%.2f)", l.eqFocalMm, l.focalMm, l.fNumber)}")
            appendLine("      RAW_SENSOR: ${l.rawSize.width}x${l.rawSize.height} (max ~${String.format(Locale.ROOT, "%.1f", maxFps)} fps, white=${l.whiteLevel}, CFA=${l.cfa})")
            if (l.raw10Sizes.isNotEmpty()) {
                appendLine("      RAW10 sizes: ${l.raw10Sizes.joinToString { "${it.width}x${it.height}" }}")
            } else {
                appendLine("      RAW10 sizes: none")
            }
            appendLine("      AE FPS ranges: ${l.aeFpsRanges.joinToString { "[${it.lower},${it.upper}]" }} (exact 24: ${l.hasExact24Fps})")
            appendLine("      ISO: ${l.isoRange.lower}..${l.isoRange.upper} · Exp: ${l.exposureRangeNs.lower / 1000}us..${l.exposureRangeNs.upper / 1_000_000}ms · OIS=${l.hasOis} · Clock=$tsName")
        }
    }

    @SuppressLint("MissingPermission")
    private fun openCamera(lens: RawLens) {
        try {
            manager.openCamera(lens.cameraId, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    if (!started) {
                        camera.close()
                        return
                    }
                    cameraDevice = camera
                    if (needsPreviewStream && liveTexture() == null) {
                        // No RAW-only session in between: setSurfaceTexture builds it when the texture comes.
                        Log.i(TAG, "camera ${lens.cameraId} open, waiting for the viewfinder's texture")
                        return
                    }
                    createSession(camera, lens, rawOnly = !fallbackTried && !needsPreviewStream)
                }

                override fun onDisconnected(camera: CameraDevice) {
                    camera.close()
                    if (cameraDevice == camera) cameraDevice = null
                }

                override fun onError(camera: CameraDevice, error: Int) {
                    camera.close()
                    if (cameraDevice == camera) cameraDevice = null
                    onError?.invoke("Camera error ($error)")
                }
            }, handler)
        } catch (t: Throwable) {
            Log.e(TAG, "openCamera failed", t)
            onError?.invoke("Cannot open camera: ${t.message}")
        }
    }

    private fun createSession(camera: CameraDevice, lens: RawLens, rawOnly: Boolean) {
        rawReader?.close()
        val wantRaw10 = sensorBusFormat == RbrawFormat.SensorBusFormat.RAW10 && supportsRaw10(lens)
        val imgFormat = if (wantRaw10) ImageFormat.RAW10 else ImageFormat.RAW_SENSOR
        usingRaw10Bus = wantRaw10
        val reader = ImageReader.newInstance(lens.rawSize.width, lens.rawSize.height, imgFormat, MAX_IMAGES)
        reader.setOnImageAvailableListener({ r -> onRawImage(lens, r) }, handler)
        rawReader = reader
        // Without the viewfinder's texture yet, the session is RAW-only until setSurfaceTexture builds it again.
        usingRawOnly = rawOnly || liveTexture() == null
        framesWithoutNeutral = 0
        val generation = ++sessionGeneration
        Log.i(
            TAG,
            "session on camera ${lens.cameraId}: ${if (usingRawOnly) "RAW-only" else "RAW + preview"} (${if (wantRaw10) "RAW10" else "RAW16"})",
        )

        val outputs = ArrayList<OutputConfiguration>(2)
        val rawOut = OutputConfiguration(reader.surface)
        if (lens.physicalId != null) {
            rawOut.setPhysicalCameraId(lens.physicalId)
        }
        outputs.add(rawOut)

        if (!rawOnly) {
            val st = liveTexture()
            if (st != null) {
                st.setDefaultBufferSize(1280, 960)
                fallbackSurface?.release()
                val surf = Surface(st)
                fallbackSurface = surf
                val prevOut = OutputConfiguration(surf)
                if (lens.physicalId != null) prevOut.setPhysicalCameraId(lens.physicalId)
                outputs.add(prevOut)
            }
        }

        val config = SessionConfiguration(
            SessionConfiguration.SESSION_REGULAR,
            outputs,
            executor,
            object : CameraCaptureSession.StateCallback() {
                override fun onConfigured(s: CameraCaptureSession) {
                    if (!started || cameraDevice != camera || generation != sessionGeneration) {
                        s.close()
                        return
                    }
                    session = s
                    publishViewfinderFrame(lens)
                    applyRepeatingRequest()
                }

                override fun onConfigureFailed(s: CameraCaptureSession) {
                    s.close()
                    if (generation != sessionGeneration) return
                    if (rawOnly && !fallbackTried && liveTexture() != null) {
                        Log.w(TAG, "RAW-only session rejected; retrying with preview surface fallback")
                        fallbackTried = true
                        createSession(camera, lens, rawOnly = false)
                    } else if (!rawOnly && autoSwitched) {
                        // The missing-neutral check asked for this session and the phone refused it: back to RAW-only
                        // (default neutral, as before the check), and no more switching in this process.
                        Log.w(TAG, "RAW + preview session rejected after the missing-neutral switch; back to RAW-only")
                        autoSwitched = false
                        needsPreviewStream = false
                        detectsMissing3a = false
                        createSession(camera, lens, rawOnly = true)
                    } else {
                        onError?.invoke("Camera session configuration failed for ${lens.label}")
                    }
                }
            },
        )
        try {
            camera.createCaptureSession(config)
        } catch (t: Throwable) {
            Log.e(TAG, "createCaptureSession failed", t)
            onError?.invoke("Session error: ${t.message}")
        }
    }

    private fun publishViewfinderFrame(lens: RawLens) {
        val crop = RbrawFormat.computeCrop(lens.rawSize.width, lens.rawSize.height, cropPreset)
        val swap = lens.sensorOrientation % 180 != 0
        onViewfinderFrame?.invoke(
            ViewfinderRenderer.Frame(
                bufferWidth = crop.width / 2,
                bufferHeight = crop.height / 2,
                rotation = lens.sensorOrientation,
                fullWidth = if (swap) crop.height else crop.width,
                fullHeight = if (swap) crop.width else crop.height,
                scale = 1f,
                raw = true,
                rawCropX = crop.width.toFloat() / lens.rawSize.width.toFloat(),
                rawCropY = crop.height.toFloat() / lens.rawSize.height.toFloat(),
            ),
        )
    }

    private fun buildRequestBuilder(camera: CameraDevice, lens: RawLens, reader: ImageReader): CaptureRequest.Builder {
        val physicalIds = lens.physicalId?.let(::setOf)
        val builder = runCatching {
            if (physicalIds != null) camera.createCaptureRequest(CameraDevice.TEMPLATE_RECORD, physicalIds)
            else camera.createCaptureRequest(CameraDevice.TEMPLATE_RECORD)
        }.getOrElse {
            if (physicalIds != null) {
                runCatching { camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW, physicalIds) }
                    .getOrElse { camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW) }
            } else {
                camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW)
            }
        }
        fun <T> setForLens(key: CaptureRequest.Key<T>, value: T) {
            builder.set(key, value)
            lens.physicalId?.let { id -> runCatching { builder.setPhysicalCameraKey(key, value, id) } }
        }
        builder.addTarget(reader.surface)
        if (!usingRawOnly) {
            fallbackSurface?.let { builder.addTarget(it) }
        }

        val ctrl = exposureControl
        val rate = frameRate
        val fpsRange = pickFpsRange(lens.aeFpsRanges, rate.fps)
        builder.set(CaptureRequest.CONTROL_MODE, CameraMetadata.CONTROL_MODE_AUTO)
        builder.set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, fpsRange)
        setForLens(CaptureRequest.STATISTICS_LENS_SHADING_MAP_MODE, CameraMetadata.STATISTICS_LENS_SHADING_MAP_MODE_ON)
        builder.set(CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE, CameraMetadata.CONTROL_VIDEO_STABILIZATION_MODE_OFF)
        if (lens.hasOis) {
            setForLens(
                CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE,
                if (ctrl.oisEnabled) CameraMetadata.LENS_OPTICAL_STABILIZATION_MODE_ON
                else CameraMetadata.LENS_OPTICAL_STABILIZATION_MODE_OFF,
            )
        }

        // The lens's shift samples, which the stabilized export needs to undo the optical stabilization's part.
        val oisData = lens.characteristics.get(CameraCharacteristics.STATISTICS_INFO_AVAILABLE_OIS_DATA_MODES)
        if (motionDataEnabled && oisData != null && CameraMetadata.STATISTICS_OIS_DATA_MODE_ON in oisData) {
            setForLens(CaptureRequest.STATISTICS_OIS_DATA_MODE, CameraMetadata.STATISTICS_OIS_DATA_MODE_ON)
        }

        val fr = focusRegion
        if (fr != null) {
            builder.set(
                CaptureRequest.CONTROL_AF_MODE,
                if (focusFollows) CameraMetadata.CONTROL_AF_MODE_CONTINUOUS_VIDEO else CameraMetadata.CONTROL_AF_MODE_AUTO,
            )
            builder.set(CaptureRequest.CONTROL_AF_REGIONS, arrayOf(fr))
        } else {
            builder.set(CaptureRequest.CONTROL_AF_MODE, CameraMetadata.CONTROL_AF_MODE_CONTINUOUS_VIDEO)
        }

        val isManual = ctrl.shutterPreset.isManual || ctrl.manualIso != null
        if (isManual) {
            builder.set(CaptureRequest.CONTROL_AE_MODE, CameraMetadata.CONTROL_AE_MODE_OFF)
            val defaultNs = RbrawFormat.ShutterPreset.ANGLE_180.exposureNs(rate.fps)!!
            val expNs = (ctrl.shutterPreset.exposureNs(rate.fps) ?: latestMeta?.exposureTimeNs ?: defaultNs)
                .coerceIn(lens.exposureRangeNs.lower, minOf(lens.exposureRangeNs.upper, rate.maxExposureNs))
            val iso = (ctrl.manualIso ?: latestMeta?.iso ?: 100)
                .coerceIn(lens.isoRange.lower, lens.isoRange.upper)
            builder.set(CaptureRequest.SENSOR_FRAME_DURATION, rate.frameDurationNs)
            builder.set(CaptureRequest.SENSOR_EXPOSURE_TIME, expNs)
            builder.set(CaptureRequest.SENSOR_SENSITIVITY, iso)
            builder.set(CaptureRequest.CONTROL_POST_RAW_SENSITIVITY_BOOST, 100)
        } else {
            builder.set(CaptureRequest.CONTROL_AE_MODE, CameraMetadata.CONTROL_AE_MODE_ON)
            builder.set(CaptureRequest.CONTROL_AE_LOCK, ctrl.aeLocked)
            val mr = meteringRegion
            if (mr != null && (lens.characteristics.get(CameraCharacteristics.CONTROL_MAX_REGIONS_AE) ?: 0) > 0) {
                builder.set(CaptureRequest.CONTROL_AE_REGIONS, arrayOf(mr))
            }
            val step = lens.characteristics.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_STEP)?.toFloat() ?: (1f / 6f)
            val range = lens.characteristics.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE)
            if (range != null && step > 0f) {
                val steps = (ctrl.evCompensation / step).roundToInt().coerceIn(range.lower, range.upper)
                builder.set(CaptureRequest.CONTROL_AE_EXPOSURE_COMPENSATION, steps)
            }
        }
        // The torch: FLASH_MODE works with AE ON and OFF alike (never ON_AUTO_FLASH here). A lock taken before the
        // torch came on keeps its exposure and white balance: the light then shows as it is.
        builder.set(
            CaptureRequest.FLASH_MODE,
            if (torchOn && hasTorch(lens)) CameraMetadata.FLASH_MODE_TORCH else CameraMetadata.FLASH_MODE_OFF,
        )
        // The lock holds white balance too, in manual exposure as well: every frame's as-shot neutral is what the
        // develop balances with, so a drifting AWB would shift the colour mid-take.
        builder.set(CaptureRequest.CONTROL_AWB_LOCK, ctrl.aeLocked)
        return builder
    }

    private fun applyRepeatingRequest() {
        val cam = cameraDevice ?: return
        val s = session ?: return
        val lens = activeLens ?: return
        val reader = rawReader ?: return
        try {
            val req = buildRequestBuilder(cam, lens, reader).build()
            s.setRepeatingRequest(req, captureCallback, handler)
        } catch (t: Throwable) {
            Log.e(TAG, "setRepeatingRequest failed", t)
        }
    }

    private fun triggerSingleFocus() {
        val cam = cameraDevice ?: return
        val s = session ?: return
        val lens = activeLens ?: return
        val reader = rawReader ?: return
        try {
            val trig = buildRequestBuilder(cam, lens, reader)
            trig.set(CaptureRequest.CONTROL_AF_TRIGGER, CameraMetadata.CONTROL_AF_TRIGGER_START)
            s.capture(trig.build(), captureCallback, handler)
            applyRepeatingRequest()
        } catch (t: Throwable) {
            Log.w(TAG, "focus trigger failed", t)
        }
    }

    private val captureCallback = object : CameraCaptureSession.CaptureCallback() {
        override fun onCaptureCompleted(
            session: CameraCaptureSession,
            request: CaptureRequest,
            result: TotalCaptureResult,
        ) {
            val lens = activeLens ?: return
            val ts = result.get(CaptureResult.SENSOR_TIMESTAMP) ?: return
            val srcResult: CaptureResult = lens.physicalId?.let { result.physicalCameraTotalResults[it] } ?: result
            val c = lens.characteristics

            val black = srcResult.get(CaptureResult.SENSOR_DYNAMIC_BLACK_LEVEL)?.takeIf { it.size >= 4 }
                ?: c.get(CameraCharacteristics.SENSOR_BLACK_LEVEL_PATTERN)?.let { p ->
                    FloatArray(4) { i -> p.getOffsetForIndex(i % 2, i / 2).toFloat() }
                } ?: floatArrayOf(64f, 64f, 64f, 64f)
            val white = (srcResult.get(CaptureResult.SENSOR_DYNAMIC_WHITE_LEVEL)
                ?: c.get(CameraCharacteristics.SENSOR_INFO_WHITE_LEVEL)
                ?: 1023).toFloat()
            // 0/0 (OnePlus, RAW-only) is NaN as a float, which coerceAtLeast lets through and which blacked out the
            // whole develop: only finite, positive neutrals count.
            val reported = srcResult.get(CaptureResult.SENSOR_NEUTRAL_COLOR_POINT)?.takeIf { it.size >= 3 }
                ?.let { n -> FloatArray(3) { i -> n[i].toFloat() } }
                ?.takeIf { n -> n.all { it.isFinite() && it > 0f } }
            if (reported != null) {
                lastNeutral = reported
                framesWithoutNeutral = 0
            } else if (detectsMissing3a && usingRawOnly && !needsPreviewStream && writerHandle == 0L &&
                ++framesWithoutNeutral >= NO_NEUTRAL_FRAMES && liveTexture() != null
            ) {
                Log.w(TAG, "no as-shot neutral in $framesWithoutNeutral RAW-only frames: adding the preview stream")
                needsPreviewStream = true
                autoSwitched = true
                cameraDevice?.let { createSession(it, lens, rawOnly = false) }
                return
            }
            val neutral = reported ?: lastNeutral ?: floatArrayOf(0.5f, 1f, 0.6f)

            val map = srcResult.get(CaptureResult.STATISTICS_LENS_SHADING_CORRECTION_MAP)
            var shading: FloatArray? = lastShadingRef
            var sCols = lastShadingCols
            var sRows = lastShadingRows
            if (map != null) {
                val vals = FloatArray(map.gainFactorCount)
                map.copyGainFactors(vals, 0)
                val rgba = FloatArray(map.columnCount * map.rowCount * 4) { i ->
                    val pt = i / 4
                    when (i % 4) {
                        0 -> vals[pt * 4]
                        1 -> (vals[pt * 4 + 1] + vals[pt * 4 + 2]) * 0.5f
                        2 -> vals[pt * 4 + 3]
                        else -> 1f
                    }
                }
                if (lastShadingRef == null || lastShadingCols != map.columnCount || lastShadingRows != map.rowCount ||
                    !rgba.contentEquals(lastShadingRef)
                ) {
                    lastShadingRef = rgba
                    lastShadingCols = map.columnCount
                    lastShadingRows = map.rowCount
                }
                shading = lastShadingRef
                sCols = lastShadingCols
                sRows = lastShadingRows
            }

            val noisePairs = srcResult.get(CaptureResult.SENSOR_NOISE_PROFILE)
            val noise = if (noisePairs != null && noisePairs.isNotEmpty()) {
                var sumS = 0.0
                var sumO = 0.0
                for (p in noisePairs) {
                    sumS += p.first
                    sumO += p.second
                }
                floatArrayOf((sumS / noisePairs.size).toFloat(), (sumO / noisePairs.size).toFloat())
            } else floatArrayOf(0f, 0f)

            val expNs = srcResult.get(CaptureResult.SENSOR_EXPOSURE_TIME) ?: 0L
            val durNs = srcResult.get(CaptureResult.SENSOR_FRAME_DURATION) ?: 0L
            val iso = srcResult.get(CaptureResult.SENSOR_SENSITIVITY) ?: 100
            val boost = srcResult.get(CaptureResult.CONTROL_POST_RAW_SENSITIVITY_BOOST) ?: 100
            val focus = srcResult.get(CaptureResult.LENS_FOCUS_DISTANCE) ?: 0f

            val snap = MetaSnapshot(
                timestampNs = ts,
                exposureTimeNs = expNs,
                frameDurationNs = durNs,
                iso = iso,
                postRawBoost = boost,
                focusDistance = focus,
                black = black,
                white = white,
                neutral = neutral,
                noise = noise,
                shading = shading,
                shadingCols = sCols,
                shadingRows = sRows,
            )
            latestMeta = snap
            motion?.onFrame(srcResult)
            metaByTimestamp[ts] = snap
            while (metaByTimestamp.size > 16) {
                val oldest = metaByTimestamp.keys.firstOrNull() ?: break
                metaByTimestamp.remove(oldest)
            }

            // Rolling FPS & HUD telemetry (~6 Hz)
            if (fpsWindowStartNs == 0L) fpsWindowStartNs = ts
            fpsWindowFrames++
            val winDt = ts - fpsWindowStartNs
            if (winDt >= 500_000_000L) {
                measuredFps = fpsWindowFrames * 1_000_000_000.0 / winDt.toDouble()
                fpsWindowStartNs = ts
                fpsWindowFrames = 0
            }
            if (ts - lastTelemetryReportNs >= 160_000_000L) {
                lastTelemetryReportNs = ts
                val ctrl = exposureControl
                onTelemetry?.invoke(
                    LiveTelemetry(
                        fps = measuredFps,
                        exposureTimeNs = expNs,
                        frameDurationNs = durNs,
                        iso = iso,
                        postRawBoost = boost,
                        focusDistance = focus,
                        aeLocked = ctrl.aeLocked,
                        manualExposure = ctrl.shutterPreset.isManual || ctrl.manualIso != null,
                        timestampSource = lens.timestampSource,
                        usingRawOnlySession = usingRawOnly,
                    ),
                )
            }
        }
    }

    private fun onRawImage(lens: RawLens, reader: ImageReader) {
        val img: Image = try {
            reader.acquireNextImage() ?: return
        } catch (_: Throwable) {
            return
        }
        try {
            val isRaw10 = img.format == ImageFormat.RAW10
            if (!isRaw10 && img.format != ImageFormat.RAW_SENSOR) return
            val plane = img.planes[0]
            val ts = img.timestamp
            val meta = metaByTimestamp[ts] ?: latestMeta

            // 1. Hot path: submit to native .rbraw ring writer if recording RAW.
            val handle = writerHandle
            if (handle != 0L && meta != null) {
                val ctrl = exposureControl
                val flags = (if (ctrl.aeLocked) RawVideoNative.FLAG_AE_LOCKED else 0) or
                    (if (ctrl.shutterPreset.isManual || ctrl.manualIso != null) RawVideoNative.FLAG_MANUAL_EXPOSURE else 0)
                jniMetaLongs[0] = ts
                jniMetaLongs[1] = meta.exposureTimeNs
                jniMetaLongs[2] = meta.frameDurationNs
                jniMetaInts[0] = meta.iso
                jniMetaInts[1] = meta.postRawBoost
                jniMetaInts[2] = flags
                jniMetaFloats[0] = meta.focusDistance
                jniMetaFloats[1] = meta.black[0]
                jniMetaFloats[2] = meta.black[1]
                jniMetaFloats[3] = meta.black[2]
                jniMetaFloats[4] = meta.black[3]
                jniMetaFloats[5] = meta.neutral[0]
                jniMetaFloats[6] = meta.neutral[1]
                jniMetaFloats[7] = meta.neutral[2]
                jniMetaFloats[8] = meta.noise[0]
                jniMetaFloats[9] = meta.noise[1]

                val submitted = if (isRaw10) {
                    RawVideoNative.writerSubmitRaw10(
                        handle = handle,
                        rawBuffer = plane.buffer,
                        rawWidth = img.width,
                        rawHeight = img.height,
                        rowStride = plane.rowStride,
                        metaLongs = jniMetaLongs,
                        metaInts = jniMetaInts,
                        metaFloats = jniMetaFloats,
                        shading = meta.shading,
                        shadingCols = meta.shadingCols,
                        shadingRows = meta.shadingRows,
                    )
                } else {
                    RawVideoNative.writerSubmit(
                        handle = handle,
                        rawBuffer = plane.buffer,
                        rawWidth = img.width,
                        rawHeight = img.height,
                        rowStride = plane.rowStride,
                        metaLongs = jniMetaLongs,
                        metaInts = jniMetaInts,
                        metaFloats = jniMetaFloats,
                        shading = meta.shading,
                        shadingCols = meta.shadingCols,
                        shadingRows = meta.shadingRows,
                    )
                }
                if (submitted) {
                    if (firstRecTsNs == 0L) {
                        firstRecTsNs = ts
                        firstRecExposureNs = meta.exposureTimeNs
                    }
                    lastRecTsNs = ts
                    recSubmittedCount++
                    // Time in the exported video = time since the first frame, as GradedMp4Exporter stamps it.
                    motion?.onEncoded(ts, ts - firstRecTsNs)
                }
            }

            // Prepare a 16-bit buffer for GPU consumers (live HW Log recorder and/or viewfinder) when using RAW10 bus.
            val activeHw = hwRecorder
            val isRecording = handle != 0L || activeHw != null
            val stride = if (isRecording) previewStrideWhileRecording.coerceAtLeast(1) else 1
            val shouldOfferPreview = stride <= 1 || (recSubmittedCount % stride == 0)
            val needGpu16 = meta != null && (activeHw != null || shouldOfferPreview)
            if (needGpu16) {
                val gpuBuf: java.nio.ByteBuffer
                val gpuStride: Int
                if (isRaw10) {
                    val needed = img.width * img.height * 2
                    val existing = raw10UnpackBuf
                    val dst = if (existing != null && existing.capacity() >= needed) {
                        existing
                    } else {
                        java.nio.ByteBuffer.allocateDirect(needed)
                            .order(java.nio.ByteOrder.nativeOrder())
                            .also { raw10UnpackBuf = it }
                    }
                    dst.clear()
                    if (!RawVideoNative.unpackMipiRaw10(plane.buffer, img.width, img.height, plane.rowStride, dst)) {
                        return
                    }
                    gpuBuf = dst
                    gpuStride = img.width * 2
                } else {
                    gpuBuf = plane.buffer
                    gpuStride = plane.rowStride
                }

                // 2. Live hardware Apple Log recording (DirectLog HEVC / AV1).
                var taken = false
                if (activeHw != null) {
                    if (activeHw.submitFrame(
                            plane = gpuBuf,
                            width = img.width,
                            height = img.height,
                            rowStride = gpuStride,
                            cfa = lens.cfa,
                            black = meta.black,
                            white = meta.white,
                            neutral = meta.neutral,
                            colorRowMajor = lens.cameraToSrgb,
                            extraBlack = lens.extraBlack,
                            shading = meta.shading,
                            shadingCols = meta.shadingCols,
                            shadingRows = meta.shadingRows,
                            timestampNs = ts,
                            postRawBoost = meta.postRawBoost,
                        )
                    ) {
                        recSubmittedCount++
                        taken = true
                    }
                }

                // 3. Live monitoring: the recorder's copy when it took one, else one in RawPreviewFrames' own 3-slot pool.
                if (shouldOfferPreview && taken) {
                    activeHw?.showLast(rawFrames)
                } else if (shouldOfferPreview) {
                    rawFrames.offer(
                        plane = gpuBuf,
                        width = img.width,
                        height = img.height,
                        rowStride = gpuStride,
                        cfa = lens.cfa,
                        black = meta.black,
                        white = meta.white,
                        neutral = meta.neutral,
                        colorRowMajor = lens.cameraToSrgb,
                        extraBlack = lens.extraBlack,
                        shading = meta.shading,
                        shadingCols = meta.shadingCols,
                        shadingRows = meta.shadingRows,
                        timestampNs = ts,
                    )
                }
            }
        } finally {
            img.close()
        }
    }

    private fun closeSessionAndDevice() {
        runCatching { session?.close() }
        session = null
        runCatching { cameraDevice?.close() }
        cameraDevice = null
        runCatching { rawReader?.close() }
        rawReader = null
        runCatching { fallbackSurface?.release() }
        fallbackSurface = null
        metaByTimestamp.clear()
        latestMeta = null
        lastNeutral = null
        framesWithoutNeutral = 0
        fpsWindowStartNs = 0L
        fpsWindowFrames = 0
    }

    /**
     * Starts the take's motion data, or null when the phone has no gyroscope or stamps frames on another clock than
     * the sensors' (then the take is simply not stabilizable). The stream is the raw [crop] of the raw buffer.
     */
    private fun startMotion(
        lens: RawLens,
        crop: RbrawFormat.CropRect,
        file: File,
        deviceDegrees: Int,
        videoName: String = "take",
        width: Int? = null,
        height: Int? = null,
        flat: Boolean = false,
        bitrate: Int = 0,
    ): MotionRecording? {
        if (!motionDataEnabled) return null
        val sensors = motionSensors ?: return null
        if (lens.timestampSource != CameraMetadata.SENSOR_INFO_TIMESTAMP_SOURCE_REALTIME) return null
        val active = lens.characteristics.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE)
        // Intrinsics and OIS shifts are in active-array pixels; the raw buffer may be a scaled mode of it.
        val scale = if (active != null && active.width() > 0) lens.rawSize.width.toFloat() / active.width() else 1f
        val turns = ((deviceDegrees / 90) % 4 + 4) % 4
        val uprightDeg = ((lens.sensorOrientation + turns * 90) % 360 + 360) % 360
        val swap = uprightDeg % 180 != 0
        return MotionRecording.start(
            appContext, sensors, file, videoName,
            MotionLens(
                lens.label, lens.cameraId, lens.physicalId, false, lens.sensorOrientation,
                Size(crop.width, crop.height), 1f, 1f, lens.characteristics,
            ),
            turns = turns,
            width = width ?: if (swap) crop.height else crop.width,
            height = height ?: if (swap) crop.width else crop.height,
            flat = flat,
            fps = frameRate.fps,
            bitrate = bitrate,
            activeArray = intArrayOf(0, 0, crop.width, crop.height),
            pixelScale = scale,
            originX = crop.x.toFloat(),
            originY = crop.y.toFloat(),
        )
    }

    private fun buildHeader(
        lens: RawLens,
        crop: RbrawFormat.CropRect,
        audioSampleRate: Int,
        audioChannels: Int,
        pixelFormat: Int,
        deviceDegrees: Int,
    ): RbrawHeader {
        val c = lens.characteristics
        val cm1 = c.get(CameraCharacteristics.SENSOR_COLOR_TRANSFORM1)?.let(::toFloats) ?: RbrawHeader.identity3()
        val cm2 = c.get(CameraCharacteristics.SENSOR_COLOR_TRANSFORM2)?.let(::toFloats) ?: FloatArray(9)
        val cal1 = c.get(CameraCharacteristics.SENSOR_CALIBRATION_TRANSFORM1)?.let(::toFloats) ?: RbrawHeader.identity3()
        val cal2 = c.get(CameraCharacteristics.SENSOR_CALIBRATION_TRANSFORM2)?.let(::toFloats) ?: RbrawHeader.identity3()
        val fm1 = c.get(CameraCharacteristics.SENSOR_FORWARD_MATRIX1)?.let(::toFloats) ?: FloatArray(9)
        val fm2 = c.get(CameraCharacteristics.SENSOR_FORWARD_MATRIX2)?.let(::toFloats) ?: FloatArray(9)
        val ill1 = c.get(CameraCharacteristics.SENSOR_REFERENCE_ILLUMINANT1) ?: 21
        val ill2 = c.get(CameraCharacteristics.SENSOR_REFERENCE_ILLUMINANT2)?.toInt() ?: 0
        val uprightRotation = ((lens.sensorOrientation + deviceDegrees) % 360 + 360) % 360
        return RbrawHeader(
            sensorWidth = lens.rawSize.width,
            sensorHeight = lens.rawSize.height,
            cropX = crop.x,
            cropY = crop.y,
            cropWidth = crop.width,
            cropHeight = crop.height,
            cfaPattern = lens.cfa,
            pixelFormat = pixelFormat,
            whiteLevel = lens.whiteLevel,
            sensorOrientation = uprightRotation,
            targetFpsNum = frameRate.fps,
            targetFpsDen = 1,
            illuminant1 = ill1,
            illuminant2 = ill2,
            colorMatrix1 = cm1,
            colorMatrix2 = cm2,
            calibration1 = cal1,
            calibration2 = cal2,
            forwardMatrix1 = fm1,
            forwardMatrix2 = fm2,
            cameraToSrgb = FloatArray(9) { lens.cameraToSrgb[it].toFloat() },
            focalLengthMm = lens.focalMm,
            apertureF = lens.fNumber,
            extraBlack = lens.extraBlack,
            cameraModel = "${Build.MANUFACTURER} ${Build.MODEL}".trim(),
            lensLabel = lens.label,
            timestampSource = lens.timestampSource,
            audioSampleRate = audioSampleRate,
            audioChannels = audioChannels,
            audioBitsPerSample = 16,
        )
    }

    private fun discoverBackRawLenses(): List<RawLens> {
        data class Cand(
            val cameraId: String,
            val physicalId: String?,
            val logical: Boolean,
            val c: CameraCharacteristics,
            val rawSize: Size,
            val raw10Sizes: List<Size>,
            val focalMm: Float,
            val eqFocalMm: Float,
        ) {
            val name: String = if (physicalId != null) "$cameraId/$physicalId" else cameraId
        }

        val candidates = ArrayList<Cand>()
        val isTensor = Build.VERSION.SDK_INT >= 31 &&
            Build.SOC_MANUFACTURER.equals("Google", ignoreCase = true)

        fun inspect(camId: String, physId: String?, c: CameraCharacteristics, logical: Boolean) {
            if (c.get(CameraCharacteristics.LENS_FACING) != CameraCharacteristics.LENS_FACING_BACK) return
            val caps = c.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES) ?: return
            if (CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES_RAW !in caps) return
            val map = c.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP) ?: return
            val rawSize = map.getOutputSizes(ImageFormat.RAW_SENSOR)
                ?.maxByOrNull { it.width.toLong() * it.height } ?: return
            val raw10Sizes = map.getOutputSizes(ImageFormat.RAW10)?.toList().orEmpty()
            val focal = c.get(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)?.firstOrNull() ?: 5f
            val sensorSize = c.get(CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE)
            val diag = if (sensorSize != null && sensorSize.width > 0f && sensorSize.height > 0f) {
                hypot(sensorSize.width.toDouble(), sensorSize.height.toDouble()).toFloat()
            } else 8f
            val eqFocal = focal * (43.2666f / diag)
            candidates.add(Cand(camId, physId, logical, c, rawSize, raw10Sizes, focal, eqFocal))
        }

        for (id in manager.cameraIdList) {
            val c = runCatching { manager.getCameraCharacteristics(id) }.getOrNull() ?: continue
            val physIds = c.physicalCameraIds
            val logical = physIds.size > 1
            inspect(id, null, c, logical)
            for (pid in physIds) {
                val pc = runCatching { manager.getCameraCharacteristics(pid) }.getOrNull() ?: continue
                inspect(id, pid, pc, logical = false)
            }
        }

        // OnePlus (11 measured in RawBoy Camera): raw through logical camera 0 froze the stream and its colour matrix
        // is the selfie camera's, so stand-alone cameras (2 main, 3 ultrawide) win over logical ones.
        val standaloneOverLogical = Build.MANUFACTURER.equals("oneplus", ignoreCase = true)
        val choice = LensChoice.choose(
            found = candidates.map {
                LensChoice.Candidate(it.name, physical = it.physicalId != null, logical = it.logical, focal = it.eqFocalMm)
            },
            standaloneOverLogical = standaloneOverLogical,
        )
        if (choice.lenses.isEmpty()) return emptyList()

        val byName = candidates.associateBy { it.name }
        return choice.lenses.map { chosen ->
            val cand = byName.getValue(chosen.candidate.name)
            val label = chosen.label
            val c = cand.c
            val map = c.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
            val fpsRanges = c.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES)?.toList().orEmpty()
            val isoRange = c.get(CameraCharacteristics.SENSOR_INFO_SENSITIVITY_RANGE) ?: Range(50, 6400)
            val expRange = c.get(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE) ?: Range(100_000L, 1_000_000_000L)
            val oisModes = c.get(CameraCharacteristics.LENS_INFO_AVAILABLE_OPTICAL_STABILIZATION) ?: IntArray(0)
            RawLens(
                label = label,
                cameraId = cand.cameraId,
                physicalId = cand.physicalId,
                characteristics = c,
                rawSize = cand.rawSize,
                raw10Sizes = cand.raw10Sizes,
                sensorOrientation = c.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90,
                focalMm = cand.focalMm,
                eqFocalMm = cand.eqFocalMm,
                fNumber = c.get(CameraCharacteristics.LENS_INFO_AVAILABLE_APERTURES)?.firstOrNull() ?: 1.8f,
                cfa = c.get(CameraCharacteristics.SENSOR_INFO_COLOR_FILTER_ARRANGEMENT) ?: 0,
                whiteLevel = c.get(CameraCharacteristics.SENSOR_INFO_WHITE_LEVEL) ?: 1023,
                aeFpsRanges = fpsRanges,
                hasExact24Fps = fpsRanges.any { it.lower == 24 && it.upper == 24 },
                isoRange = isoRange,
                exposureRangeNs = expRange,
                minFrameDurationNs = map?.getOutputMinFrameDuration(ImageFormat.RAW_SENSOR, cand.rawSize) ?: 0L,
                timestampSource = c.get(CameraCharacteristics.SENSOR_INFO_TIMESTAMP_SOURCE)
                    ?: CameraMetadata.SENSOR_INFO_TIMESTAMP_SOURCE_UNKNOWN,
                hasOis = CameraMetadata.LENS_OPTICAL_STABILIZATION_MODE_ON in oisModes,
                cameraToSrgb = rawCameraToSrgb(c),
                extraBlack = if (isTensor) 1.46e-3f else 0f,
            )
        }
    }

    companion object {
        /** The take's motion data, beside `take.rbraw`. */
        const val MOTION_FILE_NAME = "take.motion"

        private const val TAG = "RawBoyVideoCam"
        private const val MAX_IMAGES = 10

        /** RAW-only frames in a row without an as-shot neutral before the preview stream is added (about 1 s). */
        private const val NO_NEUTRAL_FRAMES = 24
        private const val ILLUMINANT_D65 = CameraMetadata.SENSOR_REFERENCE_ILLUMINANT1_D65

        private val XYZ_FROM_SRGB = doubleArrayOf(
            0.412453, 0.357580, 0.180423,
            0.212671, 0.715160, 0.072169,
            0.019334, 0.119193, 0.950227,
        )

        private fun pickFpsRange(ranges: List<Range<Int>>, fps: Int): Range<Int> {
            val pick = RbrawFormat.pickFpsRange(ranges.map { it.lower to it.upper }, fps)
            return ranges.firstOrNull { pick != null && it.lower == pick.first && it.upper == pick.second }
                ?: ranges.firstOrNull { it.lower == 30 && it.upper == 30 }
                ?: Range(fps, fps)
        }

        private fun toDoubles(t: ColorSpaceTransform) = DoubleArray(9) { i -> t.getElement(i % 3, i / 3).toDouble() }
        private fun toFloats(t: ColorSpaceTransform) = FloatArray(9) { i -> t.getElement(i % 3, i / 3).toFloat() }

        /** LibRaw-equivalent camera RGB -> linear sRGB matrix (row-normalised D65 ColorMatrix * Calibration, inverted). */
        private fun rawCameraToSrgb(c: CameraCharacteristics): DoubleArray {
            val m1 = c.get(CameraCharacteristics.SENSOR_COLOR_TRANSFORM1)
            val m2 = c.get(CameraCharacteristics.SENSOR_COLOR_TRANSFORM2)
            val i2 = c.get(CameraCharacteristics.SENSOR_REFERENCE_ILLUMINANT2)?.toInt()
            val useSecond = (m2 != null && i2 == ILLUMINANT_D65) || m1 == null
            val cm = (if (useSecond) m2 else m1)?.let(::toDoubles) ?: return doubleArrayOf(
                1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0,
            )
            val cal = (if (useSecond) c.get(CameraCharacteristics.SENSOR_CALIBRATION_TRANSFORM2)
            else c.get(CameraCharacteristics.SENSOR_CALIBRATION_TRANSFORM1))?.let(::toDoubles)
            val camXyz = if (cal != null) Mat3.multiply(cal, cm) else cm
            val camRgb = Mat3.multiply(camXyz, XYZ_FROM_SRGB)
            for (row in 0 until 3) {
                val sum = camRgb[row * 3] + camRgb[row * 3 + 1] + camRgb[row * 3 + 2]
                if (!(sum > 1e-5)) return doubleArrayOf(1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0)
                for (col in 0 until 3) camRgb[row * 3 + col] /= sum
            }
            return runCatching { Mat3.inverse(camRgb) }.getOrElse {
                doubleArrayOf(1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0)
            }
        }
    }
}
