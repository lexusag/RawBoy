package app.rawboy.camera.capture

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.ImageFormat
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CameraMetadata
import android.hardware.camera2.CaptureFailure
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.CaptureResult
import android.hardware.camera2.DngCreator
import android.hardware.camera2.TotalCaptureResult
import android.hardware.camera2.params.ColorSpaceTransform
import android.hardware.camera2.params.DynamicRangeProfiles
import android.hardware.camera2.params.MeteringRectangle
import android.hardware.camera2.params.OutputConfiguration
import android.hardware.camera2.params.SessionConfiguration
import android.hardware.camera2.params.TonemapCurve
import android.location.Location
import android.media.Image
import android.media.ImageReader
import app.rawboy.export.DepthMap
import app.rawboy.retouch.HardwareDepth
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.util.Size
import android.util.Log
import android.util.Range
import android.view.Surface
import androidx.exifinterface.media.ExifInterface
import app.rawboy.auto.analysis.AutoTone
import app.rawboy.auto.analysis.MeterArea
import app.rawboy.camera.DepthSource
import app.rawboy.camera.VideoStabilizationMode
import app.rawboy.camera.debug.DebugProbe
import app.rawboy.camera.platform.CameraPlatform
import app.rawboy.camera.platform.CompensationModel
import app.rawboy.camera.platform.FlashMetering
import app.rawboy.camera.platform.PreviewColor
import app.rawboy.camera.platform.PreviewColorInput
import app.rawboy.camera.platform.RawVideoStream
import app.rawboy.color.Mat3
import app.rawboy.color.WhiteBalance
import app.rawboy.gl.RawPreviewFrames
import app.rawboy.lens.LensChoice
import app.rawboy.raw.BurstNative
import app.rawboy.raw.LongExposureNative
import app.rawboy.rawvideo.LiveRawVideoRecorder
import app.rawboy.rawvideo.RawVideoFormat
import app.rawboy.rawvideo.TorchRules
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.io.IOException
import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executor
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sqrt

/** The camera's flash for a shot. */
enum class FlashMode {
    OFF,

    /** As Google Camera does it: the light comes on, the camera focuses and meters with it, then the flash fires. */
    FOCUS_FLASH,
}

/** A captured still: the lens's capture result and, for a flash shot, the flash exposure used. */
/** A long exposure ([CameraController.longExposureDng]): [seconds] of frames, folded into one raw as [stack] says. */
class LongExposure(
    val seconds: Int,
    val stack: LongExposureStack,
    /** The viewfinder's metered key (1 = sensor clip) at the preview's exposure, to lift a dark scene towards [AutoTone.PHONE_KEY]; null = no lift. */
    val key: Float? = null,
    /** Line each frame up on the first (hand-held or braced); false on a tripod or for [LongExposureStack.TRAILS]. */
    val align: Boolean = false,
) {
    /** The old two-way choice: the mean, or for trails a per-sample maximum. */
    val lighten: Boolean get() = stack == LongExposureStack.TRAILS
}

class Still(
    val result: CaptureResult,
    /** The flash guide the still was exposed with (see [CameraController.flashExposure]); null without flash. */
    val flashGuide: Float?,
    /** The lens reported its focus distance, so [flashGuide] is per metre²; else it is the gain itself. */
    val distanceKnown: Boolean = true,
    /**
     * Frames the raw is worth after a burst merge: 1 + the share of each other frame that was merged (moving or
     * misaligned parts fall back to the reference). 1 for a single frame. Noise is about 1/sqrt of it.
     */
    val effectiveFrames: Float = 1f,
    /** Extra linear highlight headroom (EV) written into DNG BaselineExposure by a highlight-bracketed burst; 0 = native. */
    val highlightHeadroomEv: Float = 0f,
    /** AE compensation (EV) the raw was shot with ([CameraController.setExposureBias]); 0 for flash stills (AE off). */
    val compensationEv: Float = 0f,
    /** Debug note saved in the DNG's and JPEG's ImageDescription: whether frames were merged, and how many. */
    val description: String = "",
    /** The camera's own depth frame for this still, upright, if one was captured ([CameraController.setCaptureDepth]). */
    val depth: DepthMap? = null,
    /** The sensor's dual-pixel frame for this still, as streamed (sensor orientation), if one was captured. */
    val dualPixel: DualPixelFrame? = null,
)

/** A lens's learned flash exposure (see [CameraController.flashExposure]). */
class FlashGuides(
    /** Gain (s x ISO) at 1 m, learned for this lens; null: the default, scaled to the lens's aperture. */
    val byDistance: Float? = null,
    /** Gain when the lens doesn't report its focus distance (Pixel 9 Pro UW: always 0); null: as above. */
    val noDistance: Float? = null,
)

/**
 * The back camera through Camera2: a preview stream into the viewfinder's SurfaceTexture with a
 * known tone curve (so it can be linearised), and RAW_SENSOR captures written as DNG: one frame, or a burst merged
 * into one (BurstNative).
 *
 * Camera callbacks run on a private thread; the suspend functions may be called from any thread. What differs between
 * phones (the preview's colour path, black, still exposure limit, flash starting points) comes from [platform].
 */
class CameraController(context: Context, private val platform: CameraPlatform) : AutoCloseable {
    private val manager = context.getSystemService(CameraManager::class.java)
    private val thread = HandlerThread("RawBoy-camera").apply { start() }
    private val handler = Handler(thread.looper)
    private val executor = Executor { handler.post(it) }

    /** One lens and what it offers. */
    class Info(
        /** Camera to open: the logical back camera, or the lens itself. */
        val openId: String,
        /** Set when this lens is streamed as a physical camera of [openId] (a logical multi-camera). */
        val physicalId: String?,
        /** UW, W or T (as Google Camera labels them); set by [lenses]. */
        val label: String,
        /** CameraMetadata.LENS_FACING_BACK or LENS_FACING_FRONT. */
        val facing: Int,
        /** 35 mm-equivalent focal length, for ordering and labelling. */
        val equivalentFocal: Float,
        /**
         * 35 mm-equivalent focal length calibrated from `LENS_INTRINSIC_CALIBRATION` over the active array (true
         * delivered FOV after sensor crop/distortion), falling back to [equivalentFocal] when unavailable.
         */
        val calibratedFocal: Float = equivalentFocal,
        /** This lens's own characteristics (DNG colour matrices, sizes). */
        val characteristics: CameraCharacteristics,
        /** Active array of [openId], the coordinate space for focus/metering regions. */
        val regionArray: Rect,
        val rawSize: Size,
        val previewSize: Size,
        /** Clockwise rotation that makes sensor images upright on a portrait screen. */
        val sensorOrientation: Int,
        /** The preview's tone curve: 0 = sRGB (preset curve), > 0 = power, see ViewfinderRenderer.Frame.gamma. */
        val previewGamma: Float,
        private val toneMapModes: IntArray,
        private val shadingMapModes: IntArray,
        private val faceModes: IntArray,
        val activeArray: Rect,
        /** XYZ -> camera at D65 (DNG ColorMatrix), row-major; null if the camera doesn't say. */
        val xyzToCamera: DoubleArray?,
        /** White-balanced camera RGB -> linear sRGB as the raw decoder (LibRaw rgb_cam) has it, row-major; or null. */
        val cameraToSrgb: DoubleArray?,
        /** The camera (the logical one when a lens is streamed from it) has a flash unit. */
        val hasFlash: Boolean,
        /** The lens's largest RAW_SENSOR size in its maximum-resolution sensor mode (50 MP on a Pixel 9 Pro), or null. */
        val maxResSize: Size? = null,
        /** ImageFormat of the maximum-resolution raw: RAW_SENSOR, or RAW10 where that is all the lens offers (Pixel 9 Pro). */
        val maxResFormat: Int = ImageFormat.RAW_SENSOR,
        /** [rawSize] is the [maxResSize]: the raw stream and its stills use the maximum-resolution sensor mode. */
        val hiRes: Boolean = false,
        /** The lens's aperture (f-number); the flash default for a lens that hasn't learned its own scales with it. */
        val fNumber: Float,
        /** The lens's largest hardware `ImageFormat.DEPTH16` output size when `DEPTH_OUTPUT` is supported, or null. */
        val depthSize: Size? = null,
        /** The lens's dual-pixel raw depth stream ([DualPixelStream]), or null. */
        val dualPixel: DualPixelStream? = null,
        /**
         * The lens delivers RAW_SENSOR. False: a lens without RAW, listed only under
         * [app.rawboy.camera.CameraSettings.nonRawLenses]; it shoots the phone's own JPEG ([rawSize] = its largest JPEG
         * size), developed like a JPEG in Auto, with no burst, ring buffer, raw viewfinder, depth or flash.
         */
        val raw: Boolean = true,
    ) {
        /** The lens offers a hardware `ImageFormat.DEPTH16` depth sensor output. */
        val hasHardwareDepth: Boolean get() = depthSize != null

        /** The lens offers its sensor's dual-pixel data as a raw depth stream. */
        val hasDualPixel: Boolean get() = dualPixel != null

        /** Physical sensor area in mm² from `SENSOR_INFO_PHYSICAL_SIZE` (0 if unreported). */
        val sensorAreaMm2: Float get() =
            characteristics.get(CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE)?.let { it.width * it.height } ?: 0f

        /** Largest photo pixel count this lens offers (maximum-resolution mode if available, else default raw size). */
        val maxPhotoPixels: Int get() = (maxResSize ?: rawSize).let { it.width * it.height }

        /** Minimum focus distance in diopters (0 on fixed-focus lenses). */
        val minFocusDiopters: Float get() = characteristics.get(CameraCharacteristics.LENS_INFO_MINIMUM_FOCUS_DISTANCE) ?: 0f

        /** Hyperfocal distance in diopters (0 when unreported by the HAL). */
        val hyperfocalDiopters: Float get() = characteristics.get(CameraCharacteristics.LENS_INFO_HYPERFOCAL_DISTANCE) ?: 0f

        /** Whether LENS_FOCUS_DISTANCE is calibrated or approximate in diopters (false = uncalibrated units). */
        val focusCalibrated: Boolean get() =
            (characteristics.get(CameraCharacteristics.LENS_INFO_FOCUS_DISTANCE_CALIBRATION)
                ?: CameraMetadata.LENS_INFO_FOCUS_DISTANCE_CALIBRATION_UNCALIBRATED) !=
                CameraMetadata.LENS_INFO_FOCUS_DISTANCE_CALIBRATION_UNCALIBRATED

        /** The lens can focus (a fixed-focus lens reports a minimum focus distance of 0). */
        val canFocus get() = minFocusDiopters > 0f

        val isoRange: Range<Int>? get() = characteristics.get(CameraCharacteristics.SENSOR_INFO_SENSITIVITY_RANGE)
        val exposureRangeNs: Range<Long>? get() = characteristics.get(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE)

        val hasLensShadingMap get() = CameraMetadata.STATISTICS_LENS_SHADING_MAP_MODE_ON in shadingMapModes
        val hasFaceDetection get() = CameraMetadata.STATISTICS_FACE_DETECT_MODE_SIMPLE in faceModes
        val hasPresetCurve get() = CameraMetadata.TONEMAP_MODE_PRESET_CURVE in toneMapModes
        val hasGammaCurve get() = CameraMetadata.TONEMAP_MODE_GAMMA_VALUE in toneMapModes
        val hasContrastCurve get() = CameraMetadata.TONEMAP_MODE_CONTRAST_CURVE in toneMapModes

        /**
         * Fixed preview frame rate for smooth low light: [30, 30], else [24, 30]; null to leave AE's own choice.
         * AE then raises ISO rather than lengthening the preview's exposure past 1/30 s (or 1/24 s).
         */
        val previewFpsRange: Range<Int>? get() {
            val ranges = characteristics.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES).orEmpty()
            return ranges.firstOrNull { it.lower == 30 && it.upper == 30 } ?: ranges.firstOrNull { it.lower == 24 && it.upper == 30 }
        }

        /** True when this lens offers a locked 24 fps AE target range (`[24, 24]`). */
        val supports24fps: Boolean get() =
            characteristics.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES).orEmpty()
                .any { it.lower == 24 && it.upper == 24 }

        /** AE target FPS range for video mode at [targetFps] (24 or 30); falls back to [previewFpsRange]. */
        fun videoFpsRange(targetFps: Int): Range<Int>? {
            val ranges = characteristics.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES).orEmpty()
            if (targetFps == 24) {
                ranges.firstOrNull { it.lower == 24 && it.upper == 24 }?.let { return it }
            }
            return previewFpsRange
        }

        /** AE range for stills: the lowest minimum with a 30 fps maximum ([15, 30]), so AE may expose up to 1/15 s. */
        val stillFpsRange: Range<Int>? get() =
            characteristics.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES).orEmpty()
                .filter { it.upper == 30 }.minByOrNull { it.lower }

        /** True when the lens advertises 10-bit HLG10 capture (API 33+). */
        val supportsHlg10: Boolean get() {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return false
            val caps = characteristics.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES) ?: return false
            if (CameraMetadata.REQUEST_AVAILABLE_CAPABILITIES_DYNAMIC_RANGE_TEN_BIT !in caps) return false
            val profiles = characteristics.get(CameraCharacteristics.REQUEST_AVAILABLE_DYNAMIC_RANGE_PROFILES) ?: return false
            return DynamicRangeProfiles.HLG10 in profiles.supportedProfiles
        }

        /** True when the lens advertises hardware Camera2 preview stabilization (EIS synchronized on viewfinder + record, API 33+). */
        val supportsPreviewStabilization: Boolean get() {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return false
            val modes = characteristics.get(CameraCharacteristics.CONTROL_AVAILABLE_VIDEO_STABILIZATION_MODES) ?: return false
            return CameraMetadata.CONTROL_VIDEO_STABILIZATION_MODE_PREVIEW_STABILIZATION in modes
        }

        val isFront get() = facing == CameraMetadata.LENS_FACING_FRONT

        /** "2", or "0/3" for physical lens 3 streamed from logical camera 0. */
        val name get() = physicalId?.let { "$openId/$it" } ?: openId

        fun labelled(label: String) = Info(
            openId, physicalId, label, facing, equivalentFocal, calibratedFocal, characteristics, regionArray, rawSize, previewSize,
            sensorOrientation, previewGamma, toneMapModes, shadingMapModes, faceModes, activeArray, xyzToCamera,
            cameraToSrgb, hasFlash, maxResSize, maxResFormat, hiRes, fNumber, depthSize, dualPixel, raw,
        )

        /** The same lens streaming a viewfinder of [size] (a dedicated video session; the raw stays the photo mode's). */
        fun withPreview(size: Size) = Info(
            openId, physicalId, label, facing, equivalentFocal, calibratedFocal, characteristics, regionArray, rawSize, size,
            sensorOrientation, previewGamma, toneMapModes, shadingMapModes, faceModes, activeArray, xyzToCamera,
            cameraToSrgb, hasFlash, maxResSize, maxResFormat, hiRes, fNumber, depthSize, dualPixel, raw,
        )

        /**
         * The same lens for a timelapse series: one stream of single frames at the sensor's usual size, either raw or, with
         * [jpeg], the phone's finished photo (then the lens counts as one without RAW). null when it has no such size.
         */
        fun forSeries(jpeg: Boolean): Info? {
            if (!raw && !jpeg) return null
            val map = characteristics.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP) ?: return null
            fun area(s: Size) = s.width.toLong() * s.height
            val normalRaw = if (raw) map.getOutputSizes(ImageFormat.RAW_SENSOR)?.maxByOrNull(::area) else null
            val size = if (jpeg) {
                val aspect = (normalRaw ?: rawSize).let { it.width.toFloat() / it.height }
                val sizes = map.getOutputSizes(ImageFormat.JPEG)?.toList().orEmpty()
                val best = sizes.minOfOrNull { abs(it.width.toFloat() / it.height - aspect) } ?: return null
                sizes.filter { abs(it.width.toFloat() / it.height - aspect) <= best + 0.01f }.maxByOrNull(::area)
            } else {
                normalRaw
            } ?: return null
            return Info(
                openId, physicalId, label, facing, equivalentFocal, calibratedFocal, characteristics, regionArray, size, previewSize,
                sensorOrientation, previewGamma, toneMapModes, shadingMapModes, faceModes, activeArray, xyzToCamera,
                cameraToSrgb, hasFlash = false, fNumber = fNumber, raw = !jpeg,
            )
        }

        /**
         * The lens's native 1080p 16:9 (1920 x 1080) viewfinder stream at 30 fps or faster, else null. Using 16:9
         * directly in video mode avoids 33% extra ISP / linearize / mipmap / develop work compared to a 4:3 preview.
         */
        val video1080pSize: Size? get() {
            val map = characteristics.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP) ?: return null
            val size = map.getOutputSizes(SurfaceTexture::class.java)?.firstOrNull { it.width == 1920 && it.height == 1080 }
                ?: return null
            val minFrameNs = runCatching { map.getOutputMinFrameDuration(SurfaceTexture::class.java, size) }.getOrDefault(0L)
            return size.takeIf { minFrameNs <= UHD_MAX_FRAME_NS && previewFpsRange != null }
        }

        /**
         * The lens's 4K (3840 x 2160) viewfinder stream if its stream map offers one at 30 fps or faster, else null
         * (docs/video-4k30.md, check 1). A lens streamed from a logical camera has its own (physical) map here.
         */
        val uhdPreviewSize: Size? get() {
            val map = characteristics.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP) ?: return null
            val size = map.getOutputSizes(SurfaceTexture::class.java)?.firstOrNull { it.width == 3840 && it.height == 2160 }
                ?: return null
            val minFrameNs = runCatching { map.getOutputMinFrameDuration(SurfaceTexture::class.java, size) }.getOrDefault(0L)
            return size.takeIf { minFrameNs <= UHD_MAX_FRAME_NS && previewFpsRange != null }
        }

        /**
         * Share of the sensor's width / height (sensor orientation) the preview shows. 1 when the preview has the
         * raw's aspect; less when none does (Pixel 9 Pro selfie raw is 1.40:1, its previews 4:3), and the ISP
         * shows the centre crop: then the viewfinder is a little tighter than the saved photo.
         */
        val previewCropX: Float get() {
            val r = previewSize.width.toFloat() / previewSize.height / (rawSize.width.toFloat() / rawSize.height)
            return if (r < 1f) r else 1f
        }
        val previewCropY: Float get() {
            val r = previewSize.width.toFloat() / previewSize.height / (rawSize.width.toFloat() / rawSize.height)
            return if (r > 1f) 1f / r else 1f
        }

        /** Upright size of what the viewfinder shows, in raw pixels (the raw, cropped to the preview's aspect). */
        val viewfinderWidth: Int get() =
            ((if (sensorOrientation % 180 == 0) rawSize.width * previewCropX else rawSize.height * previewCropY)).toInt()
        val viewfinderHeight: Int get() =
            ((if (sensorOrientation % 180 == 0) rawSize.height * previewCropY else rawSize.width * previewCropX)).toInt()
    }

    /** Per-frame metadata of the preview. */
    class FrameState(
        val iso: Float,
        /** Digital gain the ISP adds after the raw (1 = none); the raw doesn't have it. */
        val postRawBoost: Float,
        /** As-shot white (CIE xy) the camera's AWB settled on, or null. */
        val whiteXY: DoubleArray?,
        /** Faces in upright normalised coordinates (0..1, y down, as the viewfinder shows them). */
        val faces: List<RectF>,
        /** CONTROL_AF_STATE of this frame, or null if unknown. */
        val afState: Int?,
        /** Preview exposure time in ns (0 if unknown). */
        val exposureNs: Long,
        /** TONEMAP_MODE the camera actually applied to the preview (null if not reported). */
        val tonemapMode: Int?,
        /** Linear preview RGB -> Rec.2020 with the raw's colours (the platform's [PreviewColor]), GL column-major; or null. */
        val previewColor: FloatArray?,
        /** LENS_FOCUS_DISTANCE in diopters (0 = infinity), or null if not reported. */
        val focusDiopters: Float? = null,
        /** AE compensation steps this frame was shot with (CONTROL_AE_EXPOSURE_COMPENSATION), or null if not reported. */
        val compensationSteps: Int? = null,
        /** The frame's as-shot neutral (SENSOR_NEUTRAL_COLOR_POINT) in camera RGB, or null if not reported. */
        val neutral: DoubleArray? = null,
        /** SENSOR_TIMESTAMP (ns), 0 if not reported: matches the viewfinder's SurfaceTexture timestamp ([frameAt]). */
        val timestampNs: Long = 0L,
        /** True when this frame came from a 10-bit HLG10 session (its [previewColor] takes linear Rec.2020 input). */
        val hlg10: Boolean = false,
        /**
         * The frame's SENSOR_NOISE_PROFILE averaged over the CFA channels (variance S·x + O at normalised raw level x),
         * 0 and 0 when not reported: the live noise gate ([app.rawboy.auto.analysis.LiveNoise]) reads it.
         */
        val noiseS: Float = 0f,
        val noiseO: Float = 0f,
    ) {
        /** EV of [compensationSteps] measured as reaching the raw ([CompensationTracker]), or null if unknown. */
        @Volatile
        var appliedCompensationEv: Float? = null
    }

    private val _frames = MutableStateFlow<FrameState?>(null)
    val frames = _frames.asStateFlow()

    /** The last preview result of the streaming lens (DebugProbe's shutter line). */
    @Volatile
    var lastPreviewResult: CaptureResult? = null
        private set

    private var info: Info? = null

    /**
     * Dedicated video session (1080p, 4K, or 4:3 motion data): preview stream alone (no RAW, depth or raw viewfinder),
     * `TEMPLATE_RECORD`, `CONTINUOUS_VIDEO` AF, optional 10-bit HLG10 and hardware preview stabilization. Set by [start].
     */
    @Volatile
    var videoSession = false
        private set

    /** The 4K video session (3840 x 2160 preview stream). Always implies [videoSession]. Set by [start]. */
    @Volatile
    var uhdSession = false
        private set

    /** True when the active [videoSession] configured `DynamicRangeProfiles.HLG10` (10-bit BT.2020). */
    @Volatile
    var hlg10Session = false
        private set

    /**
     * The [videoSession] streams RAW_SENSOR ([VideoCaptureEngine.RAW]): every frame goes to [rawFrames] (the viewfinder)
     * and [rawVideoRecorder]; the ISP's preview stream is attached only where 3A needs it ([RawVideoStream]). Set by [start].
     */
    @Volatile
    var rawVideoSession = false
        private set

    /**
     * In [rawVideoSession]: the share of the sensor's width and height the viewfinder shows (the take's shape), so a tap
     * lands where it was made; null = as the preview.
     */
    @Volatile
    var rawViewCrop: Pair<Float, Float>? = null

    /** While recording RAW video: gets every streamed frame (camera thread), with its levels and post-raw boost. */
    @Volatile
    var rawVideoRecorder: LiveRawVideoRecorder? = null

    /**
     * Called (camera thread, or the caller of [start]) when RAW video fails on the current lens: the session didn't
     * configure ([start] has then already opened the ISP video session instead), no frame came, or 3A stayed dead. The
     * owner remembers the lens and restarts video through the ISP; the camera keeps running until then.
     */
    @Volatile
    var onRawVideoFallback: ((RawVideoFailure) -> Unit)? = null

    /** The RAW video's repeating request carries the ISP preview stream too ([RawVideoStream]). Camera thread. */
    @Volatile
    private var rawVideoWithPreview = false

    /** Watches the RAW video stream's as-shot white ([RawVideoStream.PROBE]). Camera thread. */
    @Volatile
    private var rawVideoNeutral = NeutralWatch()

    /** RAW video frames streamed since the session's repeating request started. Camera thread. */
    private var rawVideoFrameCount = 0L

    /** The last RAW video result's AE fields, for the frame log. Camera thread. */
    private var rawVideoAe = ""

    /** Bumped by every RAW video repeating request, so a first-frame watchdog of an older one does nothing. */
    @Volatile
    private var rawVideoGeneration = 0

    /** A RAW video failure was reported for this session (reported once). Camera thread. */
    @Volatile
    private var rawVideoFailed = false

    /** Requested video frame rate (24 or 30 fps) for [videoSession]. */
    @Volatile
    private var videoFps = 30

    /** Whether [start] should request `DynamicRangeProfiles.HLG10` on the video preview output. */
    @Volatile
    private var wantHlg10 = false
    private var device: CameraDevice? = null
    private var session: CameraCaptureSession? = null
    private var previewSurface: Surface? = null
    @Volatile
    private var rawReader: ImageReader? = null
    /** Optional secondary max-resolution RAW reader configured in the same session for per-request 50 MP stills. */
    @Volatile
    private var maxResReader: ImageReader? = null
    /** True when the active session includes both default and max-res RAW readers (no restart needed for 50 MP stills). */
    @Volatile
    var supportsPerRequestMaxRes: Boolean = false
        private set
    /** Per-lens cache of whether the HAL accepts dual default + max-res RAW streams in one session. */
    private val dualRawSupportedCache = HashMap<String, Boolean>()
    /** Per-lens cache of whether a physical lens streams through its logical camera (avoids repeated IPC probes). */
    private val physicalFromLogicalCache = HashMap<String, Boolean>()

    /**
     * Settings › Save depth map: which depth stream goes with the stills where the phone allows it ([DepthSource.SENSOR]:
     * `DEPTH16`, [DepthSource.DUAL_PIXEL]: the raw dual-pixel stream); null or [DepthSource.AI] = none.
     */
    @Volatile private var depthWanted: DepthSource? = null
    @Volatile private var depthReader: ImageReader? = null
    /**
     * Lenses ([Info.name]) whose dual-pixel stream the phone refused next to the raw (Pixel 9 Pro selfie), so Settings
     * stops offering it there; learned when the stream is first asked for.
     */
    private val _dualPixelRefused = MutableStateFlow<Set<String>>(emptySet())
    val dualPixelRefused = _dualPixelRefused.asStateFlow()

    /** [inf] has a dual-pixel stream the phone hasn't refused (yet). */
    fun dualPixelUsable(inf: Info): Boolean = inf.hasDualPixel && inf.name !in _dualPixelRefused.value

    /** The cameras [depthReader]'s stream may belong to, in order to try ([DualPixelStream.cameraIds]); `[null]` = the camera opened. */
    private var depthCameras: List<String?> = listOf(null)
    private val depthLock = Any()

    /** The newest depth frame, copied out of its [Image] (stills only: the preview request doesn't feed the reader). */
    private class DepthFrame(val timestamp: Long, val format: Int, val width: Int, val height: Int, val rowStride: Int, val pixelStride: Int, val bytes: ByteArray)
    private var latestDepth: DepthFrame? = null
    private var pendingImage: CompletableDeferred<Image>? = null
    private var pendingResult: CompletableDeferred<TotalCaptureResult>? = null
    private var pendingBurst: CompletableDeferred<Unit>? = null
    @Volatile
    private var readerCloseDeferred = false
    /** Takes every raw image while a burst runs (camera thread; the image is closed after it returns). */
    private var burstSink: ((Image) -> Unit)? = null
    /** Locked focus (and metering) point, upright normalised as shown; null = continuous autofocus or [snapFocus]. */
    @Volatile
    private var focusPoint: Pair<Float, Float>? = null
    /** Street mode zone focus preset ([SnapFocus.AF] = normal continuous AF). */
    @Volatile
    private var snapFocus: SnapFocus = SnapFocus.AF
    /** Whether [focusPoint] follows a tracked subject ([trackFocus]): continuous AF there instead of a held scan. */
    @Volatile
    private var tracking = false
    /** While tracking: whether the subject is in sight, so AE meters it; while it's held (hidden), the centre box. */
    @Volatile
    private var meterFocus = true

    /** Early `openCamera` started in `Activity.onCreate` in parallel with Compose/EGL initialization. Guarded by [preopenLock]. */
    private val preopenLock = Any()
    private var preopenId: String? = null
    private var preopenDeferred: CompletableDeferred<CameraDevice>? = null

    /**
     * Side of the focus lock's AF box, as a share of the sensor's short side: [FOCUS_SIZE], or [MeterArea.SPOT_SIZE]
     * once the small box couldn't find focus (see [watchFocus]). Metering always uses the larger spot.
     */
    private val _focusSize = MutableStateFlow(FOCUS_SIZE)
    val focusSize = _focusSize.asStateFlow()

    /** Gets each preview result (the streamed lens's) after a focus lock's AF trigger ([watchFocus]); camera thread only. */
    private var focusWatch: ((CaptureResult) -> Unit)? = null

    /**
     * Raw viewfinder (prototype, [setRawViewfinder]): where streamed RAW_SENSOR frames go. Set by the view model
     * before [start] while the setting is on; null streams none.
     */
    @Volatile
    var rawFrames: RawPreviewFrames? = null

    /** The raw viewfinder is wanted ([setRawViewfinder]); it streams only on lenses that can ([rawStreams]). */
    @Volatile
    private var rawViewfinder = false

    /**
     * Experimental zero-shutter-lag burst ring buffer or lightweight Street single-frame ZSL ring buffer is active:
     * repeating request streams RAW_SENSOR frames into [rawRingHandle] so shutter press can capture immediately.
     */
    @Volatile
    private var rawRingWanted = false

    /** Desired native ring capacity (3 for Street single-frame ZSL, 8 for ZSL burst stacking). */
    @Volatile
    private var rawRingCapacity = RAW_RING_CAPACITY

    /** Native `RawRingBuffer` handle (BurstNative.ring*); camera thread only. */
    private var rawRingHandle = 0L
    private var rawRingWidth = 0
    private var rawRingHeight = 0
    private var rawRingAllocatedCapacity = 0

    /** True while a ZSL merge is running so the ring does not reallocate ~200 MB on top of BurstMerger. Camera thread. */
    private var rawRingPaused = false

    /** Uptime (ms) until which ring refilling is paused after Android memory pressure. Camera thread. */
    private var rawRingCooldownUntilMs = 0L

    /** The phone has lain still with nobody touching it ([setRawRingIdle]): the ring is emptied and takes no frames. */
    @Volatile
    private var rawRingIdle = false

    /** Streamed raw frames seen while the ring streams, for its cadence ([RING_STRIDE]). Camera thread. */
    private var rawRingFrame = 0L

    /** Recent repeating-request results keyed by SENSOR_TIMESTAMP, paired with [rawRingHandle] on shutter press. Camera thread. */
    private val rawRingResults = LinkedHashMap<Long, CaptureResult>()

    /**
     * Sensor timestamps of the repeating request's frames while it carries the raw target, so their images go to
     * [rawFrames] / [rawRingHandle] and never to a still waiting for its own ([pendingImage], [burstSink]). Camera thread only.
     */
    private val streamStamps = LinkedHashSet<Long>()

    /**
     * Raw images that came before their frame's `onCaptureStarted`, while the repeating request streams raw: neither a
     * stream frame nor a still's yet. Camera2 starts frames in order, so a later stream frame's start settles it
     * ([claimParked]); [PARKED_MS] after arriving it goes to the still path anyway. On the Pixel 9 Pro a streamed
     * frame taken for a burst's first frame failed it ("no result for the first frame"). Camera thread only.
     */
    private val parked = ArrayDeque<Image>()

    /** The repeating request carries the raw target ([repeatPreview]). Camera thread only. */
    private var streamingRaw = false

    /** The last streamed frame's levels and shading map, which the next raw image is decoded with. Camera thread. */
    private var streamLevels: StreamLevels? = null
    /** Recent stream levels keyed by `CaptureResult.SENSOR_TIMESTAMP` for per-frame RAW video pairing; camera thread. */
    private val streamLevelsByTs = LinkedHashMap<Long, StreamLevels>(24)

    private class StreamLevels(
        val black: FloatArray,
        val white: Float,
        val neutral: FloatArray,
        val shading: FloatArray?,
        val shadingCols: Int,
        val shadingRows: Int,
        /** `CONTROL_POST_RAW_SENSITIVITY_BOOST` (100 = none), for RAW video's exposure gain. */
        val boost: Int = 100,
    )

    /** The physical lens the session streams from the logical camera, or null. */
    @Volatile
    private var streamingPhysical: String? = null
    private val captureLock = Mutex()

    /** Exposure bias (EV) asked for by Camera's Brightness ([setExposureBias]); AE compensation on every request. */
    @Volatile
    private var exposureBiasEv = 0f

    /** AE compensation steps last sent in the repeating request; camera thread only. */
    private var appliedCompensationSteps: Int? = null

    /**
     * [AppliedCompensation.residual] of the last preview frame shot without AE compensation: the digital gain a still
     * needs when Brightness is 0, against which [appliedCompensationEv] tells how much compensation stayed digital.
     */
    @Volatile
    private var residualAtZero = 1f

    /** The last [RECENT_FRAMES] preview frames' states, oldest first ([frameAt]). */
    private val recentFrames = ArrayDeque<FrameState>()

    /**
     * The state of the preview frame shot at [timestampNs] (the viewfinder copy's SurfaceTexture timestamp), or null if
     * it isn't among the last few. The viewfinder's copy trails the newest result by a frame or two, and while AE moves
     * for a Brightness step a stop can lie between them: matched, the develop takes out the compensation that copy had.
     */
    fun frameAt(timestampNs: Long): FrameState? =
        if (timestampNs == 0L) null else synchronized(recentFrames) { recentFrames.lastOrNull { it.timestampNs == timestampNs } }

    /** Measures what the compensation gave each preview frame ([appliedCompensationEv]); camera thread only. */
    private val compensationTracker = CompensationTracker()

    /** AE compensation (EV) added to the user's while a [FlashMetering.CAMERA_AE] flash shot runs ([flashMetering]). */
    @Volatile
    private var flashBiasEv = 0f

    /** AE and flash modes for every request; changed only while a flash shot runs (see [torchFocus]). */
    @Volatile
    private var aeMode = CameraMetadata.CONTROL_AE_MODE_ON
    @Volatile
    private var flashMode = CameraMetadata.FLASH_MODE_OFF

    /** Gets each preview result while a flash shot waits for focus or metering ([triggerAndWait]); camera thread only. */
    private var precaptureWatch: ((TotalCaptureResult) -> Unit)? = null

    /**
     * The back lenses that can deliver RAW_SENSOR, widest first, labelled UW / W / T ([LensChoice]). A logical
     * multi-camera (Pixel: one "back camera" over the wide, ultrawide and tele) contributes its physical
     * lenses; the logical camera itself stands for the lens it starts on (W), since that path has the
     * most complete 3A, unless the platform prefers stand-alone cameras of the same focal length
     * ([app.rawboy.camera.platform.LensProfile]). Lenses are logged under RawBoyCamera for diagnosing other phones.
     * [facing]: CameraMetadata.LENS_FACING_BACK or LENS_FACING_FRONT; empty when that side has no RAW.
     * [onSkip] hears each camera ("2", or "0/3" for a physical lens) that isn't listed, and why (the device report).
     */
    fun lenses(
        facing: Int = CameraMetadata.LENS_FACING_BACK,
        preferMaxRes: Boolean = false,
        /** Also list cameras without RAW, shooting JPEG ([CameraSettings.nonRawLenses]); a RAW camera of the same focal wins. */
        nonRaw: Boolean = false,
        onSkip: ((camera: String, why: String) -> Unit)? = null,
    ): List<Info> {
        val found = ArrayList<Info>()
        val candidates = ArrayList<LensChoice.Candidate>()
        for (id in manager.cameraIdList) {
            val c = manager.getCameraCharacteristics(id)
            if (c.get(CameraCharacteristics.LENS_FACING) != facing) continue
            val region = c.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE) ?: Rect()
            val caps = c.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES) ?: IntArray(0)
            val logical = CameraMetadata.REQUEST_AVAILABLE_CAPABILITIES_LOGICAL_MULTI_CAMERA in caps
            infoFor(id, null, c, region, preferMaxRes, nonRaw, onSkip)?.let {
                found += it
                candidates += LensChoice.Candidate(it.name, physical = false, logical = logical, focal = it.equivalentFocal, raw = it.raw)
            }
            if (logical) {
                for (physical in c.physicalCameraIds) {
                    val pc = runCatching { manager.getCameraCharacteristics(physical) }.getOrNull() ?: continue
                    val lens = infoFor(id, physical, pc, region, preferMaxRes, nonRaw, onSkip) ?: continue
                    Log.d(TAG, "camera $id/$physical: ${if (lens.raw) "RAW" else "JPEG"} ${lens.rawSize}, preview ${lens.previewSize}, ${lens.equivalentFocal.toInt()} mm")
                    found += lens
                    candidates += LensChoice.Candidate(lens.name, physical = true, logical = false, focal = lens.equivalentFocal, raw = lens.raw)
                }
            }
        }
        val choice = LensChoice.choose(candidates, platform.lenses.standaloneOverLogical)
        for ((c, why) in choice.skipped) onSkip?.invoke(c.name, why)
        if (choice.lenses.isEmpty()) {
            Log.d(TAG, "lenses (facing $facing): none with RAW")
            return emptyList()
        }
        val byName = found.associateBy { it.name }
        return choice.lenses.map { byName.getValue(it.candidate.name).labelled(it.label) }.also { list ->
            Log.d(TAG, "lenses (facing $facing): " + list.joinToString { "${it.label}=${it.openId}/${it.physicalId ?: "-"} ${it.equivalentFocal.toInt()}mm ${it.rawSize}${if (it.raw) "" else " JPEG"}" })
        }
    }

    private fun infoFor(
        openId: String, physicalId: String?, c: CameraCharacteristics, regionArray: Rect, preferMaxRes: Boolean,
        nonRaw: Boolean, onSkip: ((String, String) -> Unit)?,
    ): Info? {
        val name = physicalId?.let { "$openId/$it" } ?: openId
        fun reject(why: String): Info? {
            Log.d(TAG, "camera $name: $why")
            onSkip?.invoke(name, why)
            return null
        }
        val caps = c.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES) ?: return reject("no capabilities")
        val hasRawCapability = CameraMetadata.REQUEST_AVAILABLE_CAPABILITIES_RAW in caps
        if (!hasRawCapability && !nonRaw) return reject("no RAW")
        val map = c.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP) ?: return reject("no stream map")
        val rawSize = if (hasRawCapability) {
            map.getOutputSizes(ImageFormat.RAW_SENSOR)?.maxByOrNull { it.width.toLong() * it.height }
        } else null
        // Without RAW: the phone's own JPEG at its largest size, where Settings lists such cameras ([nonRaw]).
        val jpegSize = if (rawSize == null && nonRaw) {
            map.getOutputSizes(ImageFormat.JPEG)?.maxByOrNull { it.width.toLong() * it.height }
        } else null
        val defaultRaw = rawSize ?: jpegSize
            ?: return reject(if (!hasRawCapability) "no RAW, no JPEG size" else "no RAW_SENSOR size")
        val hasRaw = rawSize != null
        val maxRes = if (hasRaw) maxResRaw(c, defaultRaw) else null
        val maxResFormat = maxRes?.second ?: ImageFormat.RAW_SENSOR
        val hiRes = preferMaxRes && maxRes != null
        val raw = if (hiRes) maxRes!!.first else defaultRaw
        // The previews belong to the default sensor mode, whose raw has the aspect the preview is matched to.
        val aspect = defaultRaw.width.toFloat() / defaultRaw.height
        // The raw's aspect if a preview has it (the viewfinder then shows the whole frame), else the closest
        // (Pixel selfie: raw 1.40:1, previews 4:3); ~1440 px is plenty.
        val candidates = map.getOutputSizes(SurfaceTexture::class.java)?.filter { it.width <= MAX_PREVIEW_WIDTH }.orEmpty()
        val bestAspect = candidates.minOfOrNull { abs(it.width.toFloat() / it.height - aspect) }
            ?: return reject("no preview sizes")
        val preview = candidates
            .filter { abs(it.width.toFloat() / it.height - aspect) <= bestAspect + 0.01f }
            .maxBy { it.width }
        val toneModes = c.get(CameraCharacteristics.TONEMAP_AVAILABLE_TONE_MAP_MODES) ?: IntArray(0)
        val gamma = when {
            CameraMetadata.TONEMAP_MODE_PRESET_CURVE in toneModes -> 0f
            CameraMetadata.TONEMAP_MODE_CONTRAST_CURVE in toneModes -> 0f // our own sRGB curve, see SRGB_CURVE
            CameraMetadata.TONEMAP_MODE_GAMMA_VALUE in toneModes -> PREVIEW_GAMMA
            else -> 0f // the default curve is close to sRGB; the raw calibration absorbs the rest
        }
        // The flash belongs to the camera the requests go to: the logical one for a physical lens.
        val opened = if (physicalId != null) runCatching { manager.getCameraCharacteristics(openId) }.getOrNull() ?: c else c
        val depthSize = if (hasRaw && CameraMetadata.REQUEST_AVAILABLE_CAPABILITIES_DEPTH_OUTPUT in caps) {
            runCatching {
                map.getOutputSizes(ImageFormat.DEPTH16)?.maxByOrNull { it.width.toLong() * it.height }
            }.getOrNull()
        } else null
        val dualPixel = if (hasRaw) DualPixelStream.find(manager, physicalId ?: openId, c) else null
        return Info(
            openId = openId,
            physicalId = physicalId,
            label = "",
            facing = c.get(CameraCharacteristics.LENS_FACING) ?: CameraMetadata.LENS_FACING_BACK,
            equivalentFocal = equivalentFocal(c),
            calibratedFocal = calibratedEquivalentFocal(c),
            characteristics = c,
            regionArray = regionArray,
            rawSize = raw,
            previewSize = preview,
            sensorOrientation = c.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90,
            previewGamma = gamma,
            toneMapModes = toneModes,
            shadingMapModes = c.get(CameraCharacteristics.STATISTICS_INFO_AVAILABLE_LENS_SHADING_MAP_MODES) ?: IntArray(0),
            faceModes = c.get(CameraCharacteristics.STATISTICS_INFO_AVAILABLE_FACE_DETECT_MODES) ?: IntArray(0),
            activeArray = c.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE) ?: Rect(0, 0, raw.width, raw.height),
            xyzToCamera = d65ColorMatrix(c),
            cameraToSrgb = rawCameraToSrgb(c),
            // A JPEG lens's flash would need the camera's flash AE, which gives third-party apps no pre-flash (see
            // flashExposure): no flash there; a selfie camera gets the screen flash instead.
            hasFlash = hasRaw && opened.get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true,
            maxResSize = maxRes?.first,
            maxResFormat = maxResFormat,
            hiRes = hiRes,
            fNumber = c.get(CameraCharacteristics.LENS_INFO_AVAILABLE_APERTURES)?.firstOrNull()?.takeIf { it > 0f } ?: platform.flash.referenceFNumber,
            depthSize = depthSize,
            dualPixel = dualPixel,
            raw = hasRaw,
        )
    }

    /**
     * Hydrates a cached [FastLensEntry] into an [Info] with 1-2 `getCameraCharacteristics` calls (no multi-camera
     * enumeration, no depth/dual-pixel probe), allowing [start] to open the lens immediately on cold launch.
     */
    fun fastInfo(entry: FastLensEntry): Info? = runCatching {
        val lensId = entry.physicalId ?: entry.openId
        val c = manager.getCameraCharacteristics(lensId)
        val opened = if (entry.physicalId != null) manager.getCameraCharacteristics(entry.openId) else c
        val region = opened.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE) ?: Rect()
        val raw = Size(entry.rawWidth, entry.rawHeight)
        Info(
            openId = entry.openId,
            physicalId = entry.physicalId,
            label = entry.label,
            facing = entry.facing,
            equivalentFocal = entry.equivalentFocal,
            calibratedFocal = calibratedEquivalentFocal(c),
            characteristics = c,
            regionArray = region,
            rawSize = raw,
            previewSize = Size(entry.previewWidth, entry.previewHeight),
            sensorOrientation = entry.sensorOrientation,
            previewGamma = entry.previewGamma,
            toneMapModes = c.get(CameraCharacteristics.TONEMAP_AVAILABLE_TONE_MAP_MODES) ?: IntArray(0),
            shadingMapModes = c.get(CameraCharacteristics.STATISTICS_INFO_AVAILABLE_LENS_SHADING_MAP_MODES) ?: IntArray(0),
            faceModes = c.get(CameraCharacteristics.STATISTICS_INFO_AVAILABLE_FACE_DETECT_MODES) ?: IntArray(0),
            activeArray = c.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE) ?: Rect(0, 0, raw.width, raw.height),
            xyzToCamera = d65ColorMatrix(c),
            cameraToSrgb = rawCameraToSrgb(c),
            hasFlash = entry.hasFlash,
            maxResSize = if (entry.maxResWidth > 0 && entry.maxResHeight > 0) Size(entry.maxResWidth, entry.maxResHeight) else null,
            maxResFormat = entry.maxResFormat,
            hiRes = entry.hiRes,
            fNumber = entry.fNumber,
            depthSize = null,
            dualPixel = null,
            raw = entry.raw,
        )
    }.onFailure { Log.w(TAG, "fastInfo failed for ${entry.openId}/${entry.physicalId}", it) }.getOrNull()

    /**
     * Starts `CameraManager.openCamera(id)` eagerly (e.g. from `CameraActivity.onCreate`) before the viewfinder's
     * SurfaceTexture exists, overlapping HAL camera power-up with Compose and EGL initialization. Requires CAMERA permission.
     */
    @SuppressLint("MissingPermission")
    fun preopen(id: String) {
        val deferred = synchronized(preopenLock) {
            if (device != null || (preopenId == id && preopenDeferred != null)) return
            cancelPreopenLocked(keepId = null)
            val d = CompletableDeferred<CameraDevice>()
            preopenId = id
            preopenDeferred = d
            d
        }
        app.rawboy.camera.StartupTrace.mark("earlyOpenStart", "id=$id")
        handler.post {
            val active = synchronized(preopenLock) { preopenDeferred === deferred }
            if (!active) return@post
            try {
                manager.openCamera(id, executor, object : CameraDevice.StateCallback() {
                    override fun onOpened(camera: CameraDevice) {
                        app.rawboy.camera.StartupTrace.mark("openCameraDone", "preopen id=$id")
                        if (!deferred.complete(camera)) camera.close()
                    }

                    override fun onDisconnected(camera: CameraDevice) {
                        camera.close()
                        val err = IOException("Camera disconnected")
                        if (!deferred.completeExceptionally(err)) failInFlight(camera, err)
                    }

                    override fun onError(camera: CameraDevice, error: Int) {
                        camera.close()
                        val err = IOException("Camera $id error $error")
                        if (!deferred.completeExceptionally(err)) failInFlight(camera, err)
                    }
                })
            } catch (e: Exception) {
                deferred.completeExceptionally(IOException("Cannot open camera $id: ${e.message}", e))
            }
        }
    }

    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    private fun cancelPreopenLocked(keepId: String?) {
        if (keepId != null && preopenId == keepId) return
        val old = preopenDeferred
        preopenId = null
        preopenDeferred = null
        if (old != null) {
            old.cancel()
            if (old.isCompleted && !old.isCancelled) {
                runCatching { old.getCompleted().close() }
            }
        }
    }

    /** Consumes a matching [preopen] device if one is in flight, otherwise calls [open]. */
    private suspend fun openOrConsumePreopen(id: String): CameraDevice {
        val matching = synchronized(preopenLock) {
            if (preopenId == id && preopenDeferred != null) {
                val d = preopenDeferred!!
                preopenId = null
                preopenDeferred = null
                d
            } else {
                cancelPreopenLocked(keepId = null)
                null
            }
        }
        if (matching != null) {
            return try {
                matching.await()
            } catch (e: CancellationException) {
                if (matching.isCompleted && !matching.isCancelled) {
                    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
                    runCatching { matching.getCompleted().close() }
                }
                throw e
            }
        }
        return open(id).also { app.rawboy.camera.StartupTrace.mark("openCameraDone", "id=$id") }
    }

    /**
     * Opens the camera and starts the preview into [surfaceTexture]. Requires the CAMERA permission.
     * [knownPhysicalFromLogical]: cached answer to whether `info.physicalId` streams from `info.openId` (skips the
     * synchronous `isSessionConfigurationSupported` IPC on startup; still falls back if session creation fails).
     * Returns whether a physical lens streamed from its logical camera (for updating [FastLensCache]).
     */
    suspend fun start(
        info: Info,
        surfaceTexture: SurfaceTexture,
        knownPhysicalFromLogical: Boolean? = null,
        uhd: Boolean = false,
        video: Boolean = false,
        hlg10: Boolean = false,
        rawVideo: Boolean = false,
    ): Boolean {
        val wantRaw = rawVideo && (video || uhd) && info.raw && !info.hiRes
        return startSession(info, surfaceTexture, knownPhysicalFromLogical, uhd, video, hlg10, rawVideo = wantRaw)
    }

    private suspend fun startSession(
        info: Info,
        surfaceTexture: SurfaceTexture,
        knownPhysicalFromLogical: Boolean?,
        uhd: Boolean,
        video: Boolean,
        hlg10: Boolean,
        rawVideo: Boolean,
    ): Boolean {
        val knownPhysical = knownPhysicalFromLogical ?: info.physicalId?.let { physicalFromLogicalCache[info.name] }
        val targetOpenId = if (info.physicalId != null && knownPhysical == false) info.physicalId else info.openId
        captureLock.withLock { stop(alreadyLocked = true, keepPreopenId = targetOpenId, keepDeviceId = targetOpenId) }
        this.info = info
        supportsPerRequestMaxRes = false
        videoSession = video || uhd
        uhdSession = uhd
        rawVideoSession = videoSession && rawVideo
        wantHlg10 = videoSession && hlg10 && !rawVideoSession
        hlg10Session = false
        rawVideoWithPreview = rawVideoSession && platform.preview.rawVideoStream == RawVideoStream.WITH_PREVIEW
        rawVideoNeutral = NeutralWatch()
        rawVideoFailed = false
        handler.post {
            compensationTracker.reset()
            streamLevelsByTs.clear()
        }
        // RAW video: the ISP preview stream only feeds 3A (where it is attached at all), so it is kept small.
        val previewSize = if (rawVideoSession) rawVideoPreviewSize(info) else info.previewSize
        surfaceTexture.setDefaultBufferSize(previewSize.width, previewSize.height)
        val preview = Surface(surfaceTexture).also { previewSurface = it }
        val reader: ImageReader? = if (rawVideoSession) newRawVideoReader(info) else if (videoSession) null else ImageReader.newInstance(
            info.rawSize.width, info.rawSize.height,
            when {
                !info.raw -> ImageFormat.JPEG
                info.hiRes -> info.maxResFormat
                else -> ImageFormat.RAW_SENSOR
            },
            // The raw viewfinder and ZSL ring copy each streamed frame out at once, but a still may hold one while
            // frames go on and up to MAX_PARKED wait to be claimed ([parked]). Size for streaming whenever the phone
            // can turn raw streaming on mid-session (e.g. Auto burst entering low light) without restarting the camera.
            if (info.hiRes) 1 else if (info.raw && (rawViewfinder || rawRingWanted || platform.preview.rawViewfinder)) 2 + MAX_PARKED else 2,
        ).also { r ->
            r.setOnImageAvailableListener({ rd ->
                val image = runCatching { rd.acquireNextImage() }.getOrNull() ?: return@setOnImageAvailableListener
                if (rd !== rawReader) {
                    image.close()
                    return@setOnImageAvailableListener
                }
                if (streamStamps.remove(image.timestamp)) {
                    // A raw viewfinder frame: copied for the GL thread and let go, never taken for a still or a burst.
                    image.use { offerRawFrame(info, it) }
                    return@setOnImageAvailableListener
                }
                if (streamingRaw) {
                    // Its frame hasn't started yet as far as the callbacks go: wait until it is clear whose it is.
                    parked.addLast(image)
                    if (parked.size > MAX_PARKED) toStill(parked.removeFirst())
                    handler.postDelayed({ if (parked.remove(image)) toStill(image) }, PARKED_MS)
                    return@setOnImageAvailableListener
                }
                toStill(image)
            }, handler)
        }
        rawReader = reader
        // Optional secondary max-res RAW reader for per-request 50 MP stills in the same session (no viewfinder
        // restart when zooming past 1.4×). Probed once per lens via isSessionConfigurationSupported; closed if refused.
        val wantDualMaxRes = !videoSession && info.raw && !info.hiRes && info.maxResSize != null &&
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && dualRawSupportedCache[info.name] != false
        val secondaryMaxRes = if (wantDualMaxRes) {
            val sz = info.maxResSize
            runCatching {
                ImageReader.newInstance(sz.width, sz.height, info.maxResFormat, 1).also { mr ->
                    mr.setOnImageAvailableListener({ rd ->
                        val image = runCatching { rd.acquireNextImage() }.getOrNull() ?: return@setOnImageAvailableListener
                        if (rd !== maxResReader) {
                            image.close()
                            return@setOnImageAvailableListener
                        }
                        toStill(image)
                    }, handler)
                }
            }.getOrNull()
        } else null
        maxResReader = secondaryMaxRes
        // The source asked for, or the next best this lens has (Settings shows which).
        val depthSource = depthWanted?.usable(info.hasHardwareDepth, dualPixelUsable(info))
        depthReader = if (info.hiRes || videoSession || !info.raw) null else when (depthSource) {
            DepthSource.SENSOR -> info.depthSize?.let { newDepthReader(it, ImageFormat.DEPTH16) }
            DepthSource.DUAL_PIXEL -> info.dualPixel?.let { dp -> runCatching { newDepthReader(dp.size, dp.format) }
                .onFailure { Log.w(TAG, "${info.label}: no dual-pixel reader", it) }.getOrNull() }
            else -> null
        }
        depthCameras = info.dualPixel?.cameraIds?.takeIf { depthSource == DepthSource.DUAL_PIXEL && depthReader != null } ?: listOf(null)

        // A physical lens of a logical camera: stream it from the logical camera if the phone allows that
        // combination; otherwise try opening the lens on its own.
        val physical = info.physicalId
        if (physical != null && knownPhysical != false) {
            val reusedDevice = device?.id == info.openId
            val camera = if (reusedDevice) device!! else openOrConsumePreopen(info.openId)
            val outputs = sessionOutputs(camera, preview, reader, physical, info)
            val supported = knownPhysical ?: runCatching {
                camera.isSessionConfigurationSupported(SessionConfiguration(SessionConfiguration.SESSION_REGULAR, outputs, executor, NO_SESSION))
            }.getOrDefault(true) // not answered: just try
            Log.d(TAG, "${info.label}: physical $physical streams from ${info.openId}: supported=$supported")
            if (supported) {
                device = camera
                try {
                    session = createSession(camera, outputs)
                    app.rawboy.camera.StartupTrace.mark("sessionConfigured", "${info.label} physical=${info.openId}/$physical")
                    DebugProbe.logTemplates(camera, info.label)
                    streamingPhysical = physical
                    physicalFromLogicalCache[info.name] = true
                    repeatPreview()
                    return true
                } catch (e: CancellationException) {
                    camera.close()
                    device = null
                    throw e
                } catch (e: Exception) {
                    Log.w(TAG, "${info.label}: physical streams failed, opening $physical directly", e)
                    runCatching { session?.close() }
                    session = null
                }
            } else {
                physicalFromLogicalCache[info.name] = false
            }
            camera.close()
            device = null
        }
        val directId = physical ?: info.openId
        val reusedDirect = device?.id == directId
        val camera = if (reusedDirect) device!! else openOrConsumePreopen(directId)
        device = camera
        session = try {
            createSession(camera, sessionOutputs(camera, preview, reader, null, info))
        } catch (e: Exception) {
            if (!reusedDirect || e is CancellationException) throw e
            // Kept device may have gone stale: reopen cleanly once.
            Log.w(TAG, "${info.label}: reused device $directId session failed, reopening", e)
            runCatching { camera.close() }
            device = null
            val fresh = openOrConsumePreopen(directId)
            device = fresh
            createSession(fresh, sessionOutputs(fresh, preview, reader, null, info))
        }
        app.rawboy.camera.StartupTrace.mark("sessionConfigured", "${info.label} id=$directId")
        DebugProbe.logTemplates(camera, info.label)
        streamingPhysical = null
        if (physical != null) physicalFromLogicalCache[info.name] = false
        repeatPreview()
        return false
    }

    @SuppressLint("MissingPermission") // the activity holds the CAMERA permission before starting
    private suspend fun open(id: String): CameraDevice = suspendCancellableCoroutine { cont ->
        try {
            manager.openCamera(id, executor, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    if (cont.isActive) cont.resume(camera) else camera.close()
                }

                override fun onDisconnected(camera: CameraDevice) {
                    camera.close()
                    val err = IOException("Camera disconnected")
                    if (cont.isActive) cont.resumeWithException(err) else failInFlight(camera, err)
                }

                override fun onError(camera: CameraDevice, error: Int) {
                    camera.close()
                    val err = IOException("Camera $id error $error")
                    if (cont.isActive) cont.resumeWithException(err) else failInFlight(camera, err)
                }
            })
        } catch (e: Exception) {
            // e.g. a hidden physical camera id that can't be opened on its own
            if (cont.isActive) cont.resumeWithException(IOException("Cannot open camera $id: ${e.message}", e))
        }
    }

    private fun outputs(
        preview: Surface,
        reader: ImageReader,
        physicalId: String?,
        hiRes: Boolean,
        depth: ImageReader? = null,
        depthCamera: String? = null,
        extraMaxRes: ImageReader? = null,
    ) =
        (listOf(
            OutputConfiguration(preview),
            // The raw stream alone uses the maximum-resolution sensor mode when [hiRes]; when paired with
            // [extraMaxRes], it stays in default mode while [extraMaxRes] takes max-res still requests.
            OutputConfiguration(reader.surface).also { o ->
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    if (hiRes) {
                        o.addSensorPixelModeUsed(CameraMetadata.SENSOR_PIXEL_MODE_MAXIMUM_RESOLUTION)
                    } else if (extraMaxRes != null) {
                        o.addSensorPixelModeUsed(CameraMetadata.SENSOR_PIXEL_MODE_DEFAULT)
                    }
                }
            },
        ) + listOfNotNull(
            extraMaxRes?.let { mr ->
                OutputConfiguration(mr.surface).also { o ->
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        o.addSensorPixelModeUsed(CameraMetadata.SENSOR_PIXEL_MODE_MAXIMUM_RESOLUTION)
                    }
                }
            },
        )).onEach { o -> physicalId?.let { o.setPhysicalCameraId(it) } } +
            // A DEPTH16 output belongs to the logical camera, whichever physical lens is streamed; a dual-pixel stream
            // to its own sensor's camera ([depthCamera], a physical one of the logical camera opened).
            listOfNotNull(depth?.let { d -> OutputConfiguration(d.surface).also { o -> depthCamera?.let { o.setPhysicalCameraId(it) } } })

    /**
     * The session's outputs: in [videoSession], the viewfinder stream alone (optionally with `VIDEO_RECORD` stream use
     * case and `DynamicRangeProfiles.HLG10` on API 33+, each checked with `isSessionConfigurationSupported`); in photo
     * mode, preview + RAW + optional depth stream.
     */
    private fun sessionOutputs(camera: CameraDevice, preview: Surface, reader: ImageReader?, physicalId: String?, inf: Info): List<OutputConfiguration> {
        if (rawVideoSession && reader != null) {
            // Both streams are configured; the repeating request targets the preview only where 3A needs it, so
            // attaching it later ([RawVideoStream.PROBE]) needs no new session.
            Log.i(TAG, "${inf.label}: RAW video session ${reader.width}x${reader.height}, ${platform.preview.rawVideoStream}")
            return listOf(OutputConfiguration(preview), OutputConfiguration(reader.surface))
                .onEach { o -> physicalId?.let { o.setPhysicalCameraId(it) } }
        }
        if (videoSession || reader == null) {
            hlg10Session = false
            fun buildVideoConfig(hlg: Boolean, videoUseCase: Boolean): List<OutputConfiguration> =
                listOf(
                    OutputConfiguration(preview).also { o ->
                        physicalId?.let { o.setPhysicalCameraId(it) }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            if (videoUseCase) o.streamUseCase = CameraMetadata.SCALER_AVAILABLE_STREAM_USE_CASES_VIDEO_RECORD.toLong()
                            if (hlg) o.dynamicRangeProfile = DynamicRangeProfiles.HLG10
                        }
                    },
                )
            fun supported(cfgs: List<OutputConfiguration>): Boolean = runCatching {
                camera.isSessionConfigurationSupported(SessionConfiguration(SessionConfiguration.SESSION_REGULAR, cfgs, executor, NO_SESSION))
            }.getOrDefault(false)

            val hasVideoUseCase = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                characteristicsOf(inf).get(CameraCharacteristics.SCALER_AVAILABLE_STREAM_USE_CASES)
                    ?.contains(CameraMetadata.SCALER_AVAILABLE_STREAM_USE_CASES_VIDEO_RECORD.toLong()) == true
            if (wantHlg10 && inf.supportsHlg10 && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                for (useCase in listOfNotNull(true.takeIf { hasVideoUseCase }, false)) {
                    val candidate = buildVideoConfig(hlg = true, videoUseCase = useCase)
                    if (supported(candidate)) {
                        hlg10Session = true
                        Log.i(TAG, "${inf.label}: video session HLG10 ${inf.previewSize.width}x${inf.previewSize.height} (videoUseCase=$useCase)")
                        return candidate
                    }
                }
                Log.i(TAG, "${inf.label}: HLG10 session refused, falling back to SDR")
            }
            if (hasVideoUseCase) {
                val candidate = buildVideoConfig(hlg = false, videoUseCase = true)
                if (supported(candidate)) {
                    Log.i(TAG, "${inf.label}: video session SDR ${inf.previewSize.width}x${inf.previewSize.height} (videoUseCase=true)")
                    return candidate
                }
            }
            Log.i(TAG, "${inf.label}: video session SDR ${inf.previewSize.width}x${inf.previewSize.height} (default useCase)")
            return buildVideoConfig(hlg = false, videoUseCase = false)
        }
        fun probeSupported(cfgs: List<OutputConfiguration>): Boolean = runCatching {
            camera.isSessionConfigurationSupported(SessionConfiguration(SessionConfiguration.SESSION_REGULAR, cfgs, executor, NO_SESSION))
        }.getOrDefault(false)

        val extraMaxRes = maxResReader?.takeIf { !inf.hiRes }
        var resolvedDepth: ImageReader? = depthReader
        var resolvedDepthCamera: String? = null
        if (resolvedDepth != null) {
            var matched = false
            for (candidate in depthCameras.map { it?.takeIf { id -> id != camera.id } }.distinct()) {
                val withDepth = outputs(preview, reader, physicalId, inf.hiRes, resolvedDepth, candidate, extraMaxRes = null)
                val ok = probeSupported(withDepth)
                Log.d(TAG, "${inf.label}: depth stream ${resolvedDepth.imageFormat.toString(16)} ${resolvedDepth.width}x${resolvedDepth.height}${candidate?.let { " on $it" } ?: ""} with raw: supported=$ok")
                if (ok) {
                    resolvedDepthCamera = candidate
                    matched = true
                    break
                }
            }
            if (!matched) {
                if (resolvedDepth.imageFormat != ImageFormat.DEPTH16) _dualPixelRefused.value = _dualPixelRefused.value + inf.name
                resolvedDepth.close()
                depthReader = null
                resolvedDepth = null
            }
        }
        if (extraMaxRes != null) {
            val withDual = outputs(preview, reader, physicalId, hiRes = false, depth = resolvedDepth, depthCamera = resolvedDepthCamera, extraMaxRes = extraMaxRes)
            val ok = dualRawSupportedCache[inf.name] ?: probeSupported(withDual).also {
                dualRawSupportedCache[inf.name] = it
                Log.i(TAG, "${inf.label}: dual default + max-res RAW session (${extraMaxRes.width}x${extraMaxRes.height}): supported=$it")
            }
            if (ok) {
                supportsPerRequestMaxRes = true
                return withDual
            }
            extraMaxRes.close()
            maxResReader = null
            supportsPerRequestMaxRes = false
        }
        return outputs(preview, reader, physicalId, inf.hiRes, depth = resolvedDepth, depthCamera = resolvedDepthCamera)
    }

    private fun newDepthReader(size: Size, format: Int): ImageReader = ImageReader.newInstance(size.width, size.height, format, 2).also { r ->
        r.setOnImageAvailableListener({ rd ->
            val image = runCatching { rd.acquireNextImage() }.getOrNull() ?: return@setOnImageAvailableListener
            if (rd !== depthReader) {
                image.close()
                return@setOnImageAvailableListener
            }
            image.use { img ->
                val plane = img.planes[0]
                val bytes = ByteArray(plane.buffer.remaining()).also { plane.buffer.get(it) }
                synchronized(depthLock) {
                    latestDepth = DepthFrame(img.timestamp, format, img.width, img.height, plane.rowStride, plane.pixelStride, bytes)
                }
            }
        }, handler)
    }

    /**
     * The depth frame the camera streamed with the still whose capture result is [result] (same sensor timestamp,
     * within 40 ms for a separate depth camera): a `DEPTH16` frame as an upright map (first), or a dual-pixel frame as
     * streamed (second, decoded later by the saver); nulls when there is no depth stream, no frame in time, or a
     * `DEPTH16` frame with too few valid samples.
     */
    private suspend fun depthFor(result: CaptureResult, exifOrientation: Int): Pair<DepthMap?, DualPixelFrame?> {
        if (depthReader == null) return null to null
        val stamp = result.get(CaptureResult.SENSOR_TIMESTAMP) ?: return null to null
        repeat(DEPTH_WAIT_MS / 20) {
            val f = synchronized(depthLock) { latestDepth }
            if (f != null && abs(f.timestamp - stamp) <= DEPTH_STAMP_SLACK_NS) {
                if (f.format != ImageFormat.DEPTH16) {
                    return null to DualPixelFrame(f.width, f.height, f.rowStride, f.bytes, exifOrientation, f.format)
                }
                return HardwareDepth.fromDepth16(
                    ByteBuffer.wrap(f.bytes), f.width, f.height, f.rowStride, f.pixelStride, exifOrientation,
                ) to null
            }
            delay(20)
        }
        Log.d(TAG, "no depth frame for the still")
        return null to null
    }

    private suspend fun createSession(camera: CameraDevice, outputs: List<OutputConfiguration>): CameraCaptureSession =
        suspendCancellableCoroutine { cont ->
            camera.createCaptureSession(
                SessionConfiguration(SessionConfiguration.SESSION_REGULAR, outputs, executor, object : CameraCaptureSession.StateCallback() {
                    override fun onConfigured(session: CameraCaptureSession) {
                        if (cont.isActive) cont.resume(session) else session.close()
                    }

                    override fun onConfigureFailed(session: CameraCaptureSession) {
                        if (cont.isActive) cont.resumeWithException(IOException("Camera session failed"))
                    }
                }),
            )
        }

    /** A request that may carry per-physical-lens settings when a physical lens is streamed. */
    private fun request(s: CameraCaptureSession, template: Int): CaptureRequest.Builder =
        streamingPhysical?.let { s.device.createCaptureRequest(template, setOf(it)) } ?: s.device.createCaptureRequest(template)

    /** The result of the lens actually streaming (its own when a physical lens is streamed). */
    private fun lensResult(total: TotalCaptureResult): CaptureResult =
        streamingPhysical?.let { total.physicalCameraResults[it] } ?: total

    /**
     * ISP video (not RAW video): ask the ISP for its HIGH_QUALITY noise reduction, where the camera lists it, while the
     * live noise gate is on (CameraViewModel, docs/high-iso-denoise.md); otherwise the template's own mode stays.
     */
    @Volatile
    private var ispNoiseReductionHq = false

    /** Turns [ispNoiseReductionHq] on or off; restarts the repeating request only when it changes in ISP video. */
    fun setIspNoiseReductionHq(on: Boolean) {
        handler.post {
            if (ispNoiseReductionHq == on) return@post
            ispNoiseReductionHq = on
            if (videoSession && !rawVideoSession) {
                Log.d(TAG, "ISP noise reduction ${if (on) "HIGH_QUALITY" else "template default"}")
                runCatching { repeatPreview() }
            }
        }
    }

    /** NOISE_REDUCTION modes [inf]'s camera offers (Camera2 `NOISE_REDUCTION_AVAILABLE_NOISE_REDUCTION_MODES`). */
    fun noiseReductionModes(inf: Info): IntArray =
        characteristicsOf(inf).get(CameraCharacteristics.NOISE_REDUCTION_AVAILABLE_NOISE_REDUCTION_MODES) ?: IntArray(0)

    /** Video mode's stabilization mode ([setVideoStabilization]), null outside video mode; photos leave OIS to the template and EIS off. */
    @Volatile
    private var stabilizeVideo: VideoStabilizationMode? = null

    /**
     * Sets video mode stabilization ([VideoStabilizationMode.OFF], [VideoStabilizationMode.OPTICAL], or
     * [VideoStabilizationMode.STANDARD] for Camera2 `PREVIEW_STABILIZATION` + OIS). Null outside video mode.
     */
    fun setVideoStabilization(mode: VideoStabilizationMode?) {
        handler.post {
            if (stabilizeVideo == mode) return@post
            stabilizeVideo = mode
            runCatching { repeatPreview() }
        }
    }

    /**
     * Video mode's torch ([setVideoTorch]): the flash LED held on (`FLASH_MODE_TORCH`) in every request of a video
     * session, ISP and RAW alike; never in photo mode, where the flash belongs to [FlashMode].
     */
    @Volatile
    private var videoTorch = false

    /** Whether [inf]'s camera has a torch (the logical camera's flash unit when a physical lens is streamed). */
    fun hasTorch(inf: Info): Boolean = TorchRules.hasTorch(
        runCatching { manager.getCameraCharacteristics(inf.openId).get(CameraCharacteristics.FLASH_INFO_AVAILABLE) }.getOrNull(),
        inf.characteristics.get(CameraCharacteristics.FLASH_INFO_AVAILABLE),
    )

    /**
     * Turns the video torch on or off. Only the repeating request changes (no new session), so it works mid-recording;
     * AE (or the ISO/shutter set by hand) sees the lit scene from the next frames on.
     */
    fun setVideoTorch(on: Boolean) {
        handler.post {
            if (videoTorch == on) return@post
            videoTorch = on
            if (videoSession) {
                Log.d(TAG, "video torch ${if (on) "on" else "off"}")
                runCatching { repeatPreview() }
            }
        }
    }

    /** Sets the target frame rate (24 or 30 fps) for [videoSession] and refreshes the repeating request. */
    fun setVideoFps(fps: Int) {
        handler.post {
            if (videoFps == fps) return@post
            videoFps = fps
            if (videoSession) runCatching { repeatPreview() }
        }
    }

    /** Video mode's motion data is on ([setMotionData]): the lens's OIS samples are asked for where it offers them. */
    @Volatile
    private var motionData = false

    /** Each preview result of the streamed lens while set (camera thread): a recording's [MotionRecording]. */
    @Volatile
    var motionListener: ((CaptureResult) -> Unit)? = null

    /**
     * Asks for the lens's OIS lens-shift samples (STATISTICS_OIS_DATA_MODE) while [on], where the lens offers them
     * (Pixel 9 Pro: the tele only), for the motion data saved with videos. Restarts the preview when it changes.
     */
    fun setMotionData(on: Boolean) {
        handler.post {
            if (motionData == on) return@post
            motionData = on
            runCatching { repeatPreview() }
        }
    }

    private fun hasOisData(inf: Info): Boolean =
        inf.characteristics.get(CameraCharacteristics.STATISTICS_INFO_AVAILABLE_OIS_DATA_MODES)
            ?.contains(CameraMetadata.STATISTICS_OIS_DATA_MODE_ON) == true

    /** Exposure and white balance lock (AE/WB lock) is on: the camera holds its exposure and white balance, separately from the focus lock. */
    @Volatile
    private var exposureLocked = false

    /** Holds ([locked]) or releases the camera's auto exposure and auto white balance; the focus lock is untouched. */
    fun setExposureLock(locked: Boolean) {
        handler.post {
            if (exposureLocked == locked) return@post
            exposureLocked = locked
            clearRawRingOnHandler()
            runCatching { repeatPreview() }
        }
    }

    private fun hasOis(inf: Info): Boolean =
        characteristicsOf(inf).get(CameraCharacteristics.LENS_INFO_AVAILABLE_OPTICAL_STABILIZATION)
            ?.contains(CameraMetadata.LENS_OPTICAL_STABILIZATION_MODE_ON) == true


    /**
     * Turns the raw viewfinder (prototype) on or off: the repeating request then also feeds the raw reader, whose frames
     * go to [rawFrames]. Takes effect at once on a lens that can stream raw ([rawStreams]); the reader's size of
     * buffers follows at the next [start] (a lens switch or reopening).
     */
    fun setRawViewfinder(on: Boolean) {
        if (rawViewfinder == on) return
        rawViewfinder = on
        handler.post {
            if (!on) streamLevels = null
            if (session != null) runCatching { repeatPreview() }
        }
    }

    /**
     * Turns the continuous RAW ring buffer on or off (capacity 8 for ZSL burst merge, 3 for lightweight Street
     * single-frame ZSL): the repeating request streams RAW_SENSOR frames into [rawRingHandle] so shutter press can
     * capture immediately. Turning it off releases native memory immediately.
     */
    fun setRawRing(on: Boolean, capacity: Int = RAW_RING_CAPACITY) {
        val cap = capacity.coerceIn(2, RAW_RING_CAPACITY)
        if (rawRingWanted == on && (!on || rawRingCapacity == cap)) return
        rawRingWanted = on
        rawRingCapacity = cap
        handler.post {
            if (!on) {
                destroyRawRingOnHandler()
            } else if (rawRingHandle != 0L && rawRingAllocatedCapacity != cap) {
                destroyRawRingOnHandler()
            }
            if (session != null) runCatching { repeatPreview() }
        }
    }

    /**
     * Sets Street mode's zone focus distance ([SnapFocus]): non-AF puts Camera2 in manual focus at the preset
     * diopter distance (0 ms focus lag); [SnapFocus.AF] returns to continuous autofocus.
     */
    fun setSnapFocus(focus: SnapFocus) {
        if (snapFocus == focus) return
        snapFocus = focus
        handler.post {
            if (focus != SnapFocus.AF) {
                focusPoint = null
                tracking = false
                focusWatch = null
                _focusSize.value = FOCUS_SIZE
            }
            clearRawRingOnHandler()
            if (session != null) runCatching { repeatPreview() }
        }
    }

    /** Drops any buffered ZSL ring frames (e.g. on memory pressure, EV/focus change, or pause), optionally pausing refilling for [cooldownMs]. */
    fun clearRawRing(cooldownMs: Long = 0L) {
        handler.post {
            if (cooldownMs > 0L) {
                rawRingCooldownUntilMs = maxOf(rawRingCooldownUntilMs, SystemClock.uptimeMillis() + cooldownMs)
            }
            clearRawRingOnHandler()
        }
    }

    private fun clearRawRingOnHandler() {
        if (rawRingHandle != 0L) BurstNative.ringClear(rawRingHandle)
        rawRingResults.clear()
    }

    /**
     * The phone lies still and nobody has touched it for a while ([idle]): the ZSL ring stops copying 25 MB frames and
     * lets its frames go (they'd be stale for the next shot); it fills again on the next movement or touch. A shot
     * taken before it has refilled falls back to a normal burst, as an empty ring always did.
     */
    fun setRawRingIdle(idle: Boolean) {
        if (rawRingIdle == idle) return
        rawRingIdle = idle
        handler.post {
            Log.d(TAG, "ZSL ring ${if (idle) "idle" else "filling"}")
            if (idle) clearRawRingOnHandler()
        }
    }

    /** Replaces the ring (another size or capacity, or none: [handle] 0), telling the raw viewfinder first. */
    private fun replaceRawRing(handle: Long) {
        rawFrames?.ring?.set(0L)
        if (rawRingHandle != 0L) BurstNative.ringDestroy(rawRingHandle) // waits for a viewfinder upload in progress
        rawRingHandle = handle
        rawFrames?.ring?.set(handle)
    }

    private fun destroyRawRingOnHandler() {
        if (rawRingHandle != 0L) {
            replaceRawRing(0L)
            rawRingWidth = 0
            rawRingHeight = 0
            rawRingAllocatedCapacity = 0
        }
        rawRingResults.clear()
        rawRingPaused = false
        rawRingCooldownUntilMs = 0L
    }

    /** Whether the ring buffer is currently allowed to accept new frames (not merging and not in a low-memory cooldown). Camera thread. */
    private fun rawRingAccepting(): Boolean =
        !rawRingPaused && !rawRingIdle && SystemClock.uptimeMillis() >= rawRingCooldownUntilMs

    /**
     * Wants a depth stream with each still: the camera's hardware depth ([DepthSource.SENSOR]) or the sensor's
     * dual-pixel data ([DepthSource.DUAL_PIXEL]); null or [DepthSource.AI] streams none. Takes effect at the next
     * [start]; a lens without that stream or a combination the phone refuses with raw simply gets no frame.
     */
    fun setCaptureDepth(source: DepthSource?) {
        depthWanted = source
    }

    /** Whether [inf] builds the live viewfinder itself from the streamed RAW_SENSOR target (not merely ZSL ring). */
    fun rawViewfinderStreams(inf: Info): Boolean = rawViewfinder && rawFrames != null && inf.raw && !inf.hiRes && !videoSession

    private fun rawRingStreams(inf: Info): Boolean = rawRingWanted && inf.raw && !inf.hiRes && !videoSession

    /**
     * Whether [inf] streams raw on the repeating request (for the raw viewfinder, the ZSL ring buffer, or both);
     * maximum-resolution raw can't share a request with the preview.
     */
    fun rawStreams(inf: Info): Boolean = rawViewfinderStreams(inf) || rawRingStreams(inf)

    /**
     * Copies one streamed raw frame to [rawRingHandle] and/or [rawFrames]; camera thread. A frame the ring took isn't
     * copied again for the raw viewfinder: it uploads the ring's copy ([RawPreviewFrames.offerShared]). The burst ring
     * takes every [RING_STRIDE]th frame (15 fps); the viewfinder copies the ones in between, so with both on a frame
     * is copied once instead of twice, and every other frame not at all into the ring.
     */
    private fun offerRawFrame(inf: Info, img: Image) {
        if (img.format != ImageFormat.RAW_SENSOR) return
        val plane = img.planes[0]
        var pushed = false
        if (rawRingStreams(inf) && rawRingAccepting()) {
            val cap = rawRingCapacity
            // Street's single-frame ring keeps every frame: it picks the one nearest the shutter.
            val stride = if (cap > STREET_RING_CAPACITY) RING_STRIDE else 1
            if (rawRingFrame++ % stride == 0L) {
                if (rawRingHandle == 0L || rawRingWidth != img.width || rawRingHeight != img.height || rawRingAllocatedCapacity != cap) {
                    replaceRawRing(BurstNative.ringCreate(cap, img.width, img.height))
                    rawRingWidth = img.width
                    rawRingHeight = img.height
                    rawRingAllocatedCapacity = cap
                    rawRingResults.clear()
                }
                pushed = BurstNative.ringPush(rawRingHandle, plane.buffer, img.width, img.height, plane.rowStride, img.timestamp)
            }
        }
        if (rawViewfinderStreams(inf)) {
            val sink = rawFrames
            val levels = streamLevels
            val cfa = inf.characteristics.get(CameraCharacteristics.SENSOR_INFO_COLOR_FILTER_ARRANGEMENT)
            val color = inf.cameraToSrgb
            if (sink != null && levels != null && cfa != null && color != null) {
                if (pushed) {
                    sink.offerShared(
                        img.width, img.height, cfa, levels.black, levels.white, levels.neutral, color,
                        platform.still.extraBlack, levels.shading, levels.shadingCols, levels.shadingRows, img.timestamp,
                    )
                } else {
                    sink.offer(
                        plane.buffer, img.width, img.height, plane.rowStride, cfa, levels.black, levels.white, levels.neutral, color,
                        platform.still.extraBlack, levels.shading, levels.shadingCols, levels.shadingRows, img.timestamp,
                    )
                }
            }
        }
    }

    /** Keeps a repeating-request result for pairing with [rawRingHandle] on shutter press; camera thread. */
    private fun keepRingResult(r: CaptureResult) {
        val stamp = r.get(CaptureResult.SENSOR_TIMESTAMP) ?: return
        rawRingResults[stamp] = r
        while (rawRingResults.size > RAW_RING_RESULT_LIMIT) {
            val oldest = rawRingResults.keys.firstOrNull() ?: break
            rawRingResults.remove(oldest)
        }
    }

    /** Keeps [r]'s levels and shading map for the next streamed raw frame ([offerRawFrame]); camera thread. */
    private fun keepStreamLevels(inf: Info, r: CaptureResult) {
        val c = inf.characteristics
        val black = r.get(CaptureResult.SENSOR_DYNAMIC_BLACK_LEVEL)?.takeIf { it.size >= 4 }
            ?: c.get(CameraCharacteristics.SENSOR_BLACK_LEVEL_PATTERN)?.let { p ->
                FloatArray(4) { i -> p.getOffsetForIndex(i % 2, i / 2).toFloat() }
            } ?: return
        val white = (r.get(CaptureResult.SENSOR_DYNAMIC_WHITE_LEVEL) ?: c.get(CameraCharacteristics.SENSOR_INFO_WHITE_LEVEL) ?: return).toFloat()
        val neutral = r.get(CaptureResult.SENSOR_NEUTRAL_COLOR_POINT)?.takeIf { it.size >= 3 }
            ?.let { n -> FloatArray(3) { n[it].toFloat() } }?.takeIf { n -> n.all { it > 0f } } ?: return
        // The map's points span the whole sensor, gains per channel R, G even, G odd, B; the greens averaged.
        val map = r.get(CaptureResult.STATISTICS_LENS_SHADING_CORRECTION_MAP)
        val shading = map?.let { m ->
            val v = FloatArray(m.gainFactorCount)
            m.copyGainFactors(v, 0)
            FloatArray(m.columnCount * m.rowCount * 4) { i ->
                val point = i / 4
                when (i % 4) {
                    0 -> v[point * 4]
                    1 -> (v[point * 4 + 1] + v[point * 4 + 2]) / 2f
                    2 -> v[point * 4 + 3]
                    else -> 1f
                }
            }
        }
        val old = streamLevels
        // The same map as last frame: keep the old array, so the renderer sees it unchanged and doesn't upload it again.
        val kept = if (shading != null && old?.shading != null && shading.contentEquals(old.shading)) old.shading else shading
        val boost = r.get(CaptureResult.CONTROL_POST_RAW_SENSITIVITY_BOOST) ?: 100
        rawVideoAe = "AE mode ${r.get(CaptureResult.CONTROL_AE_MODE)} state ${r.get(CaptureResult.CONTROL_AE_STATE)} " +
            "lock ${r.get(CaptureResult.CONTROL_AE_LOCK)} comp ${r.get(CaptureResult.CONTROL_AE_EXPOSURE_COMPENSATION)} " +
            "fps ${r.get(CaptureResult.CONTROL_AE_TARGET_FPS_RANGE)} regions ${r.get(CaptureResult.CONTROL_AE_REGIONS)?.joinToString()} " +
            "frame ${(r.get(CaptureResult.SENSOR_FRAME_DURATION) ?: 0L) / 1000} µs, scene ${r.get(CaptureResult.CONTROL_SCENE_MODE)}"
        val levels = StreamLevels(black, white, neutral, kept, map?.columnCount ?: 0, map?.rowCount ?: 0, boost)
        streamLevels = levels
        r.get(CaptureResult.SENSOR_TIMESTAMP)?.let { ts ->
            streamLevelsByTs[ts] = levels
            while (streamLevelsByTs.size > 24) {
                streamLevelsByTs.remove(streamLevelsByTs.keys.first())
            }
        }
    }

    /** Hands a raw image that isn't a stream frame to the burst or the still waiting for one; camera thread. */
    private fun toStill(image: Image) {
        burstSink?.let { sink ->
            // Copied out at once, so a burst never holds more than one of the reader's buffers.
            image.use(sink)
            return
        }
        val waiting = pendingImage
        pendingImage = null
        if (waiting == null || !waiting.complete(image)) image.close()
    }

    /**
     * A stream frame started at [timestamp]: a parked image of that frame is a stream frame; one of an earlier frame
     * belongs to a still (its start came before this one, and it wasn't a stream frame's). Camera thread.
     */
    private fun claimParked(inf: Info, timestamp: Long) {
        val iter = parked.iterator()
        while (iter.hasNext()) {
            val image = iter.next()
            when {
                image.timestamp == timestamp -> {
                    iter.remove()
                    streamStamps.remove(timestamp)
                    image.use { img -> offerRawFrame(inf, img) }
                }
                image.timestamp < timestamp -> {
                    iter.remove()
                    toStill(image)
                }
            }
        }
    }

    /** Lets go of parked images (stream stopped or camera closed): they go where a still would take them. */
    private fun releaseParked() {
        while (parked.isNotEmpty()) toStill(parked.removeFirst())
    }

    /** The RAW video's raw reader: every frame is a stream frame (no stills in video mode); camera thread. */
    private fun newRawVideoReader(inf: Info): ImageReader =
        ImageReader.newInstance(inf.rawSize.width, inf.rawSize.height, ImageFormat.RAW_SENSOR, RAW_VIDEO_IMAGES).also { r ->
            r.setOnImageAvailableListener({ rd ->
                val image = runCatching { rd.acquireNextImage() }.getOrNull() ?: return@setOnImageAvailableListener
                image.use { img -> if (rd === rawReader && rawVideoSession) offerRawVideoFrame(inf, img) }
            }, handler)
        }

    /** The ISP preview stream's size in RAW video: the largest of the raw's aspect up to 1280 px wide, else the usual one. */
    private fun rawVideoPreviewSize(inf: Info): Size {
        val sizes = characteristicsOf(inf).get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
            ?.getOutputSizes(SurfaceTexture::class.java)?.toList().orEmpty()
        return VideoCaptureEngines.smallPreviewSize(
            sizes.map { it.width to it.height }, inf.rawSize.width, inf.rawSize.height,
        )?.let { Size(it.first, it.second) } ?: inf.previewSize
    }

    /**
     * Copies one RAW video frame to the viewfinder ([rawFrames], newest only) and the recorder ([rawVideoRecorder],
     * its own queue, whose copy the viewfinder then shows), paired with its timestamp's levels (falling back to the
     * latest result); camera thread. The image is closed right after.
     */
    private fun offerRawVideoFrame(inf: Info, img: Image) {
        if (img.format != ImageFormat.RAW_SENSOR) return
        rawVideoFrameCount++
        val levels = streamLevelsByTs[img.timestamp] ?: streamLevels
        val cfa = inf.characteristics.get(CameraCharacteristics.SENSOR_INFO_COLOR_FILTER_ARRANGEMENT)
        val color = inf.cameraToSrgb
        if (rawVideoFrameCount == 1L || rawVideoFrameCount % 150 == 0L) {
            Log.d(
                TAG,
                "RAW video frame $rawVideoFrameCount ${img.width}x${img.height}: levels ${levels != null}, cfa $cfa, " +
                    "colour ${color != null}, viewfinder ${rawFrames != null} gen ${rawFrames?.generation} paused ${rawFrames?.paused} " +
                    "copied ${rawFrames?.copied} dropped ${rawFrames?.dropped}; fps $videoFps, ISO ${frames.value?.iso}, " +
                    "${(frames.value?.exposureNs ?: 0L) / 1000} µs, boost ${levels?.boost}; $rawVideoAe",
            )
        }
        if (levels == null || cfa == null || color == null) return
        val plane = img.planes[0]
        val extraBlack = platform.still.extraBlack
        val recorder = rawVideoRecorder
        val taken = recorder != null && recorder.submitFrame(
            plane.buffer, img.width, img.height, plane.rowStride, cfa, levels.black, levels.white, levels.neutral,
            color, extraBlack, levels.shading, levels.shadingCols, levels.shadingRows, img.timestamp, levels.boost,
        )
        if (taken) {
            // The viewfinder shows the recorder's copy; one of its own only while the recorder takes no frames.
            rawFrames?.let { recorder.showLast(it) }
            return
        }
        rawFrames?.offer(
            plane.buffer, img.width, img.height, plane.rowStride, cfa, levels.black, levels.white, levels.neutral, color,
            extraBlack, levels.shading, levels.shadingCols, levels.shadingRows, img.timestamp, levels.boost,
        )
    }

    /** RAW video failed on this lens: reported once per session ([onRawVideoFallback]); camera thread. */
    private fun reportRawVideoFailure(inf: Info, failure: RawVideoFailure) {
        if (rawVideoFailed || !rawVideoSession) return
        rawVideoFailed = true
        Log.w(TAG, "${inf.label}: RAW video failed: ${failure.label}")
        onRawVideoFallback?.invoke(failure)
    }

    /**
     * The RAW video's repeating request: the raw every frame (with the shading map, which the develop undoes), the ISP
     * preview only while [rawVideoWithPreview]. Watches for the first frame and for 3A giving no white.
     */
    private fun repeatRawVideo(s: CameraCaptureSession, inf: Info) {
        val reader = rawReader ?: return
        val preview = previewSurface ?: return
        val withPreview = rawVideoWithPreview
        val request = request(s, CameraDevice.TEMPLATE_RECORD).apply {
            addTarget(reader.surface)
            if (withPreview) addTarget(preview)
            if (inf.hasLensShadingMap) {
                setForLens(CaptureRequest.STATISTICS_LENS_SHADING_MAP_MODE, CameraMetadata.STATISTICS_LENS_SHADING_MAP_MODE_ON)
            }
            setCommon(inf)
        }.build()
        releaseParked()
        streamingRaw = false
        rawVideoFrameCount = 0
        val generation = ++rawVideoGeneration
        s.setRepeatingRequest(request, object : CameraCaptureSession.CaptureCallback() {
            override fun onCaptureCompleted(session: CameraCaptureSession, request: CaptureRequest, result: TotalCaptureResult) {
                val lens = lensResult(result)
                keepStreamLevels(inf, lens)
                lastPreviewResult = lens
                motionListener?.invoke(lens)
                val neutral = lens.get(CaptureResult.SENSOR_NEUTRAL_COLOR_POINT)?.let { n -> FloatArray(n.size) { n[it].toFloat() } }
                if (rawVideoNeutral.frame(neutral)) {
                    if (!rawVideoWithPreview && platform.preview.rawVideoStream == RawVideoStream.PROBE) {
                        // 3A stalled without the preview stream: attach it (the session already has it).
                        Log.i(TAG, "${inf.label}: RAW video: no as-shot white for ${VideoCaptureEngines.DEAD_3A_FRAMES} frames, adding the preview stream")
                        rawVideoWithPreview = true
                        rawVideoNeutral = NeutralWatch()
                        handler.post { if (session === this@CameraController.session) runCatching { repeatPreview() } }
                    } else {
                        reportRawVideoFailure(inf, RawVideoFailure.DEAD_3A)
                    }
                }
                val state = frameState(inf, lens, result.get(CaptureResult.CONTROL_AE_EXPOSURE_COMPENSATION))
                _frames.value = state
                if (state.timestampNs != 0L) synchronized(recentFrames) {
                    recentFrames.addLast(state)
                    while (recentFrames.size > RECENT_FRAMES) recentFrames.removeFirst()
                }
                focusWatch?.invoke(lens)
            }
        }, handler)
        handler.postDelayed({
            if (generation == rawVideoGeneration && rawVideoSession && !previewHeld && rawVideoFrameCount == 0L) {
                reportRawVideoFailure(inf, RawVideoFailure.NO_FRAMES)
            }
        }, VideoCaptureEngines.FIRST_FRAME_TIMEOUT_MS)
    }

    /**
     * While true the repeating preview stays stopped: Settings or the gallery cover the viewfinder, which isn't drawn
     * then, but the sensor, the ISP and (raw viewfinder, ZSL ring) a 25 MB RAW copy a frame kept running at 30 fps.
     * The session stays open, so the preview comes back at once. Camera thread only.
     */
    private var previewHeld = false

    /** Stops ([held]) or restarts the repeating preview; see [previewHeld]. The ZSL ring is emptied: its frames would be stale. */
    fun holdPreview(held: Boolean) {
        handler.post {
            if (previewHeld == held) return@post
            previewHeld = held
            Log.d(TAG, "preview ${if (held) "held (covered)" else "resumed"}")
            if (held) {
                session?.let { s -> runCatching { s.stopRepeating() } }
                clearRawRingOnHandler()
            } else {
                // The main thread may close the session meanwhile (the screen goes off while it rests): the next start repeats it.
                runCatching { repeatPreview() }.onFailure { Log.w(TAG, "preview not resumed", it) }
            }
        }
    }

    /** (Re)starts the repeating preview, with the focus lock if there is one. */
    private fun repeatPreview() {
        val s = session ?: return
        if (previewHeld) {
            runCatching { s.stopRepeating() }
            return
        }
        val inf = info ?: return
        if (rawVideoSession) {
            repeatRawVideo(s, inf)
            return
        }
        val viewfinderRaw = rawViewfinderStreams(inf) && rawReader != null
        val ringRaw = rawRingStreams(inf) && rawReader != null
        val raw = viewfinderRaw || ringRaw
        val template = if (videoSession) CameraDevice.TEMPLATE_RECORD else CameraDevice.TEMPLATE_PREVIEW
        val request = request(s, template).apply {
            val preview = previewSurface ?: return
            // Only drop the ISP's preview when the raw viewfinder itself is drawing from the raw stream.
            if (!viewfinderRaw || !platform.preview.rawViewfinderAlone) addTarget(preview)
            if (raw) {
                // Raw viewfinder / ZSL ring: every frame to the raw reader, with the shading map to undo / write to DNG.
                addTarget(rawReader!!.surface)
                if (inf.hasLensShadingMap) {
                    setForLens(CaptureRequest.STATISTICS_LENS_SHADING_MAP_MODE, CameraMetadata.STATISTICS_LENS_SHADING_MAP_MODE_ON)
                }
            }
            setCommon(inf)
            // Face detection runs extra ISP/NPU work every frame; skip it in video mode to reduce heat on long takes.
            if (!videoSession && inf.hasFaceDetection) {
                set(CaptureRequest.STATISTICS_FACE_DETECT_MODE, CameraMetadata.STATISTICS_FACE_DETECT_MODE_SIMPLE)
            }
        }.build()
        if (!raw) {
            // Keep streamStamps so 1-3 in-flight frames from the previous repeating request are still recognized and
            // discarded instead of falling through to toStill(); stop() clears it when the session closes.
            releaseParked()
        }
        streamingRaw = raw
        s.setRepeatingRequest(request, object : CameraCaptureSession.CaptureCallback() {
            override fun onCaptureStarted(session: CameraCaptureSession, request: CaptureRequest, timestamp: Long, frameNumber: Long) {
                if (!raw) return
                streamStamps.add(timestamp)
                // Frames whose image never came (dropped) mustn't pile up.
                while (streamStamps.size > STREAM_STAMPS) streamStamps.remove(streamStamps.first())
                if (parked.isNotEmpty()) claimParked(inf, timestamp)
            }

            override fun onCaptureCompleted(session: CameraCaptureSession, request: CaptureRequest, result: TotalCaptureResult) {
                val lens = lensResult(result)
                if (viewfinderRaw) keepStreamLevels(inf, lens)
                if (ringRaw && rawRingAccepting()) keepRingResult(lens)
                lastPreviewResult = lens
                motionListener?.invoke(lens)
                val state = frameState(inf, lens, result.get(CaptureResult.CONTROL_AE_EXPOSURE_COMPENSATION))
                if (state.compensationSteps == 0) residualAtZero = residual(state)
                state.compensationSteps?.let { steps ->
                    val aeState = result.get(CaptureResult.CONTROL_AE_STATE)
                    val settled = aeState == CaptureResult.CONTROL_AE_STATE_CONVERGED || aeState == CaptureResult.CONTROL_AE_STATE_LOCKED ||
                        aeState == CaptureResult.CONTROL_AE_STATE_FLASH_REQUIRED
                    state.appliedCompensationEv = compensationTracker.onFrame(
                        steps, steps * compensationStep(inf), aeGain(state), residual(state), settled, SystemClock.uptimeMillis(),
                    )
                }
                _frames.value = state
                if (state.timestampNs != 0L) synchronized(recentFrames) {
                    recentFrames.addLast(state)
                    while (recentFrames.size > RECENT_FRAMES) recentFrames.removeFirst()
                }
                precaptureWatch?.invoke(result)
                focusWatch?.invoke(lens)
            }
        }, handler)
    }

    /**
     * Focus lock: focuses and meters at an upright normalised point ([x], [y] as the viewfinder shows it)
     * and keeps focus there, for the preview and for captures, until [releaseFocus] (or a lens switch).
     */
    fun focusAt(x: Float, y: Float) {
        handler.post {
            val s = session ?: return@post
            focusPoint = x to y
            tracking = false
            _focusSize.value = FOCUS_SIZE
            clearRawRingOnHandler()
            val inf = info ?: return@post
            triggerFocus(s, inf)
        }
    }

    /**
     * Focus follows a subject the caller tracks, starting at ([x], [y]) (upright normalised): continuous autofocus on
     * the AF box there, which [moveFocus] moves along. A held scan (AF_MODE_AUTO) would keep the distance the subject
     * had when it was tapped. [releaseFocus] or [focusAt] ends it.
     */
    fun trackFocus(x: Float, y: Float) {
        handler.post {
            val s = session ?: return@post
            focusPoint = x to y
            tracking = true
            meterFocus = true
            focusWatch = null
            val inf = info ?: return@post
            runCatching {
                // Ends the tap's held scan, so continuous AF takes over.
                val cancel = request(s, CameraDevice.TEMPLATE_PREVIEW).apply {
                    addTarget(previewSurface ?: return@post)
                    setCommon(inf)
                    set(CaptureRequest.CONTROL_AF_TRIGGER, CameraMetadata.CONTROL_AF_TRIGGER_CANCEL)
                }.build()
                s.capture(cancel, null, handler)
                repeatPreview()
            }
        }
    }

    /**
     * Moves a tracked focus point ([trackFocus]) to ([x], [y]); the caller limits how often. [meter] false: the subject
     * isn't in sight, so AE meters the centre box meanwhile (on the last spot it brightened whatever was left there).
     */
    fun moveFocus(x: Float, y: Float, meter: Boolean = true) {
        handler.post {
            if (!tracking || session == null) return@post
            focusPoint = x to y
            meterFocus = meter
            runCatching { repeatPreview() }
        }
    }

    /**
     * Cancels any scan in progress (an earlier tap's too), then scans once at [focusPoint] with the current AF box;
     * AF_MODE_AUTO then holds it. Camera thread.
     */
    private fun triggerFocus(s: CameraCaptureSession, inf: Info) {
        focusWatch = null
        runCatching {
            val surface = previewSurface ?: return
            val cancel = request(s, CameraDevice.TEMPLATE_PREVIEW).apply {
                addTarget(surface)
                setCommon(inf)
                set(CaptureRequest.CONTROL_AF_TRIGGER, CameraMetadata.CONTROL_AF_TRIGGER_CANCEL)
            }.build()
            val trigger = request(s, CameraDevice.TEMPLATE_PREVIEW).apply {
                addTarget(surface)
                setCommon(inf)
                set(CaptureRequest.CONTROL_AF_TRIGGER, CameraMetadata.CONTROL_AF_TRIGGER_START)
            }.build()
            repeatPreview()
            s.capture(cancel, null, handler)
            s.capture(trigger, object : CameraCaptureSession.CaptureCallback() {
                override fun onCaptureCompleted(session: CameraCaptureSession, request: CaptureRequest, r: TotalCaptureResult) {
                    watchFocus(s, inf, r.frameNumber)
                }
            }, handler)
        }
    }

    /**
     * Waits for the scan the trigger in frame [after] started. If the small AF box finds no focus (too little detail
     * in it: a plain wall, a face in shade), scans once more with the metering spot's larger box before giving up.
     */
    private fun watchFocus(s: CameraCaptureSession, inf: Info, after: Long) {
        val point = focusPoint ?: return
        focusWatch = { r ->
            // Only frames after the trigger's own count; a new tap or a release ends this watch.
            if (focusPoint !== point) {
                focusWatch = null
            } else if (r.frameNumber > after) {
                when (r.get(CaptureResult.CONTROL_AF_STATE)) {
                    CaptureResult.CONTROL_AF_STATE_FOCUSED_LOCKED -> focusWatch = null
                    CaptureResult.CONTROL_AF_STATE_NOT_FOCUSED_LOCKED -> {
                        focusWatch = null
                        if (_focusSize.value < MeterArea.SPOT_SIZE) {
                            Log.d(TAG, "focus: nothing found in the small box, retrying with the spot")
                            _focusSize.value = MeterArea.SPOT_SIZE
                            triggerFocus(s, inf)
                        }
                    }
                }
            }
        }
    }

    /** Ends the focus lock: back to continuous autofocus and whole-frame metering. */
    fun releaseFocus() {
        handler.post {
            if (focusPoint == null) return@post
            focusPoint = null
            tracking = false
            focusWatch = null
            _focusSize.value = FOCUS_SIZE
            val s = session ?: return@post
            val inf = info ?: return@post
            runCatching {
                // The preview's own settings too: a bare request leaves the ISP's tone curve and exposure to the
                // template for that frame, and the viewfinder flashed bright on release.
                val cancel = request(s, CameraDevice.TEMPLATE_PREVIEW).apply {
                    addTarget(previewSurface ?: return@post)
                    setCommon(inf)
                    set(CaptureRequest.CONTROL_AF_MODE, CameraMetadata.CONTROL_AF_MODE_AUTO)
                    set(CaptureRequest.CONTROL_AF_TRIGGER, CameraMetadata.CONTROL_AF_TRIGGER_CANCEL)
                }.build()
                s.capture(cancel, null, handler)
                repeatPreview()
            }
        }
    }

    /**
     * Captures one raw frame and writes it as DNG to [out], tagged with [exifOrientation] and [location] (if any;
     * DngCreator writes no altitude, see DngGps).
     * One capture at a time. [flash] is ignored without a flash unit; [guides]: see [flashExposure], learned per lens
     * by the caller. [burstFrames] > 1 (without flash): that many frames, merged into the one raw ([burstDng]).
     * For single 16-bit RAW_SENSOR stills, the raw plane is copied out and `captureLock` is released before writing
     * the ~24 MB DNG to disk so back-to-back street shots never stall on file I/O.
     */
    suspend fun captureDng(
        exifOrientation: Int,
        out: OutputStream,
        flash: FlashMode = FlashMode.OFF,
        guides: FlashGuides = FlashGuides(),
        burstFrames: Int = 1,
        /** Prefer frames already buffered in the continuous RAW ring buffer ([zslBurstDng] or Street single-frame ZSL). */
        preferRing: Boolean = false,
        location: Location? = null,
        /** A long exposure instead of a burst ([longExposureDng]); ignored with flash or at maximum resolution. */
        longExposure: LongExposure? = null,
        /** Why the shot is a burst or not (mode, light), for the debug note; the frames actually merged are added here. */
        note: String = "",
        /**
         * The double exposure's second shot: one still laid over the held first one ([captureDoubleFirst]) as this blend says,
         * written as one DNG with the first shot's metadata and orientation ([doubleExposureDng]); ignored with flash or
         * at maximum resolution.
         */
        doubleExposure: DoubleExposureBlend? = null,
        /** Street mode fast single-frame capture (fast FPS ceiling, HAL ZSL, optional shutter floor & 3-frame ZSL ring). */
        streetMode: Boolean = false,
        /** Street mode minimum shutter speed floor ([StreetShutter.AUTO] leaves AE in charge). */
        streetShutter: StreetShutter = StreetShutter.AUTO,
        /**
         * Camera's Exposure (EV): a fresh single still or burst without flash is exposed by hand at the metered exposure
         * x 2^[exposureEv] ([ExposureProgram]); [Still.compensationEv] says how much of it reached the raw. Frames from
         * the ring buffer, flash stills and long exposures stay metered at 0 (the develop adds the EV).
         */
        exposureEv: Float = 0f,
        /**
         * ISO and shutter set by hand ([ManualExposure]): a fresh single still or burst without flash is exposed at them,
         * in place of Exposure's program. The view model leaves out the ring buffer, Street mode and long exposures then.
         */
        manual: Program? = null,
        /**
         * Experimental: include 2 underexposed (-2 EV) frames in burst merges (and right after a ZSL ring drain)
         * to recover clipped highlights into a 16-bit linear DNG with extended BaselineExposure.
         */
        highlightBracket: Boolean = false,
        /**
         * Capture this single still at maximum resolution (48/50 MP) using the session's secondary max-res RAW reader
         * when available ([supportsPerRequestMaxRes]), without restarting the viewfinder session.
         */
        useMaxRes: Boolean = false,
        /** A single still's exposure is over (its capture result has arrived): screen flash may go dark. */
        onExposed: () -> Unit = {},
        onSubmitted: () -> Unit = {},
    ): Still {
        // Deferred DNG payload written after captureLock is released (for fast shot-to-shot cadence).
        class DeferredDng(
            val inf: Info,
            val result: CaptureResult,
            val width: Int,
            val height: Int,
            val buffer: ByteBuffer,
            val description: String,
            val still: Still,
        )
        var deferred: DeferredDng? = null
        val immediate: Still? = captureLock.withLock {
            try {
                val s = session ?: throw IOException("Camera not ready")
                val inf = info ?: throw IOException("Camera not ready")
                val perRequestHiRes = useMaxRes && !inf.hiRes && maxResReader != null && supportsPerRequestMaxRes
                val shotHiRes = inf.hiRes || perRequestHiRes
                val reader = (if (perRequestHiRes) maxResReader else rawReader) ?: throw IOException("Camera not ready")
                // A lens without RAW: the phone's JPEG, one frame exposed by AE, or at Exposure != 0 by hand (jpegProgram).
                if (!inf.raw) {
                    val program = manual ?: if (flash == FlashMode.OFF || !inf.hasFlash) jpegProgram(inf, _frames.value, exposureEv) else null
                    return@withLock jpegStill(s, inf, reader, note, out, program, onExposed, onSubmitted)
                }
                val mode = if (inf.hasFlash) flash else FlashMode.OFF
                // What reached the raw, judged on the frame at the shutter (a burst's or long exposure's AE moves on meanwhile).
                // The Pixel's model keeps judging on the frame after the capture, as it was tuned.
                val shutterEv = if (platform.still.compensation == CompensationModel.AE_GAIN_IN_RAW) appliedCompensationEv(_frames.value) else null
                if (mode == FlashMode.OFF && longExposure != null && !shotHiRes) {
                    return@withLock longExposureDng(s, inf, longExposure, exifOrientation, location, note, out, shutterEv, onExposed, onSubmitted)
                }
                if (mode == FlashMode.OFF && doubleExposure != null && !shotHiRes) {
                    return@withLock doubleExposureDng(
                        s, inf, reader, doubleExposure, burstFrames, preferRing, shutterEv,
                        location, note, out, exifOrientation, exposureEv, manual, onExposed, onSubmitted,
                    )
                }
                if (mode == FlashMode.OFF && burstFrames > 1 && !shotHiRes) {
                    if (preferRing && rawRingWanted) {
                        zslBurstDng(s, inf, burstFrames, exifOrientation, location, note, out, shutterEv, highlightBracket, onSubmitted)?.let { return@withLock it }
                    }
                    val program = manual ?: programFor(inf, _frames.value, exposureEv)
                    return@withLock burstDng(s, inf, burstFrames, exifOrientation, location, note, out, shutterEv, program, highlightBracket, onSubmitted)
                }
                // Ambient exposure before any light comes on: the flash still never needs more.
                val ambient = _frames.value
                // Street mode zero-shutter-lag single frame directly from the continuous 3-frame RAW ring.
                if (streetMode && mode == FlashMode.OFF && !shotHiRes && preferRing && rawRingWanted) {
                    val grabbed = grabZslSingle(inf, streetShutter.maxExposureNs)
                    if (grabbed != null) {
                        onSubmitted()
                        onExposed()
                        val description = "RawBoy merge=zsl-single frames=1 $note".trim()
                        val still = Still(
                            grabbed.result, null, effectiveFrames = 1f,
                            compensationEv = shutterEv ?: appliedCompensationEv(ambient),
                            description = description, depth = null, dualPixel = null,
                        )
                        deferred = DeferredDng(inf, grabbed.result, grabbed.width, grabbed.height, grabbed.buffer, description, still)
                        return@withLock null
                    }
                }
                var focused = false
                // The platform says who exposes a flash still: the flash guide by hand (AE off), or the camera's flash AE.
                val cameraAe = mode != FlashMode.OFF && platform.flash.metering == FlashMetering.CAMERA_AE
                try {
                    if (mode == FlashMode.FOCUS_FLASH) focused = torchFocus(s, inf)
                    val diopters = _frames.value?.focusDiopters
                    val flashExp = if (mode == FlashMode.OFF || cameraAe) null else flashExposure(inf, ambient, diopters, guides)
                    val streetManual = if (streetMode && mode == FlashMode.OFF && ambient != null && streetShutter.maxExposureNs != null) {
                        val isoR = inf.isoRange
                        val expR = inf.exposureRangeNs
                        if (isoR != null && expR != null) {
                            StreetExposure.compute(
                                ambient.iso, ambient.exposureNs, streetShutter.maxExposureNs,
                                isoR.lower, isoR.upper, expR.lower, expR.upper,
                            )
                        } else null
                    } else null
                    val program = if (mode == FlashMode.OFF && !streetMode) manual ?: programFor(inf, ambient, exposureEv) else null
                    val manualExposure = flashExp?.first ?: streetManual ?: program?.exposure?.let { it.exposureNs to it.iso }
                    if (cameraAe) flashMetering(s, inf)
                    val why = when {
                        burstFrames <= 1 -> ""
                        shotHiRes -> " reason=max-res"
                        else -> " reason=flash"
                    }
                    val description = "RawBoy merge=off frames=1 $note$why".trim()
                    synchronized(depthLock) { latestDepth = null }
                    val captured = stillCapture(s, inf, reader, mode, manualExposure, streetMode, shotHiRes, exifOrientation, location, description, out, onExposed, onSubmitted)
                    val (depth, dualPixel) = if (shotHiRes) (null to null) else depthFor(captured.result, exifOrientation)
                    val still = Still(
                        captured.result, flashExp?.second, distanceKnown = diopters != null && diopters > 0f,
                        compensationEv = when {
                            // The flash AE has the range to put all of it (the user's and the flash's) into the raw.
                            cameraAe -> compensationEv()
                            program != null && streetManual == null -> program.capturedEv(captured.result)
                            manualExposure == null -> appliedCompensationEv(ambient)
                            else -> 0f
                        },
                        description = description,
                        depth = depth,
                        dualPixel = dualPixel,
                    )
                    if (captured.rawBuffer != null) {
                        deferred = DeferredDng(inf, captured.result, captured.width, captured.height, captured.rawBuffer, description, still)
                        null
                    } else {
                        still
                    }
                } finally {
                    if (mode != FlashMode.OFF) endFlashSequence(inf, focused)
                }
            } finally {
                if (readerCloseDeferred) {
                    readerCloseDeferred = false
                    val oldRaw = rawReader
                    rawReader = null
                    val oldMaxRes = maxResReader
                    maxResReader = null
                    closeReaderOnHandler(oldRaw)
                    closeReaderOnHandler(oldMaxRes)
                }
            }
        }
        if (immediate != null) return immediate
        val d = deferred!!
        writeDngBuffer(d.inf.characteristics, d.result, d.width, d.height, d.buffer, exifOrientation, location, d.description, out)
        return d.still
    }

    /**
     * Writes a tightly-packed 16-bit Bayer [buffer] to [out] as a DNG. When [levels] is given (highlight-extended
     * 16-bit burst), writes directly via [MaxResDngWriter.writeBuffer] so the extended Black/White levels and
     * BaselineExposure are preserved. Otherwise uses Android's [DngCreator] when the camera's metadata satisfies it,
     * falling back to [MaxResDngWriter.writeBuffer] when `DngCreator` rejects missing or incomplete HAL metadata
     * (e.g. OnePlus 11 front camera omitting `SENSOR_REFERENCE_ILLUMINANT1`).
     */
    private fun writeDngBuffer(
        characteristics: CameraCharacteristics,
        result: CaptureResult,
        width: Int,
        height: Int,
        buffer: ByteBuffer,
        exifOrientation: Int,
        location: Location?,
        description: String,
        out: OutputStream,
        levels: MaxResDngWriter.LevelsOverride? = null,
    ) {
        val startPos = buffer.position()
        if (levels != null) {
            MaxResDngWriter.writeBuffer(
                characteristics = characteristics,
                result = result,
                width = width,
                height = height,
                buffer = buffer,
                exifOrientation = exifOrientation,
                location = location,
                description = description,
                out = out,
                levels = levels,
            )
            return
        }
        val counting = CountingOutputStream(out)
        val fallbackReason: String? = if (characteristics.get(CameraCharacteristics.SENSOR_REFERENCE_ILLUMINANT1) == null) {
            "missing SENSOR_REFERENCE_ILLUMINANT1"
        } else {
            try {
                DngCreator(characteristics, result).use { dng ->
                    dng.setOrientation(exifOrientation)
                    dng.setDescription(description)
                    location?.let(dng::setLocation)
                    dng.writeByteBuffer(counting, Size(width, height), buffer, 0)
                }
                return
            } catch (e: IllegalArgumentException) {
                if (counting.bytesWritten > 0L) throw e
                e.message ?: "IllegalArgumentException"
            }
        }
        Log.w(TAG, "DngCreator unavailable ($fallbackReason); writing DNG with MaxResDngWriter")
        buffer.position(startPos)
        MaxResDngWriter.writeBuffer(
            characteristics = characteristics,
            result = result,
            width = width,
            height = height,
            buffer = buffer,
            exifOrientation = exifOrientation,
            location = location,
            description = description,
            out = out,
        )
    }

    private class CountingOutputStream(private val delegate: OutputStream) : OutputStream() {
        var bytesWritten: Long = 0L
            private set

        override fun write(b: Int) {
            delegate.write(b)
            bytesWritten++
        }

        override fun write(b: ByteArray, off: Int, len: Int) {
            delegate.write(b, off, len)
            bytesWritten += len
        }

        override fun flush() = delegate.flush()
    }

    private class ZslSingleFrame(val result: CaptureResult, val width: Int, val height: Int, val buffer: ByteBuffer)

    /**
     * Copies the newest recent paired frame out of the continuous RAW ring buffer (~2 ms, zero sensor wait) for
     * Street mode single-frame ZSL. Returns null if no recent paired frame is ready or if its exposure is slower
     * than [maxExposureNs] (so [captureDng] falls back to a fresh manual-floor still).
     */
    private suspend fun grabZslSingle(inf: Info, maxExposureNs: Long?): ZslSingleFrame? =
        suspendCancellableCoroutine { cont ->
            val posted = handler.post {
                if (!cont.isActive) return@post
                val ring = rawRingHandle
                val w = rawRingWidth
                val h = rawRingHeight
                if (ring == 0L || w < 2 || h < 2) {
                    cont.resume(null)
                    return@post
                }
                val stamps = BurstNative.ringTimestamps(ring)
                if (stamps.isEmpty()) {
                    cont.resume(null)
                    return@post
                }
                val newest = stamps.last()
                val previewTs = lastPreviewResult?.get(CaptureResult.SENSOR_TIMESTAMP)
                if (previewTs != null && (previewTs - newest) > RAW_RING_MAX_AGE_NS) {
                    Log.d(TAG, "street zsl: newest ring frame stale (${(previewTs - newest) / 1_000_000} ms old); taking fresh still")
                    cont.resume(null)
                    return@post
                }
                var chosenTs = 0L
                var result: CaptureResult? = null
                for (i in stamps.lastIndex downTo 0) {
                    val ts = stamps[i]
                    if ((newest - ts) > RAW_RING_MAX_AGE_NS) break
                    val r = rawRingResults[ts]
                    if (r != null) {
                        chosenTs = ts
                        result = r
                        break
                    }
                }
                if (chosenTs == 0L || result == null) {
                    cont.resume(null)
                    return@post
                }
                val expNs = result.get(CaptureResult.SENSOR_EXPOSURE_TIME) ?: 0L
                if (maxExposureNs != null && expNs > maxExposureNs) {
                    Log.d(TAG, "street zsl: ring frame exposure ${expNs / 1000} µs > floor ${maxExposureNs / 1000} µs; taking fresh still")
                    cont.resume(null)
                    return@post
                }
                val buf = ByteBuffer.allocateDirect(w * h * 2)
                val copied = BurstNative.ringCopyFrame(ring, chosenTs, buf)
                if (copied == 0L) {
                    cont.resume(null)
                    return@post
                }
                buf.position(0)
                Log.d(TAG, "street zsl: grabbed ${w}x${h} frame (${expNs / 1000} µs, ISO ${result.get(CaptureResult.SENSOR_SENSITIVITY)})")
                cont.resume(ZslSingleFrame(result, w, h, buf))
            }
            if (!posted) cont.resume(null)
        }

    private class CapturedStill(val result: CaptureResult, val width: Int, val height: Int, val rawBuffer: ByteBuffer?)

    private suspend fun stillCapture(
        s: CameraCaptureSession,
        inf: Info,
        reader: ImageReader,
        flash: FlashMode,
        /** Manual (exposure ns, ISO) for a flash still or Street shutter floor, or null for AE's. */
        manual: Pair<Long, Int>?,
        streetMode: Boolean,
        hiRes: Boolean,
        exifOrientation: Int,
        location: Location?,
        description: String,
        out: OutputStream,
        onExposed: () -> Unit,
        onSubmitted: () -> Unit,
    ): CapturedStill = captureOne(s, stillRequest(s, inf, reader, flash, manual, streetMode, hiRes), onSubmitted, onExposed) { captureResult, img ->
        Log.d(TAG, "still (flash $flash${if (streetMode) " street" else ""}${manual?.let { ", manual ${it.first / 1000} µs ISO ${it.second}" } ?: ""}, state ${captureResult.get(CaptureResult.FLASH_STATE)}, AE ${captureResult.get(CaptureResult.CONTROL_AE_STATE)}): ${(captureResult.get(CaptureResult.SENSOR_EXPOSURE_TIME) ?: 0L) / 1000} µs, ISO " +
            "${captureResult.get(CaptureResult.SENSOR_SENSITIVITY)}, boost ${captureResult.get(CaptureResult.CONTROL_POST_RAW_SENSITIVITY_BOOST)}, " +
            "black ${captureResult.get(CaptureResult.SENSOR_DYNAMIC_BLACK_LEVEL)?.joinToString()} " +
            "(static ${inf.characteristics.get(CameraCharacteristics.SENSOR_BLACK_LEVEL_PATTERN)}), " +
            "white ${captureResult.get(CaptureResult.SENSOR_DYNAMIC_WHITE_LEVEL)}" +
            if (hiRes && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) ", pixelMode ${captureResult.get(CaptureResult.SENSOR_PIXEL_MODE)}" else "")
        // The lens's own characteristics and result: colour matrices, shading map and sizes are per lens.
        if (hiRes || img.format == ImageFormat.RAW10) {
            MaxResDngWriter.write(inf.characteristics, captureResult, img, exifOrientation, location, description, out)
            CapturedStill(captureResult, img.width, img.height, null)
        } else {
            // Copy raw pixels out (~2-3 ms) and release the Image + captureLock before the ~200 ms DngCreator disk write.
            CapturedStill(captureResult, img.width, img.height, copyRawPlane(img))
        }
    }

    /**
     * A lens without RAW ([Info.raw] false): one JPEG still, exposed by AE, written to [out] as the camera made it. The
     * request leaves out the preview: the preview's known sRGB curve ([setCommon]) would clip the JPEG's highlights,
     * so the still gets the camera's own tone mapping, which the decoder takes back to scene light (as Auto opens a
     * phone's JPEG). The pixels stay in sensor orientation (JPEG_ORIENTATION 0): the caller writes the EXIF
     * orientation, mirrored selfies included, as for a DNG.
     */
    private suspend fun jpegStill(
        s: CameraCaptureSession,
        inf: Info,
        reader: ImageReader,
        note: String,
        out: OutputStream,
        program: Program?,
        onExposed: () -> Unit,
        onSubmitted: () -> Unit,
    ): Still {
        val request = request(s, CameraDevice.TEMPLATE_STILL_CAPTURE).apply {
            addTarget(reader.surface)
            setCommon(inf)
            inf.stillFpsRange?.let { set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, it) }
            program?.let { setManual(it.exposure.exposureNs, it.exposure.iso) }
            setForLens(CaptureRequest.TONEMAP_MODE, CameraMetadata.TONEMAP_MODE_HIGH_QUALITY)
            set(CaptureRequest.JPEG_QUALITY, JPEG_STILL_QUALITY)
            set(CaptureRequest.JPEG_ORIENTATION, 0)
        }.build()
        val description = "RawBoy source=jpeg frames=1 $note".trim()
        val result = captureOne(s, request, onSubmitted, onExposed) { captureResult, img ->
            Log.d(TAG, "JPEG still ${img.width}x${img.height}: ${(captureResult.get(CaptureResult.SENSOR_EXPOSURE_TIME) ?: 0L) / 1000} µs, " +
                "ISO ${captureResult.get(CaptureResult.SENSOR_SENSITIVITY)}, boost ${captureResult.get(CaptureResult.CONTROL_POST_RAW_SENSITIVITY_BOOST)}")
            val buffer = img.planes[0].buffer.duplicate()
            val bytes = ByteArray(buffer.remaining()).also { buffer.get(it) }
            captureResult to bytes
        }
        // Written after the image is closed; the file is small (a few MB).
        out.write(result.second)
        out.flush()
        // The develop takes out what the camera gave the JPEG ([ShotDevelop.lookedDisplaySource]) and adds the Exposure.
        val compensation = program?.capturedEv(result.first) ?: 0f
        return Still(result.first, null, effectiveFrames = 1f, compensationEv = compensation, description = description)
    }

    /** Copies a 16-bit `RAW_SENSOR` [Image] into a tightly packed direct [ByteBuffer] so [Image] can close immediately. */
    private fun copyRawPlane(img: Image): ByteBuffer {
        val w = img.width
        val h = img.height
        val plane = img.planes[0]
        val rowBytes = w * 2
        val stride = plane.rowStride
        val src = plane.buffer.duplicate()
        val dst = ByteBuffer.allocateDirect(rowBytes * h)
        if (stride == rowBytes) {
            src.position(0)
            src.limit(rowBytes * h)
            dst.put(src)
        } else {
            for (y in 0 until h) {
                src.position(y * stride)
                src.limit(y * stride + rowBytes)
                dst.put(src)
            }
        }
        dst.position(0)
        return dst
    }

    /**
     * The still request (raw + preview targets, AE as the shot uses it), shared by the shutter ([stillCapture]) and the
     * viewfinder's raw metering ([meterRaw]), so a metered frame is exposed exactly like a photo.
     */
    private fun stillRequest(
        s: CameraCaptureSession,
        inf: Info,
        reader: ImageReader,
        flash: FlashMode,
        manual: Pair<Long, Int>?,
        streetMode: Boolean = false,
        hiRes: Boolean = inf.hiRes,
    ): CaptureRequest = request(s, CameraDevice.TEMPLATE_STILL_CAPTURE).apply {
        addTarget(reader.surface)
        if (!hiRes) depthReader?.let { addTarget(it.surface) }
        // A request uses one sensor mode: the maximum-resolution still can't also feed the (default mode) preview.
        if (!hiRes) addTarget(previewSurface ?: throw IOException("Camera not ready"))
        setCommon(inf)
        if (hiRes) setMaxResolution(inf)
        if (flash == FlashMode.OFF) {
            if (manual != null) {
                // Street mode's minimum shutter floor or Exposure's program: manual exposure/ISO, a fresh frame.
                set(CaptureRequest.CONTROL_ENABLE_ZSL, false)
                setManual(manual.first, manual.second)
            } else if (streetMode) {
                // Street mode AE: keep the 30 fps preview floor (never drop to 1/15 s) and enable HAL ZSL.
                set(CaptureRequest.CONTROL_ENABLE_ZSL, true)
            } else {
                // Low light: the preview is held at 30 fps for a smooth viewfinder; let AE give the still the longer
                // exposure it used to choose (its full range down to 15 fps).
                inf.stillFpsRange?.let { set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, it) }
            }
        } else {
            // The flash freezes the subject; a longer ambient exposure would only add blur around it. And never a
            // zero-shutter-lag frame from before the flash.
            set(CaptureRequest.CONTROL_ENABLE_ZSL, false)
            // The camera's AE keeps the ambient exposure for a flash still (Pixel 9 Pro), so the raw clipped:
            // expose it ourselves (see flashExposure) and fire the flash. Without [manual] the flash AE mode in
            // force (FlashMetering.CAMERA_AE, see flashMetering) exposes it and fires the flash itself.
            if (manual != null) {
                set(CaptureRequest.CONTROL_AE_MODE, CameraMetadata.CONTROL_AE_MODE_OFF)
                setForLens(CaptureRequest.SENSOR_EXPOSURE_TIME, manual.first)
                setForLens(CaptureRequest.SENSOR_SENSITIVITY, manual.second)
                setForLens(CaptureRequest.SENSOR_FRAME_DURATION, max(manual.first, FlashExposure.FRAME_NS))
                setForLens(CaptureRequest.CONTROL_POST_RAW_SENSITIVITY_BOOST, 100)
            } else {
                set(CaptureRequest.CONTROL_AE_LOCK, false)
            }
            set(CaptureRequest.FLASH_MODE, CameraMetadata.FLASH_MODE_SINGLE)
        }
        // DngCreator writes the lens shading map as GainMap opcodes, which the decoder applies.
        if (inf.hasLensShadingMap) {
            setForLens(CaptureRequest.STATISTICS_LENS_SHADING_MAP_MODE, CameraMetadata.STATISTICS_LENS_SHADING_MAP_MODE_ON)
        }
    }.build()

    /**
     * Submits [request] (one raw image), waits for its result (the lens's own, see [lensResult]) and image, and hands
     * both to [use]; the image is closed afterwards.
     */
    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    private suspend fun <T> captureOne(
        s: CameraCaptureSession,
        request: CaptureRequest,
        onSubmitted: () -> Unit,
        /** The result has arrived (the exposure is over); on the camera thread. */
        onCompleted: () -> Unit = {},
        use: (CaptureResult, Image) -> T,
    ): T {
        val image = CompletableDeferred<Image>()
        val result = CompletableDeferred<TotalCaptureResult>()
        if (!handler.post {
            pendingImage = image
            pendingResult = result
        }) throw IOException("Camera closed")
        try {
            s.capture(request, object : CameraCaptureSession.CaptureCallback() {
                override fun onCaptureCompleted(session: CameraCaptureSession, request: CaptureRequest, r: TotalCaptureResult) {
                    if (pendingResult === result) pendingResult = null
                    result.complete(r)
                    onCompleted()
                }

                override fun onCaptureFailed(session: CameraCaptureSession, request: CaptureRequest, failure: CaptureFailure) {
                    if (pendingResult === result) pendingResult = null
                    if (pendingImage === image) pendingImage = null
                    result.completeExceptionally(IOException("Capture failed (${failure.reason})"))
                    image.completeExceptionally(IOException("Capture failed"))
                }
            }, handler)
            onSubmitted()
            val captureResult = lensResult(result.await())
            return image.await().use { img -> use(captureResult, img) }
        } catch (t: Throwable) {
            handler.post {
                if (pendingImage === image) pendingImage = null
                if (pendingResult === result) pendingResult = null
            }
            runCatching { if (image.isCompleted) image.getCompleted().close() }
            throw t
        }
    }

    /**
     * The scene key ([RawMeter]) of one raw frame of the still request, metered over [meter] (no DNG is written):
     * calibrates the viewfinder's preview gain before a lens's first photo. Null when the camera isn't ready, the lens
     * shoots maximum resolution (that request can't feed the preview, which would stall), the raw isn't a 16-bit
     * Bayer frame, or the frame doesn't arrive within [METER_TIMEOUT_MS].
     */
    suspend fun meterRaw(meter: MeterArea.Centre): Float? = captureLock.withLock {
        try {
            val s = session ?: return@withLock null
            val inf = info ?: return@withLock null
            val reader = rawReader ?: return@withLock null
            if (inf.hiRes || !inf.raw) return@withLock null
            withTimeoutOrNull(METER_TIMEOUT_MS) {
                captureOne(s, stillRequest(s, inf, reader, FlashMode.OFF, null), {}) { r, img -> rawKey(inf, r, img, meter) }
            }
        } catch (e: IOException) {
            Log.w(TAG, "raw metering failed", e)
            null
        } finally {
            if (readerCloseDeferred) {
                readerCloseDeferred = false
                val oldRaw = rawReader
                rawReader = null
                val oldMaxRes = maxResReader
                maxResReader = null
                closeReaderOnHandler(oldRaw)
                closeReaderOnHandler(oldMaxRes)
            }
        }
    }

    private fun rawKey(inf: Info, r: CaptureResult, img: Image, meter: MeterArea.Centre): Float? {
        if (img.format != ImageFormat.RAW_SENSOR) return null
        val c = inf.characteristics
        val cfa = c.get(CameraCharacteristics.SENSOR_INFO_COLOR_FILTER_ARRANGEMENT) ?: return null
        val black = r.get(CaptureResult.SENSOR_DYNAMIC_BLACK_LEVEL)?.takeIf { it.size >= 4 }
            ?: c.get(CameraCharacteristics.SENSOR_BLACK_LEVEL_PATTERN)?.let { p ->
                FloatArray(4) { i -> p.getOffsetForIndex(i % 2, i / 2).toFloat() }
            } ?: return null
        val white = (r.get(CaptureResult.SENSOR_DYNAMIC_WHITE_LEVEL) ?: c.get(CameraCharacteristics.SENSOR_INFO_WHITE_LEVEL) ?: return null).toFloat()
        val neutral = r.get(CaptureResult.SENSOR_NEUTRAL_COLOR_POINT)?.takeIf { it.size >= 3 }
            ?.let { n -> FloatArray(3) { n[it].toFloat() } } ?: return null
        val plane = img.planes[0]
        val data = plane.buffer.duplicate().order(java.nio.ByteOrder.nativeOrder()).asShortBuffer()
        val rowShorts = plane.rowStride / 2
        val step = plane.pixelStride / 2
        val started = System.nanoTime()
        val key = RawMeter.key(img.width, img.height, cfa, black, white, neutral, meter.fraction, platform.still.extraBlack) { x, y ->
            data.get(y * rowShorts + x * step).toInt() and 0xFFFF
        }
        Log.d(TAG, "raw meter: key $key in ${(System.nanoTime() - started) / 1_000_000} ms (${r.get(CaptureResult.SENSOR_EXPOSURE_TIME)?.div(1000)} µs, " +
            "ISO ${r.get(CaptureResult.SENSOR_SENSITIVITY)}, black ${black.joinToString()}, white $white)")
        return key
    }

    /**
     * Manual -2 EV exposure for highlight-recovery bracket frames over [baseNs] x [baseIso], or null if the sensor
     * cannot expose meaningfully darker than the reference (already at minimum ISO and exposure time).
     */
    private fun highlightBracketExposure(inf: Info, baseNs: Long, baseIso: Int): ExposureProgram.Exposure? {
        if (baseNs <= 0L || baseIso <= 0) return null
        val isoR = inf.isoRange ?: return null
        val expR = inf.exposureRangeNs ?: return null
        val e = ExposureProgram.compute(
            HIGHLIGHT_BRACKET_EV, baseNs, baseIso.toFloat(),
            isoR.lower, isoR.upper, expR.lower, expR.upper, platform.still.maxStillExposureNs,
        )
        val baseGain = baseNs / 1e9 * baseIso
        return if (e.gain < baseGain * 0.85) e else null
    }

    /** Builds a [MaxResDngWriter.LevelsOverride] from [BurstNative.outputLevels] when highlights were extended. */
    private fun outputLevelsOverride(handle: Long): MaxResDngWriter.LevelsOverride? {
        val levels = BurstNative.outputLevels(handle)
        if (levels.size < 6 || !(levels[5] > 0f)) return null
        return MaxResDngWriter.LevelsOverride(
            black = floatArrayOf(levels[0], levels[1], levels[2], levels[3]),
            white = kotlin.math.round(levels[4]).toInt(),
            extraBaselineEv = levels[5],
        )
    }

    /**
     * Captures [count] fast manual underexposed frames at [exposure] and feeds them directly into an open
     * [BurstNative] merger [handle] (used right after draining a ZSL ring buffer). Fails soft: any timeout or
     * camera error leaves the already-drained base frames intact for [BurstNative.finish].
     */
    private suspend fun captureHighlightBracketFrames(
        s: CameraCaptureSession,
        inf: Info,
        handle: Long,
        width: Int,
        height: Int,
        exposure: ExposureProgram.Exposure,
        count: Int,
    ): Int {
        val reader = rawReader ?: return 0
        val preview = previewSurface ?: return 0
        val req = request(s, CameraDevice.TEMPLATE_STILL_CAPTURE).apply {
            addTarget(reader.surface)
            addTarget(preview)
            setCommon(inf)
            inf.stillFpsRange?.let { set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, it) }
            set(CaptureRequest.CONTROL_ENABLE_ZSL, false)
            setManual(exposure.exposureNs, exposure.iso)
            if (inf.hasLensShadingMap) {
                setForLens(CaptureRequest.STATISTICS_LENS_SHADING_MAP_MODE, CameraMetadata.STATISTICS_LENS_SHADING_MAP_MODE_ON)
            }
        }.build()

        val indexOf = HashMap<Long, Int>(count)
        val results = HashMap<Long, CaptureResult>(count)
        var added = 0
        var failed = 0
        var closed = false
        val done = CompletableDeferred<Unit>()
        fun checkDone() {
            if (added + failed >= count && results.size + failed >= count) done.complete(Unit)
        }
        fun pair(stamp: Long) {
            if (closed) return
            val index = indexOf[stamp] ?: return
            val r = results[stamp] ?: return
            gainOf(r)?.let { BurstNative.setGain(handle, index, it) }
        }
        handler.post {
            pendingBurst = done
            burstSink = sink@{ img ->
                if (closed || done.isCompleted) return@sink
                if (img.width != width || img.height != height) return@sink
                val plane = img.planes[0]
                val index = BurstNative.addFrame(handle, plane.buffer, width, height, plane.rowStride)
                if (index >= 0) {
                    added++
                    indexOf[img.timestamp] = index
                    pair(img.timestamp)
                }
                checkDone()
            }
        }
        try {
            s.captureBurst(List(count) { req }, object : CameraCaptureSession.CaptureCallback() {
                override fun onCaptureCompleted(session: CameraCaptureSession, request: CaptureRequest, r: TotalCaptureResult) {
                    val lr = lensResult(r)
                    lr.get(CaptureResult.SENSOR_TIMESTAMP)?.let { stamp ->
                        results[stamp] = lr
                        pair(stamp)
                    }
                    checkDone()
                }

                override fun onCaptureFailed(session: CameraCaptureSession, request: CaptureRequest, failure: CaptureFailure) {
                    failed++
                    checkDone()
                }
            }, handler)
            withTimeoutOrNull(BURST_TIMEOUT_MS + count * BURST_FRAME_TIMEOUT_MS) { done.await() }
        } catch (e: CancellationException) {
            handler.post {
                burstSink = null
                if (pendingBurst === done) pendingBurst = null
                closed = true
            }
            throw e
        } catch (t: Throwable) {
            Log.w(TAG, "zsl highlight bracket capture failed", t)
        }
        val finished = CompletableDeferred<Int>()
        if (!handler.post {
            burstSink = null
            if (pendingBurst === done) pendingBurst = null
            closed = true
            finished.complete(added)
        }) finished.complete(0)
        return finished.await()
    }

    /**
     * A finished burst merge's raw buffer and metadata. [buffer] is backed by the native [BurstNative] merger and is
     * valid only while the `use` block passed to [captureZslBurst] or [captureBurstRaw] runs.
     */
    private class BurstMerged(
        val width: Int,
        val height: Int,
        val buffer: ByteBuffer,
        val reference: CaptureResult,
        val effectiveFrames: Float,
        val mergedCount: Int,
        val levels: MaxResDngWriter.LevelsOverride?,
        val compensationEv: Float,
    )

    /**
     * Zero-shutter-lag burst merge from the continuous RAW ring buffer ([rawRingHandle]): drains up to [frames]
     * buffered frames (newest paired frame = reference) into [BurstNative] with zero copy, pauses ring refilling
     * while the merge runs so peak native RAM stays flat, and writes the merged DNG. When [highlightBracket] is on,
     * reserves 2 slots for fast post-shutter -2 EV frames fed into the same merger before finishing. Returns null if
     * fewer than [RAW_RING_MIN_FRAMES] recent paired frames are ready so [captureDng] can fall back to [burstDng].
     */
    private suspend fun zslBurstDng(
        s: CameraCaptureSession,
        inf: Info,
        frames: Int,
        exifOrientation: Int,
        location: Location?,
        note: String,
        out: OutputStream,
        shutterEv: Float?,
        highlightBracket: Boolean,
        onSubmitted: () -> Unit,
    ): Still? = captureZslBurst(s, inf, frames, shutterEv, highlightBracket, onSubmitted) { m ->
        val hlTag = m.levels?.let { " hl=+${"%.2f".format(java.util.Locale.ROOT, it.extraBaselineEv)}EV" } ?: ""
        val description = "RawBoy merge=zsl frames=${m.mergedCount}/$frames effective=${"%.2f".format(java.util.Locale.ROOT, m.effectiveFrames)}$hlTag $note".trim()
        writeDngBuffer(inf.characteristics, m.reference, m.width, m.height, m.buffer, exifOrientation, location, description, out, m.levels)
        Still(
            m.reference, null, effectiveFrames = m.effectiveFrames,
            highlightHeadroomEv = m.levels?.extraBaselineEv ?: 0f,
            compensationEv = m.compensationEv,
            description = description, depth = null, dualPixel = null,
        )
    }

    /**
     * Drains up to [frames] buffered frames from the continuous RAW ring buffer into [BurstNative], merges them,
     * and hands the [BurstMerged] result to [use] before destroying the native merger and unpausing the ring.
     * Returns null if fewer than [RAW_RING_MIN_FRAMES] recent paired frames are ready.
     */
    private suspend fun <T> captureZslBurst(
        s: CameraCaptureSession,
        inf: Info,
        frames: Int,
        shutterEv: Float?,
        highlightBracket: Boolean,
        onSubmitted: () -> Unit,
        use: suspend (BurstMerged) -> T,
    ): T? {
        val c = inf.characteristics
        val white = (c.get(CameraCharacteristics.SENSOR_INFO_WHITE_LEVEL) ?: 1023).toFloat()
        val staticBlack = c.get(CameraCharacteristics.SENSOR_BLACK_LEVEL_PATTERN)
        val started = System.nanoTime()
        _burstProgress.value = 0f
        val ringLimit = if (highlightBracket) (frames - HIGHLIGHT_BRACKET_FRAMES).coerceAtLeast(RAW_RING_MIN_FRAMES) else frames

        data class Drained(val handle: Long, val width: Int, val height: Int, val reference: CaptureResult, val count: Int)
        val d: Drained? = try {
            suspendCancellableCoroutine { cont ->
                val posted = handler.post {
                    if (!cont.isActive) return@post
                    val ring = rawRingHandle
                    if (ring == 0L || rawRingWidth < 2 || rawRingHeight < 2) {
                        cont.resume(null)
                        return@post
                    }
                    val stamps = BurstNative.ringTimestamps(ring)
                    if (stamps.isEmpty()) {
                        cont.resume(null)
                        return@post
                    }
                    val newest = stamps.last()
                    val previewTs = lastPreviewResult?.get(CaptureResult.SENSOR_TIMESTAMP)
                    if (previewTs != null && (previewTs - newest) > RAW_RING_MAX_AGE_NS) {
                        Log.d(TAG, "zsl ring: newest frame stale (${(previewTs - newest) / 1_000_000} ms old); falling back to burst")
                        cont.resume(null)
                        return@post
                    }
                    // Keep frames that have a paired CaptureResult and are recent relative to the newest buffered frame.
                    val paired = stamps.filter { ts ->
                        rawRingResults.containsKey(ts) && (newest - ts) <= RAW_RING_MAX_AGE_NS
                    }
                    if (paired.size < RAW_RING_MIN_FRAMES) {
                        Log.d(TAG, "zsl ring: only ${paired.size}/${stamps.size} paired frames ready; falling back to burst")
                        cont.resume(null)
                        return@post
                    }
                    // Newest frame first (index 0 = reference at shutter press), then preceding frames newest-to-oldest.
                    val ordered = paired.takeLast(ringLimit).reversed().toLongArray()
                    val black = FloatArray(4) { i -> staticBlack?.getOffsetForIndex(i % 2, i / 2)?.toFloat() ?: 64f }
                    val h = BurstNative.create(rawRingWidth, rawRingHeight, black, white, extendHighlights = highlightBracket)
                    rawRingPaused = true
                    val moved = BurstNative.ringDrainTo(ring, h, ordered)
                    val reference = moved.firstOrNull()?.let { rawRingResults[it] }
                    if (moved.size < RAW_RING_MIN_FRAMES || reference == null) {
                        BurstNative.destroy(h)
                        rawRingPaused = false
                        cont.resume(null)
                        return@post
                    }
                    val noise = noiseModel(reference)
                    setBurstColor(h, c, reference)
                    BurstNative.setLevels(
                        h, reference.get(CaptureResult.SENSOR_DYNAMIC_BLACK_LEVEL)?.takeIf { it.size == 4 },
                        noise.first, noise.second,
                    )
                    for (i in moved.indices) {
                        rawRingResults[moved[i]]?.let { r -> gainOf(r)?.let { g -> BurstNative.setGain(h, i, g) } }
                    }
                    rawRingResults.clear()
                    val result = Drained(h, rawRingWidth, rawRingHeight, reference, moved.size)
                    cont.resume(result) { _, _, _ ->
                        // Caller was cancelled before resuming with result: release native merger and unpause ring.
                        BurstNative.destroy(result.handle)
                        handler.post { rawRingPaused = false }
                    }
                }
                if (!posted) cont.resume(null)
            }
        } catch (t: Throwable) {
            _burstProgress.value = null
            throw t
        }
        if (d == null) {
            _burstProgress.value = null
            return null
        }
        try {
            onSubmitted()
            _burstStatus.value = BurstStatus(d.count, frames, merging = !highlightBracket)
            var bracketAdded = 0
            if (highlightBracket) {
                val refNs = d.reference.get(CaptureResult.SENSOR_EXPOSURE_TIME) ?: 0L
                val refIso = d.reference.get(CaptureResult.SENSOR_SENSITIVITY) ?: 0
                val bracketExp = highlightBracketExposure(inf, refNs, refIso)
                if (bracketExp != null) {
                    bracketAdded = captureHighlightBracketFrames(
                        s, inf, d.handle, d.width, d.height, bracketExp, HIGHLIGHT_BRACKET_FRAMES,
                    )
                }
            }
            _burstStatus.value = BurstStatus(d.count + bracketAdded, frames, merging = true)
            // The native merge reports nothing while it runs: ease towards the end over the time it usually takes.
            val merged = coroutineScope {
                val easing = launch(Dispatchers.Default) {
                    val t0 = System.nanoTime()
                    while (true) {
                        val t = (System.nanoTime() - t0) / 1e9f
                        _burstProgress.value = BURST_PROGRESS_FRAMES * (1f - kotlin.math.exp(-t / ZSL_MERGE_EASE_S))
                        delay(50)
                    }
                }
                try {
                    withContext(Dispatchers.Default) { BurstNative.finish(d.handle, d.width, d.height) }
                } finally {
                    easing.cancel()
                }
            }
            _burstProgress.value = 0.97f
            val levels = outputLevelsOverride(d.handle)
            val weights = BurstNative.frameWeights(d.handle)
            val hlTag = levels?.let { " hl=+${"%.2f".format(java.util.Locale.ROOT, it.extraBaselineEv)}EV" } ?: ""
            Log.d(
                TAG,
                "zsl burst: ${weights.size + 1} of $frames frames (ring had ${d.count}, bracket $bracketAdded)$hlTag, " +
                    "${(System.nanoTime() - started) / 1_000_000} ms from shutter to merged, " +
                    "frame weights ${weights.joinToString(" ") { "%.2f".format(it) }}, " +
                    "noise ${noiseModel(d.reference).let { "${it.first} ${it.second}" }}",
            )
            val effective = 1f + weights.sum()
            return use(
                BurstMerged(
                    width = d.width,
                    height = d.height,
                    buffer = merged,
                    reference = d.reference,
                    effectiveFrames = effective,
                    mergedCount = weights.size + 1,
                    levels = levels,
                    compensationEv = shutterEv ?: appliedCompensationEv(_frames.value),
                ),
            )
        } finally {
            _burstProgress.value = null
            _burstStatus.value = null
            BurstNative.destroy(d.handle)
            handler.post { rawRingPaused = false }
        }
    }

    /**
     * A burst of [frames] raws of the still request, aligned and merged into one (BurstNative: HDR+-style, the first
     * frame is the reference) and written as DNG with the reference's metadata. Each frame is copied into native
     * memory as it arrives and merged there while the burst goes on, then freed. When [highlightBracket] is on, the
     * last 2 frames are exposed at -2 EV to recover clipped highlights into a 16-bit linear DNG. Frames that fail or
     * don't arrive in time are left out.
     */
    private suspend fun burstDng(
        s: CameraCaptureSession,
        inf: Info,
        frames: Int,
        exifOrientation: Int,
        location: Location?,
        note: String,
        out: OutputStream,
        /** [appliedCompensationEv] at the shutter, or null to judge on the frame after the burst. */
        shutterEv: Float?,
        /** Exposure's manual exposure for every frame, or null for AE. */
        program: Program?,
        highlightBracket: Boolean,
        onSubmitted: () -> Unit,
    ): Still = captureBurstRaw(s, inf, frames, shutterEv, program, highlightBracket, captureDepth = true, onSubmitted) { m ->
        val hlTag = m.levels?.let { " hl=+${"%.2f".format(java.util.Locale.ROOT, it.extraBaselineEv)}EV" } ?: ""
        val description = "RawBoy merge=on frames=${m.mergedCount}/$frames effective=${"%.2f".format(java.util.Locale.ROOT, m.effectiveFrames)}$hlTag $note".trim()
        writeDngBuffer(inf.characteristics, m.reference, m.width, m.height, m.buffer, exifOrientation, location, description, out, m.levels)
        val (depth, dualPixel) = depthFor(m.reference, exifOrientation)
        Still(
            m.reference, null, effectiveFrames = m.effectiveFrames,
            highlightHeadroomEv = m.levels?.extraBaselineEv ?: 0f,
            compensationEv = m.compensationEv,
            description = description, depth = depth, dualPixel = dualPixel,
        )
    }

    /**
     * Captures and merges [frames] raws into [BurstNative] and hands the [BurstMerged] result to [use] before
     * destroying the native merger. When [captureDepth] is true, the first frame also feeds the depth stream.
     */
    private suspend fun <T> captureBurstRaw(
        s: CameraCaptureSession,
        inf: Info,
        frames: Int,
        /** [appliedCompensationEv] at the shutter, or null to judge on the frame after the burst. */
        shutterEv: Float?,
        /** Exposure's manual exposure for every frame, or null for AE. */
        program: Program?,
        highlightBracket: Boolean,
        captureDepth: Boolean,
        onSubmitted: () -> Unit,
        use: suspend (BurstMerged) -> T,
    ): T {
        val reader = rawReader ?: throw IOException("Camera not ready")
        val width = reader.width
        val height = reader.height
        val c = inf.characteristics
        val white = (c.get(CameraCharacteristics.SENSOR_INFO_WHITE_LEVEL) ?: 1023).toFloat()
        val staticBlack = c.get(CameraCharacteristics.SENSOR_BLACK_LEVEL_PATTERN)
        val bracketExp = if (highlightBracket && frames > 1) {
            val base = program?.exposure ?: stillExposure(0f, _frames.value)
            if (base != null) highlightBracketExposure(inf, base.exposureNs, base.iso) else null
        } else null
        val bracketCount = if (bracketExp != null) minOf(HIGHLIGHT_BRACKET_FRAMES, frames - 1) else 0
        val baseCount = frames - bracketCount
        val builder = request(s, CameraDevice.TEMPLATE_STILL_CAPTURE).apply {
            addTarget(reader.surface)
            addTarget(previewSurface ?: throw IOException("Camera not ready"))
            setCommon(inf)
            inf.stillFpsRange?.let { set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, it) }
            // Fresh frames from the shutter on, not zero-shutter-lag ones from the ring buffer.
            set(CaptureRequest.CONTROL_ENABLE_ZSL, false)
            program?.let { setManual(it.exposure.exposureNs, it.exposure.iso) }
            if (inf.hasLensShadingMap) {
                setForLens(CaptureRequest.STATISTICS_LENS_SHADING_MAP_MODE, CameraMetadata.STATISTICS_LENS_SHADING_MAP_MODE_ON)
            }
        }
        val request = builder.build()
        val bracketRequest = bracketExp?.let { exp ->
            request(s, CameraDevice.TEMPLATE_STILL_CAPTURE).apply {
                addTarget(reader.surface)
                addTarget(previewSurface ?: throw IOException("Camera not ready"))
                setCommon(inf)
                inf.stillFpsRange?.let { set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, it) }
                set(CaptureRequest.CONTROL_ENABLE_ZSL, false)
                setManual(exp.exposureNs, exp.iso)
                if (inf.hasLensShadingMap) {
                    setForLens(CaptureRequest.STATISTICS_LENS_SHADING_MAP_MODE, CameraMetadata.STATISTICS_LENS_SHADING_MAP_MODE_ON)
                }
            }.build()
        }
        // Only the first frame, the merge's reference, also feeds the depth stream: the depth is that frame's.
        val first = if (captureDepth) {
            depthReader?.let { d -> builder.addTarget(d.surface); builder.build() } ?: request
        } else request
        if (captureDepth) synchronized(depthLock) { latestDepth = null }

        // Camera thread only. Each frame is paired with its result by timestamp; the pair hands the merger the frame's
        // exposure (and, for the reference, its levels), so it can merge that frame while the burst goes on.
        var handle = 0L
        val stamps = ArrayList<Long>(frames)
        val indexOf = HashMap<Long, Int>()
        val results = HashMap<Long, CaptureResult>()
        var failed = 0
        var closed = false  // handed over: late results must not reach the merger (it may be destroyed)
        val done = CompletableDeferred<Unit>()
        fun checkDone() {
            if (stamps.size + failed >= frames && results.size + failed >= frames) done.complete(Unit)
        }
        fun pair(stamp: Long) {
            if (closed) return
            val index = indexOf[stamp] ?: return
            val r = results[stamp] ?: return
            if (index == 0) {
                val noise = noiseModel(r)
                setBurstColor(handle, c, r)
                BurstNative.setLevels(handle, r.get(CaptureResult.SENSOR_DYNAMIC_BLACK_LEVEL)?.takeIf { it.size == 4 }, noise.first, noise.second)
            }
            gainOf(r)?.let { BurstNative.setGain(handle, index, it) }
        }
        val started = System.nanoTime()
        _burstProgress.value = 0f
        _burstStatus.value = BurstStatus(0, frames, merging = false)
        handler.post {
            pendingBurst = done
            burstSink = sink@{ img ->
                if (done.isCompleted) return@sink
                if (handle == 0L) {
                    // The static black level stands in until the reference's result brings its own (setLevels).
                    val black = FloatArray(4) { i -> staticBlack?.getOffsetForIndex(i % 2, i / 2)?.toFloat() ?: 64f }
                    handle = BurstNative.create(width, height, black, white, extendHighlights = bracketCount > 0)
                }
                val plane = img.planes[0]
                val index = BurstNative.addFrame(handle, plane.buffer, width, height, plane.rowStride)
                if (index >= 0) {
                    stamps += img.timestamp
                    indexOf[img.timestamp] = index
                    pair(img.timestamp)
                    // Frames are merged as they arrive; the last tenth is the final pass and the DNG write.
                    _burstProgress.value = (stamps.size.toFloat() / frames * BURST_PROGRESS_FRAMES).coerceAtMost(BURST_PROGRESS_FRAMES)
                    _burstStatus.value = BurstStatus(stamps.size, frames, merging = false)
                }
                checkDone()
            }
        }
        val burstRequests = List(frames) { idx ->
            when {
                idx == 0 -> first
                idx < baseCount -> request
                else -> bracketRequest ?: request
            }
        }
        // A throw before the final try (session closed mid-burst) must not leave the shutter showing a burst forever.
        fun clearStatus() {
            _burstProgress.value = null
            _burstStatus.value = null
        }
        try {
            s.captureBurst(burstRequests, object : CameraCaptureSession.CaptureCallback() {
                override fun onCaptureCompleted(session: CameraCaptureSession, request: CaptureRequest, r: TotalCaptureResult) {
                    val lr = lensResult(r)
                    lr.get(CaptureResult.SENSOR_TIMESTAMP)?.let { stamp ->
                        results[stamp] = lr
                        if (handle != 0L) pair(stamp)
                    }
                    checkDone()
                }

                override fun onCaptureFailed(session: CameraCaptureSession, request: CaptureRequest, failure: CaptureFailure) {
                    failed++
                    checkDone()
                }
            }, handler)
        } catch (t: Throwable) {
            clearStatus()
            handler.post {
                burstSink = null
                if (pendingBurst === done) pendingBurst = null
                closed = true
                if (handle != 0L) BurstNative.destroy(handle)
            }
            throw t
        }
        onSubmitted()
        try {
            // A frame takes at most 1/15 s plus readout; allow plenty, then go on with what arrived.
            withTimeoutOrNull(BURST_TIMEOUT_MS + frames * BURST_FRAME_TIMEOUT_MS) { done.await() }
        } catch (e: CancellationException) {
            clearStatus()
            handler.post {
                burstSink = null
                if (pendingBurst === done) pendingBurst = null
                closed = true
                if (handle != 0L) BurstNative.destroy(handle)
            }
            throw e
        }
        // Stops taking frames; hands over what arrived (camera thread, where it was written).
        val state = CompletableDeferred<Pair<Long, CaptureResult?>>()
        if (!handler.post {
            burstSink = null
            if (pendingBurst === done) pendingBurst = null
            closed = true
            state.complete(handle to stamps.firstOrNull()?.let { results[it] })
        }) state.completeExceptionally(IOException("Camera closed"))
        val (h, reference) = try {
            state.await()
        } catch (t: Throwable) {
            clearStatus()
            throw t
        }
        if (h == 0L) {
            clearStatus()
            throw IOException("Burst: no frames")
        }
        try {
            if (reference == null) throw IOException("Burst: no result for the first frame")
            _burstProgress.value = BURST_PROGRESS_FRAMES
            _burstStatus.value = BurstStatus(stamps.size, frames, merging = true)
            val merged = withContext(Dispatchers.Default) { BurstNative.finish(h, width, height) }
            _burstProgress.value = 0.97f
            val levels = outputLevelsOverride(h)
            val weights = BurstNative.frameWeights(h)
            val hlTag = levels?.let { " hl=+${"%.2f".format(java.util.Locale.ROOT, it.extraBaselineEv)}EV" } ?: ""
            Log.d(TAG, "burst: ${weights.size + 1} of $frames frames$hlTag, ${(System.nanoTime() - started) / 1_000_000} ms from submit to merged, " +
                "at most ${BurstNative.maxQueued(h)} waiting, frame weights ${weights.joinToString(" ") { "%.2f".format(it) }}, " +
                "noise ${noiseModel(reference).let { "${it.first} ${it.second}" }}")
            val effective = 1f + weights.sum()
            return use(
                BurstMerged(
                    width = width,
                    height = height,
                    buffer = merged,
                    reference = reference,
                    effectiveFrames = effective,
                    mergedCount = weights.size + 1,
                    levels = levels,
                    compensationEv = program?.capturedEv(reference) ?: shutterEv ?: appliedCompensationEv(_frames.value),
                ),
            )
        } finally {
            BurstNative.destroy(h)
            _burstProgress.value = null
            _burstStatus.value = null
        }
    }

    private fun setBurstColor(handle: Long, c: CameraCharacteristics, r: CaptureResult) {
        val cfaEnum = c.get(CameraCharacteristics.SENSOR_INFO_COLOR_FILTER_ARRANGEMENT)
            ?: CameraCharacteristics.SENSOR_INFO_COLOR_FILTER_ARRANGEMENT_RGGB
        val pat = MaxResDngWriter.cfaPattern(cfaEnum)
        val cfa = IntArray(4) { pat[it].toInt() and 0xff }
        val neutral = r.get(CaptureResult.SENSOR_NEUTRAL_COLOR_POINT)?.takeIf { it.size >= 3 }
        val n = neutral?.let { FloatArray(3) { i -> it[i].toFloat() } }
            ?.takeIf { arr -> arr.all { it.isFinite() && it > 0f } }
            ?: floatArrayOf(1f, 1f, 1f)
        BurstNative.setColor(handle, cfa, n)
    }

    /** Live status of a running burst merge: frames captured out of [total], and whether it is in the final merge/write step. */
    data class BurstStatus(val captured: Int, val total: Int, val merging: Boolean)

    /** Progress of a running [burstDng] (frames in, then the final merge), 0..1; null when none runs. */
    private val _burstProgress = MutableStateFlow<Float?>(null)
    val burstProgress = _burstProgress.asStateFlow()

    /** Frame count status of a running [burstDng] or [zslBurstDng]; null when none runs. */
    private val _burstStatus = MutableStateFlow<BurstStatus?>(null)
    val burstStatus = _burstStatus.asStateFlow()

    /** Progress of a running [longExposureDng], 0..1; null when none runs. */
    private val _longExposureProgress = MutableStateFlow<Float?>(null)
    val longExposureProgress = _longExposureProgress.asStateFlow()

    @Volatile
    private var longExposureStop = false

    @Volatile
    private var onLongExposureStop: (() -> Unit)? = null

    /** Clears any previous early-stop flag before starting a new long exposure. */
    fun prepareLongExposure() {
        longExposureStop = false
    }

    /** Ends the running long exposure early; the frames taken so far are stacked and saved. */
    fun stopLongExposure() {
        longExposureStop = true
        onLongExposureStop?.invoke()
    }

    // ---- Double exposure: two shots on one picture ----

    /** A double exposure's first raw, copied out of the camera: tightly packed 16-bit samples in sensor orientation. */
    private class DoubleFirst(
        /** [cameraKey] of the lens that took it. */
        val camera: String,
        /** That lens's: the DNG is written with them (the second shot may come from another lens). */
        val characteristics: CameraCharacteristics,
        val width: Int,
        val height: Int,
        val buffer: ByteBuffer,
        val result: CaptureResult,
        /** The photo's orientation, as composed for the first shot; the second shot keeps it. */
        val exifOrientation: Int,
        /** What reached the first raw over the metered exposure ([Still.compensationEv]). */
        val compensationEv: Float,
        /** Noise-equivalent frames in this shot (1 for a single still, > 1 for a merged RAW stack). */
        val effectiveFrames: Float,
        /** Frames merged into this shot (1 for a single still). */
        val mergedFrames: Int,
        /** Whether this shot came from the ZSL RAW ring buffer. */
        val zsl: Boolean,
    )

    /** One shot of a double exposure: either a single still or a merged RAW stack, copied out of native memory. */
    private class DoubleShot(
        val width: Int,
        val height: Int,
        val buffer: ByteBuffer,
        val result: CaptureResult,
        val effectiveFrames: Float,
        val mergedFrames: Int,
        val zsl: Boolean,
        val compensationEv: Float,
    )

    /** Copies [byteCount] bytes from [src] into a fresh native-order direct buffer (so [BurstNative.destroy] can free [src]). */
    private fun copyDirectBuffer(src: ByteBuffer, byteCount: Int): ByteBuffer {
        val copy = ByteBuffer.allocateDirect(byteCount).order(ByteOrder.nativeOrder())
        val dup = src.duplicate()
        dup.position(0)
        dup.limit(byteCount)
        copy.put(dup)
        copy.position(0)
        return copy
    }

    /**
     * Captures one shot of a double exposure: a ZSL or fresh RAW stack when [burstFrames] > 1 (without highlight
     * bracketing so both shots keep matching sensor black/white levels), otherwise a single still. The ring is used
     * only when the shot would be AE's anyway (no Exposure program, no ISO and shutter by hand).
     */
    private suspend fun captureDoubleShot(
        s: CameraCaptureSession,
        inf: Info,
        reader: ImageReader,
        exifOrientation: Int,
        burstFrames: Int,
        preferRing: Boolean,
        shutterEv: Float?,
        exposureEv: Float,
        manual: Program?,
        onExposed: () -> Unit,
        onSubmitted: () -> Unit,
    ): DoubleShot {
        val ambient = _frames.value
        val program = manual ?: programFor(inf, ambient, exposureEv)
        if (burstFrames > 1) {
            // The ring's frames are AE's own: at Exposure != 0 (or ISO and shutter by hand) a fresh burst exposes both
            // shots alike, else a ring shot laid over a fresh one (the ring fell back on one of them) gets more or less
            // than its half of the light.
            if (preferRing && rawRingWanted && program == null) {
                captureZslBurst(s, inf, burstFrames, shutterEv, highlightBracket = false, onSubmitted) { m ->
                    DoubleShot(
                        width = m.width,
                        height = m.height,
                        buffer = copyDirectBuffer(m.buffer, m.width * m.height * 2),
                        result = m.reference,
                        effectiveFrames = m.effectiveFrames,
                        mergedFrames = m.mergedCount,
                        zsl = true,
                        compensationEv = m.compensationEv,
                    )
                }?.let {
                    onExposed()
                    return it
                }
            }
            return captureBurstRaw(
                s, inf, burstFrames, shutterEv, program, highlightBracket = false, captureDepth = false, onSubmitted,
            ) { m ->
                DoubleShot(
                    width = m.width,
                    height = m.height,
                    buffer = copyDirectBuffer(m.buffer, m.width * m.height * 2),
                    result = m.reference,
                    effectiveFrames = m.effectiveFrames,
                    mergedFrames = m.mergedCount,
                    zsl = false,
                    compensationEv = m.compensationEv,
                )
            }.also { onExposed() }
        }
        val manualExposure = program?.exposure?.let { it.exposureNs to it.iso }
        val captured = stillCapture(
            s, inf, reader, FlashMode.OFF, manualExposure, streetMode = false, hiRes = false, exifOrientation,
            location = null, description = "", out = DiscardingOutputStream, onExposed = onExposed, onSubmitted = onSubmitted,
        )
        val buffer = captured.rawBuffer ?: throw IOException("Double exposure: no raw")
        return DoubleShot(
            width = captured.width,
            height = captured.height,
            buffer = buffer,
            result = captured.result,
            effectiveFrames = 1f,
            mergedFrames = 1,
            zsl = false,
            compensationEv = program?.capturedEv(captured.result) ?: appliedCompensationEv(ambient),
        )
    }

    /** The double exposure's first shot, waiting for the second ([captureDoubleFirst]); ~24 MB at 12 MP. */
    @Volatile
    private var doubleFirst: DoubleFirst? = null

    private val _doubleFirstHeld = MutableStateFlow(false)

    /** The double exposure holds a first shot and the next press of the shutter takes the second. */
    val doubleFirstHeld = _doubleFirstHeld.asStateFlow()

    /** Lets go of a held first shot (✕ on the capsule, leaving the double exposure, a lens switch). */
    fun discardDoubleFirst() {
        doubleFirst = null
        _doubleFirstHeld.value = false
    }

    /** The camera that shoots [inf]'s raws, for telling whether two shots came from the same lens. */
    private fun cameraKey(inf: Info): String = inf.physicalId?.let { "${inf.openId}/$it" } ?: inf.openId

    /**
     * The double exposure's first shot: a single still or merged RAW stack ([burstFrames] > 1) exposed as a normal
     * photo is (AE, or Exposure's program, or ISO and shutter by hand), its raw copied out and held, nothing written.
     * The next shutter press takes the second and lays it over this one (`captureDng(doubleExposure = …)`). Needs a
     * 16-bit raw at the lens's normal size: the blend works on those.
     */
    suspend fun captureDoubleFirst(
        exifOrientation: Int,
        exposureEv: Float = 0f,
        manual: Program? = null,
        burstFrames: Int = 1,
        preferRing: Boolean = false,
        onExposed: () -> Unit = {},
        onSubmitted: () -> Unit = {},
    ) {
        captureLock.withLock {
            try {
                val s = session ?: throw IOException("Camera not ready")
                val inf = info ?: throw IOException("Camera not ready")
                val reader = rawReader ?: throw IOException("Camera not ready")
                if (!inf.raw || inf.hiRes || reader.imageFormat != ImageFormat.RAW_SENSOR) {
                    throw IOException("Double exposure needs a 16-bit raw at the normal size")
                }
                val shutterEv = if (platform.still.compensation == CompensationModel.AE_GAIN_IN_RAW) appliedCompensationEv(_frames.value) else null
                val shot = captureDoubleShot(
                    s, inf, reader, exifOrientation, burstFrames, preferRing, shutterEv, exposureEv, manual, onExposed, onSubmitted,
                )
                doubleFirst = DoubleFirst(
                    camera = cameraKey(inf),
                    characteristics = inf.characteristics,
                    width = shot.width,
                    height = shot.height,
                    buffer = shot.buffer,
                    result = shot.result,
                    exifOrientation = exifOrientation,
                    compensationEv = shot.compensationEv,
                    effectiveFrames = shot.effectiveFrames,
                    mergedFrames = shot.mergedFrames,
                    zsl = shot.zsl,
                )
                _doubleFirstHeld.value = true
                Log.d(
                    TAG,
                    "double exposure: first shot held (${shot.width}x${shot.height}, ${cameraKey(inf)}, " +
                        "frames=${shot.mergedFrames}, effective=${"%.2f".format(java.util.Locale.ROOT, shot.effectiveFrames)})",
                )
            } finally {
                if (readerCloseDeferred) {
                    readerCloseDeferred = false
                    val oldRaw = rawReader
                    rawReader = null
                    val oldMaxRes = maxResReader
                    maxResReader = null
                    closeReaderOnHandler(oldRaw)
                    closeReaderOnHandler(oldMaxRes)
                }
            }
        }
    }

    /**
     * The double exposure's second shot: a single still or merged RAW stack ([burstFrames] > 1) exposed as a normal
     * photo is, from whichever lens is in use now (taken with [exifOrientation], the phone's pose now), then both raws
     * blended in linear light ([DoubleExposureBlend.heldBlend], never aligned: the two pictures are meant to differ)
     * and written as one DNG with the first shot's metadata (white balance, lens shading) and orientation.
     * A second shot from another lens (or another size, or turned otherwise) is first laid onto the first's raw grid as
     * composed ([CfaFit]). The held first shot is let go of whatever happens.
     */
    private suspend fun doubleExposureDng(
        s: CameraCaptureSession,
        inf: Info,
        reader: ImageReader,
        blend: DoubleExposureBlend,
        burstFrames: Int,
        preferRing: Boolean,
        shutterEv: Float?,
        location: Location?,
        note: String,
        out: OutputStream,
        exifOrientation: Int,
        exposureEv: Float,
        manual: Program?,
        onExposed: () -> Unit,
        onSubmitted: () -> Unit,
    ): Still {
        val first = doubleFirst ?: throw IOException("Double exposure: the first shot is gone")
        try {
            if (reader.imageFormat != ImageFormat.RAW_SENSOR) throw IOException("Double exposure needs a 16-bit raw")
            val second = captureDoubleShot(
                s, inf, reader, exifOrientation, burstFrames, preferRing, shutterEv, exposureEv, manual, onExposed, onSubmitted,
            )
            val width = first.width
            val height = first.height
            val (firstRaw, secondSamples) = withContext(Dispatchers.Default) {
                val a = cfaRaw(first.characteristics, first.result, first.width, first.height, first.buffer, first.exifOrientation)
                val b = cfaRaw(inf.characteristics, second.result, second.width, second.height, second.buffer, exifOrientation)
                if (a == null || b == null) throw IOException("Double exposure needs Bayer raws")
                val fitted = if (CfaFit.same(a, b) && first.camera == cameraKey(inf)) {
                    b.samples
                } else {
                    val t0 = System.nanoTime()
                    CfaFit.fit(b, a).also {
                        Log.d(
                            TAG,
                            "double exposure: second shot ${second.width}x${second.height} (${cameraKey(inf)}, o$exifOrientation) " +
                                "laid on ${first.width}x${first.height} (${first.camera}, o${first.exifOrientation}) in " +
                                "${(System.nanoTime() - t0) / 1_000_000} ms",
                        )
                    }
                }
                a to fitted
            }
            val stacked = withContext(Dispatchers.Default) {
                val blended = blend.heldBlend.blendRaw(firstRaw.samples, secondSamples, width, height, firstRaw.black, firstRaw.white)
                if (blended.size != width * height) throw IOException("Double exposure: nothing blended")
                ByteBuffer.allocateDirect(blended.size * 2).order(ByteOrder.nativeOrder()).apply {
                    asShortBuffer().put(blended)
                }
            }
            val effective = blend.effectiveFrames(first.effectiveFrames, second.effectiveFrames)
            val stackedAny = first.mergedFrames > 1 || second.mergedFrames > 1
            val description = if (stackedAny) {
                val mergeTag = if (first.zsl && second.zsl) "zsl" else "on"
                "RawBoy double-exposure=${blend.logName} merge=$mergeTag frames=${first.mergedFrames}+${second.mergedFrames} " +
                    "effective=${"%.2f".format(java.util.Locale.ROOT, effective)} $note"
            } else {
                "RawBoy double-exposure=${blend.logName} frames=2 $note"
            }.trim()
            writeDngBuffer(first.characteristics, first.result, width, height, stacked, first.exifOrientation, location, description, out)
            Log.d(
                TAG,
                "double exposure: ${blend.logName}, first ${first.compensationEv} EV (${first.mergedFrames}f), " +
                    "second ${second.compensationEv} EV (${second.mergedFrames}f), effective=${"%.2f".format(java.util.Locale.ROOT, effective)}",
            )
            // Both raws are each a normal photo's exposure: the develop takes out what they got on average.
            return Still(
                first.result, null, effectiveFrames = effective,
                compensationEv = (first.compensationEv + second.compensationEv) / 2f, description = description,
            )
        } finally {
            discardDoubleFirst()
        }
    }

    /**
     * A long exposure: still requests (AE and white balance locked at what the preview had, so every frame is
     * exposed alike) are submitted back to back for [spec]'s seconds, a few queued at a time so the sensor never
     * waits, and each frame is folded into one raw as it arrives ([LongExposureNative]). The result is the picture
     * an ND filter would give: water and clouds smooth in an average, moving lights drawn as trails in a lighten
     * stack. Written as DNG with the first frame's metadata. Frames that fail are left out.
     */
    private suspend fun longExposureDng(
        s: CameraCaptureSession,
        inf: Info,
        spec: LongExposure,
        exifOrientation: Int,
        location: Location?,
        note: String,
        out: OutputStream,
        /** [appliedCompensationEv] at the shutter, or null for the Pixel's rule (below). */
        shutterEv: Float?,
        onExposed: () -> Unit,
        onSubmitted: () -> Unit,
    ): Still {
        if (longExposureStop) {
            longExposureStop = false
            throw CancellationException("Long exposure stopped")
        }
        val reader = rawReader ?: throw IOException("Camera not ready")
        val width = reader.width
        val height = reader.height
        val manual = longExposureManual(inf, spec)
        val manualExposure = manual != null
        // What every frame of the exposure shares, the stills and the live preview alike (so the viewfinder keeps showing
        // the picture the stack gets): the preview's colour held, each frame exposed by hand, the lens held where it was.
        fun CaptureRequest.Builder.heldLook(shortenBy: Int = 1) {
            // The preview has converged by now: keep its colour for every frame (flicker otherwise).
            set(CaptureRequest.CONTROL_AE_LOCK, true)
            set(CaptureRequest.CONTROL_AWB_LOCK, true)
            // Exposure: AE tops out at the preview's or the still's exposure limit and a dark scene stays dark however long the stack runs, so
            // each frame is exposed by hand, as long as LONG_EXPOSURE_FRAME_NS allows (ISO falls to match: the same
            // picture with far less noise), and a dark scene is lifted to a normal key with the time AE refused.
            manual?.let { (t0, iso0) ->
                // The live preview takes the same picture in a shorter frame (same time x ISO), so it holds the sensor
                // for less of the stills' time; ISO's own ceiling limits how much shorter.
                val isoMax = inf.characteristics.get(CameraCharacteristics.SENSOR_INFO_SENSITIVITY_RANGE)?.upper ?: iso0
                val k = shortenBy.coerceAtLeast(1).coerceAtMost((isoMax / iso0).coerceAtLeast(1))
                val t = t0 / k
                val iso = iso0 * k
                set(CaptureRequest.CONTROL_AE_MODE, CameraMetadata.CONTROL_AE_MODE_OFF)
                setForLens(CaptureRequest.SENSOR_EXPOSURE_TIME, t)
                setForLens(CaptureRequest.SENSOR_SENSITIVITY, iso)
                setForLens(CaptureRequest.SENSOR_FRAME_DURATION, t)
                setForLens(CaptureRequest.CONTROL_POST_RAW_SENSITIVITY_BOOST, 100)
            }
            // Continuous AF hunts over a long exposure (dark scene, nothing changing): hold the lens where the preview
            // had it. A tap's focus lock is already AUTO from setCommon.
            if (focusPoint == null) {
                val diopters = _frames.value?.focusDiopters
                if (diopters != null && diopters > 0f) {
                    set(CaptureRequest.CONTROL_AF_MODE, CameraMetadata.CONTROL_AF_MODE_OFF)
                    set(CaptureRequest.LENS_FOCUS_DISTANCE, diopters)
                } else {
                    set(CaptureRequest.CONTROL_AF_MODE, CameraMetadata.CONTROL_AF_MODE_AUTO)
                }
            }
        }
        val request = request(s, CameraDevice.TEMPLATE_STILL_CAPTURE).apply {
            addTarget(reader.surface)
            addTarget(previewSurface ?: throw IOException("Camera not ready"))
            setCommon(inf)
            inf.stillFpsRange?.let { set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, it) }
            set(CaptureRequest.CONTROL_ENABLE_ZSL, false)
            heldLook()
            if (inf.hasLensShadingMap) {
                setForLens(CaptureRequest.STATISTICS_LENS_SHADING_MAP_MODE, CameraMetadata.STATISTICS_LENS_SHADING_MAP_MODE_ON)
            }
        }.build()
        // The viewfinder stays live: a repeating preview with the same look runs between the stills (the sensor
        // alternates, so the stack gets about half the frames a still-only run did, for the viewfinder never to go dark).
        val livePreview = if (manualExposure) request(s, CameraDevice.TEMPLATE_PREVIEW).apply {
            addTarget(previewSurface ?: throw IOException("Camera not ready"))
            setCommon(inf)
            heldLook(shortenBy = LONG_EXPOSURE_PREVIEW_SHORTEN)
        }.build() else null

        // Camera thread only, apart from the volatile flags.
        var handle = 0L
        var submitted = 0
        var arrived = 0
        var failed = 0
        var closed = false
        var reference: CaptureResult? = null
        val totalNs = spec.seconds * 1_000_000_000L
        var startNs = 0L
        val done = CompletableDeferred<Unit>()
        fun finished() = longExposureStop || System.nanoTime() - startNs >= totalNs
        fun checkDone() {
            if (finished() && reference != null && arrived + failed >= submitted) done.complete(Unit)
        }
        lateinit var callback: CameraCaptureSession.CaptureCallback
        fun submitMore() {
            if (closed || finished() || submitted - arrived - failed >= LONG_EXPOSURE_QUEUE) return
            try {
                s.captureBurst(List(LONG_EXPOSURE_CHUNK) { request }, callback, handler)
                submitted += LONG_EXPOSURE_CHUNK
            } catch (e: Exception) {
                // The session closed under us: stack what there is.
                Log.w(TAG, "long exposure submit", e)
                longExposureStop = true
            }
        }
        callback = object : CameraCaptureSession.CaptureCallback() {
            override fun onCaptureCompleted(session: CameraCaptureSession, request: CaptureRequest, r: TotalCaptureResult) {
                if (closed) return
                val lr = lensResult(r)
                if (reference == null) reference = lr
                submitMore()
                checkDone()
            }

            override fun onCaptureFailed(session: CameraCaptureSession, request: CaptureRequest, failure: CaptureFailure) {
                failed++
                submitMore()
                checkDone()
            }
        }
        // The AE preview would keep running continuous AF between our frames and meter the viewfinder at its own
        // exposure: replace it with the held-look preview (or, with no exposure to hold, stop it); the AE preview
        // restarts below.
        val previewBefore = _frames.value
        if (livePreview != null && manual != null && previewBefore != null) {
            // Until the first manual frame's result arrives the viewfinder would show manual frames with the AE
            // preview's gain (dark for a second): say what they are now, as the results will.
            _frames.value = FrameState(
                iso = manual.second.toFloat(), postRawBoost = 1f, whiteXY = previewBefore.whiteXY, faces = emptyList(),
                afState = previewBefore.afState, exposureNs = manual.first, tonemapMode = previewBefore.tonemapMode,
                previewColor = previewBefore.previewColor, focusDiopters = previewBefore.focusDiopters,
                compensationSteps = previewBefore.compensationSteps,
            )
        }
        if (livePreview != null) {
            runCatching {
                s.setRepeatingRequest(livePreview, object : CameraCaptureSession.CaptureCallback() {
                    override fun onCaptureCompleted(session: CameraCaptureSession, request: CaptureRequest, result: TotalCaptureResult) {
                        _frames.value = frameState(inf, lensResult(result), result.get(CaptureResult.CONTROL_AE_EXPOSURE_COMPENSATION))
                    }
                }, handler)
            }
        } else {
            runCatching { s.stopRepeating() }
        }
        var sinkError: Throwable? = null
        handler.post {
            if (longExposureStop) {
                closed = true
                done.complete(Unit)
                return@post
            }
            pendingBurst = done
            onLongExposureStop = { handler.post { checkDone() } }
            burstSink = sink@{ img ->
                if (closed) return@sink
                try {
                    if (handle == 0L) handle = createStack(inf, width, height, spec)
                    val plane = img.planes[0]
                    arrived = LongExposureNative.addFrame(handle, plane.buffer, width, height, plane.rowStride)
                    _longExposureProgress.value = ((System.nanoTime() - startNs).toFloat() / totalNs).coerceIn(0f, 1f)
                    submitMore()
                    checkDone()
                } catch (t: Throwable) {
                    Log.w(TAG, "long exposure frame failed", t)
                    sinkError = t
                    closed = true
                    if (handle != 0L) {
                        LongExposureNative.destroy(handle)
                        handle = 0L
                    }
                    done.complete(Unit)
                }
            }
            startNs = System.nanoTime()
            submitMore()
        }
        onSubmitted()
        _longExposureProgress.value = 0f
        val started = System.nanoTime()
        try {
            // The exposure's length, then a little for the frames still in the pipeline.
            withTimeoutOrNull(totalNs / 1_000_000 + LONG_EXPOSURE_GRACE_MS) { done.await() }
        } catch (e: CancellationException) {
            handler.post {
                onLongExposureStop = null
                burstSink = null
                if (pendingBurst === done) pendingBurst = null
                closed = true
                if (handle != 0L) LongExposureNative.destroy(handle)
                runCatching { repeatPreview() }
            }
            longExposureStop = false
            _longExposureProgress.value = null
            throw e
        }
        val state = CompletableDeferred<Triple<Long, CaptureResult?, Int>>()
        if (!handler.post {
            onLongExposureStop = null
            burstSink = null
            if (pendingBurst === done) pendingBurst = null
            closed = true
            // The AE preview's frames come back: until their results arrive, they are what the exposure began with.
            if (livePreview != null && previewBefore != null) _frames.value = previewBefore
            runCatching { repeatPreview() }
            state.complete(Triple(handle, reference, arrived))
        }) state.completeExceptionally(IOException("Camera closed"))
        val (h, ref, frames) = try { state.await() } finally { _longExposureProgress.value = null }
        val stopped = longExposureStop
        longExposureStop = false
        onExposed()
        if (h == 0L) {
            sinkError?.let { throw IOException(it.message ?: it.javaClass.simpleName, it) }
            if (stopped) throw CancellationException("Long exposure stopped")
            throw IOException("Long exposure: no frames")
        }
        try {
            if (ref == null) throw IOException("Long exposure: no result for the first frame")
            val stacked = withContext(Dispatchers.Default) { LongExposureNative.finish(h, width, height) }
            Log.d(TAG, "long exposure: $frames frames in ${(System.nanoTime() - started) / 1_000_000} ms (${spec.seconds} s, ${spec.stack.logName}, align ${spec.align}, $failed failed)")
            val description = "RawBoy long-exposure=${spec.stack.logName} seconds=${spec.seconds} frames=$frames $note".trim()
            writeDngBuffer(inf.characteristics, ref, width, height, stacked, exifOrientation, location, description, out)
            // Averaging N frames cuts noise about like merging N (see burstDng); a lighten stack keeps each frame's.
            val effective = spec.stack.effectiveFrames(frames)
            return Still(ref, null, effectiveFrames = effective, compensationEv = shutterEv ?: if (manualExposure) compensationEv() else appliedCompensationEv(_frames.value), description = description)
        } finally {
            LongExposureNative.destroy(h)
        }
    }

    /**
     * The native stack for [spec]: the old two-way stack (byte-identical) for an unaligned mean or lighten, else the
     * extended one with the lens's static black and white levels (the alignment's grey copy and sigma-clip's noise
     * floor need them).
     */
    private fun createStack(inf: Info, width: Int, height: Int, spec: LongExposure): Long {
        if (!spec.align && spec.stack.nativeMode <= 1) return LongExposureNative.create(width, height, spec.lighten)
        val c = inf.characteristics
        val black = c.get(CameraCharacteristics.SENSOR_BLACK_LEVEL_PATTERN)?.let { p ->
            FloatArray(4) { i -> p.getOffsetForIndex(i % 2, i / 2).toFloat() }
        }
        val white = (c.get(CameraCharacteristics.SENSOR_INFO_WHITE_LEVEL) ?: 1023).toFloat()
        return try {
            LongExposureNative.createStack(width, height, spec.stack.nativeMode, black, white, spec.align)
        } catch (e: OutOfMemoryError) {
            // Sigma-clip's buffers didn't fit: the plain mean still gives a long exposure.
            Log.w(TAG, "long exposure: ${spec.stack.logName} stack didn't fit, averaging", e)
            LongExposureNative.create(width, height, spec.lighten)
        }
    }

    /**
     * The (exposure ns, ISO) of one long-exposure frame, or null to leave it to AE (no preview reading yet). The
     * exposure is the preview's whole gain (time x ISO x the post-raw boost, which a manual raw doesn't get) times
     * any AE compensation and a lift of up to [LONG_EXPOSURE_MAX_LIFT_EV] that brings a dark scene to
     * [AutoTone.PHONE_KEY] (the key Camera's auto develop aims for), spent as time first (up to [LONG_EXPOSURE_FRAME_NS], the sensor's limit) then as ISO.
     */
    private fun longExposureManual(inf: Info, spec: LongExposure): Pair<Long, Int>? {
        val f = _frames.value ?: return null
        return longExposureFrame(inf, f, spec, log = true)
    }

    /**
     * How much brighter a long-exposure frame's raw is than the preview frame's raw (time x ISO), for the viewfinder
     * to show what the frames will give; null when there is no preview reading. Same maths as the shutter's
     * ([longExposureFrame]), so the two cannot drift.
     */
    fun longExposureGainOverPreview(spec: LongExposure): Float? {
        val inf = info ?: return null
        val f = _frames.value ?: return null
        val (t, iso) = longExposureFrame(inf, f, spec, log = false) ?: return null
        val preview = f.exposureNs / 1e9f * f.iso
        return if (preview > 0f) t / 1e9f * iso / preview else null
    }

    private fun longExposureFrame(inf: Info, f: FrameState, spec: LongExposure, log: Boolean): Pair<Long, Int>? {
        val gain = f.exposureNs / 1e9f * f.iso * f.postRawBoost
        if (gain <= 0f) return null
        val isoRange = inf.characteristics.get(CameraCharacteristics.SENSOR_INFO_SENSITIVITY_RANGE) ?: return null
        val timeRange = inf.characteristics.get(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE) ?: return null
        // The preview's AE meters at 0 (Exposure stays in the develop for long exposures); any AE compensation it
        // ran with is in its gain already. (Still.compensationEv keeps reporting it so the develop takes it back out.) spec.key is the scene's key in
        // the raw of the preview frame (viewfinder key x the calibrated preview scale; frames shot at the preview's time x ISO x boost give just this key); it
        // is null when the lens's preview isn't calibrated yet, which leaves the preview's exposure as it is.
        val lift = spec.key?.takeIf { it > 0f }?.let { key ->
            kotlin.math.log2(AutoTone.PHONE_KEY / key).coerceIn(0f, LONG_EXPOSURE_MAX_LIFT_EV)
        } ?: 0f
        val target = gain * 2f.pow(lift)
        val tMax = min(min(LONG_EXPOSURE_FRAME_NS, spec.stack.maxFrameNs), timeRange.upper)
        var t = tMax
        var iso = target / (t / 1e9f)
        if (iso < isoRange.lower) {
            // Bright scene: a shorter frame at the lowest ISO.
            t = (target / isoRange.lower * 1e9f).toLong().coerceIn(timeRange.lower, tMax)
            iso = isoRange.lower.toFloat()
        }
        val exposure = t to iso.toInt().coerceIn(isoRange.lower, isoRange.upper)
        if (log) Log.d(TAG, "long exposure frame: preview ${f.exposureNs / 1000} µs ISO ${f.iso.toInt()} boost ${f.postRawBoost}, scene key ${spec.key}, comp ${compensationEv()} EV (already in the preview), lift $lift EV -> " +
            "${exposure.first / 1000} µs ISO ${exposure.second}")
        return exposure
    }

    /** A frame's exposure as the merge scales it: time x ISO, or null if the result doesn't say. */
    private fun gainOf(r: CaptureResult): Double? =
        ((r.get(CaptureResult.SENSOR_EXPOSURE_TIME) ?: 0L).toDouble() * (r.get(CaptureResult.SENSOR_SENSITIVITY) ?: 0)).takeIf { it > 0.0 }

    /** The reference frame's noise model averaged over the CFA channels: (scale, offset), or (0, 0) if not reported. */
    private fun noiseModel(r: CaptureResult): Pair<Float, Float> {
        val profile = r.get(CaptureResult.SENSOR_NOISE_PROFILE)?.takeIf { it.isNotEmpty() } ?: return 0f to 0f
        return profile.map { it.first }.average().toFloat() to profile.map { it.second }.average().toFloat()
    }

    /**
     * [FlashMode.FOCUS_FLASH], as Google Camera does it: the torch lights the scene, then the camera focuses with that
     * light (an AF trigger, which holds the focus until [endFlashSequence]). Skipped when focus is locked by a tap or the
     * lens can't focus. Returns whether it triggered AF.
     */
    private suspend fun torchFocus(s: CameraCaptureSession, inf: Info): Boolean {
        if (focusPoint != null || !inf.canFocus) return false
        aeMode = CameraMetadata.CONTROL_AE_MODE_ON // the torch needs AE_MODE_ON
        flashMode = CameraMetadata.FLASH_MODE_TORCH
        handler.post { runCatching { repeatPreview() } }
        delay(TORCH_WARMUP_MS) // the light comes up and AE follows, so AF sees the lit scene
        triggerAndWait(s, inf, "torch focus", FOCUS_TIMEOUT_MS, {
            set(CaptureRequest.CONTROL_AF_TRIGGER, CameraMetadata.CONTROL_AF_TRIGGER_START)
        }) { r ->
            val af = r.get(CaptureResult.CONTROL_AF_STATE)
            af == null || af == CaptureResult.CONTROL_AF_STATE_FOCUSED_LOCKED || af == CaptureResult.CONTROL_AF_STATE_NOT_FOCUSED_LOCKED
        }
        return true
    }

    /**
     * [FlashMetering.CAMERA_AE]: the camera's own flash metering. Always-flash AE mode (it fires the flash for the still
     * itself) and a precapture trigger, during which the HAL fires its pre-flash and meters with it; waits until AE has
     * left its precapture state (OnePlus 11: 0.6-0.9 s). [FlashProfile.cameraAeCompensationEv] is added to the user's
     * compensation until [endFlashSequence].
     */
    private suspend fun flashMetering(s: CameraCaptureSession, inf: Info) {
        aeMode = CameraMetadata.CONTROL_AE_MODE_ON_ALWAYS_FLASH
        flashMode = CameraMetadata.FLASH_MODE_OFF // the AE mode drives the flash
        flashBiasEv = platform.flash.cameraAeCompensationEv
        var metering = false
        triggerAndWait(s, inf, "flash metering (compensation ${compensationEv()} EV)", FLASH_METERING_TIMEOUT_MS, {
            set(CaptureRequest.CONTROL_AE_LOCK, false)
            set(CaptureRequest.CONTROL_AE_PRECAPTURE_TRIGGER, CameraMetadata.CONTROL_AE_PRECAPTURE_TRIGGER_START)
        }) { r ->
            val ae = r.get(CaptureResult.CONTROL_AE_STATE)
            if (ae == CaptureResult.CONTROL_AE_STATE_PRECAPTURE) metering = true
            ae == null || (metering && ae != CaptureResult.CONTROL_AE_STATE_PRECAPTURE)
        }
    }

    /**
     * Manual (exposure ns, ISO) for a flash still, and the guide it amounts to ([FlashExposure]). The camera's own flash
     * metering is no use for the raw (Pixel 9 Pro: the AE precapture fires no pre-flash for other apps, and the still
     * keeps the ambient exposure, so the raw clipped). Without a focus distance the gain is [FlashGuides.noDistance],
     * learned on its own.
     */
    private fun flashExposure(inf: Info, ambient: FrameState?, diopters: Float?, guides: FlashGuides): Pair<Pair<Long, Int>, Float?> {
        val isoRange = inf.characteristics.get(CameraCharacteristics.SENSOR_INFO_SENSITIVITY_RANGE) ?: Range(50, 3200)
        val timeRange = inf.characteristics.get(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE) ?: Range(10_000L, 100_000_000L)
        val ambientGain = ambient?.let { it.exposureNs / 1e9f * it.iso }?.takeIf { it > 0f } ?: Float.MAX_VALUE
        val metres = FlashExposure.metres(diopters)
        val known = metres != null
        // A lens that hasn't learned its own guide starts from the platform's default, scaled by its light gathering.
        val guide = (if (known) guides.byDistance else guides.noDistance)
            ?: FlashStart.gain(platform.flash, inf.fNumber, known)
        val plan = FlashExposure.plan(guide, metres, ambientGain, isoRange.lower, isoRange.upper, timeRange.lower, timeRange.upper)
        Log.d(TAG, "flash exposure: focus ${diopters ?: "?"} dpt -> ${if (known) "%.2f m".format(metres) else "unknown"}, guide $guide -> gain ${plan.byFlash}, " +
            "ambient $ambientGain -> ${plan.exposureNs / 1000} µs ISO ${plan.iso}")
        return (plan.exposureNs to plan.iso) to plan.guideUsed
    }

    /**
     * Restarts the repeating preview with the current [aeMode]/[flashMode], sends one preview request with [trigger],
     * then passes each later preview result to [done] until it returns true, at most [timeoutMs]. Only frames after the
     * trigger's own count: earlier ones still report the states from before it. Logs each AE/AF/flash state change.
     */
    private suspend fun triggerAndWait(
        s: CameraCaptureSession,
        inf: Info,
        step: String,
        timeoutMs: Long,
        trigger: CaptureRequest.Builder.() -> Unit,
        done: (CaptureResult) -> Boolean,
    ): Boolean {
        val settled = CompletableDeferred<Unit>()
        val started = System.nanoTime()
        val states = StringBuilder()
        var last = ""
        handler.post {
            runCatching {
                repeatPreview()
                val request = request(s, CameraDevice.TEMPLATE_PREVIEW).apply {
                    addTarget(previewSurface ?: error("Camera closed"))
                    setCommon(inf)
                    trigger()
                }.build()
                var after = Long.MAX_VALUE
                precaptureWatch = { r ->
                    if (r.frameNumber > after && !settled.isCompleted) {
                        val now = "AE ${r.get(CaptureResult.CONTROL_AE_STATE)} AF ${r.get(CaptureResult.CONTROL_AF_STATE)} " +
                            "flash ${r.get(CaptureResult.FLASH_STATE)} " +
                            "${(r.get(CaptureResult.SENSOR_EXPOSURE_TIME) ?: 0L) / 1000} µs ISO ${r.get(CaptureResult.SENSOR_SENSITIVITY)} " +
                            "boost ${r.get(CaptureResult.CONTROL_POST_RAW_SENSITIVITY_BOOST)}"
                        if (now != last) states.append(" | ${(System.nanoTime() - started) / 1_000_000} ms: $now")
                        last = now
                        if (done(r)) settled.complete(Unit)
                    }
                }
                s.capture(request, object : CameraCaptureSession.CaptureCallback() {
                    override fun onCaptureCompleted(session: CameraCaptureSession, request: CaptureRequest, r: TotalCaptureResult) {
                        after = r.frameNumber
                    }

                    override fun onCaptureFailed(session: CameraCaptureSession, request: CaptureRequest, failure: CaptureFailure) {
                        settled.complete(Unit) // shoot anyway
                    }
                }, handler)
            }.onFailure { settled.complete(Unit) }
        }
        val inTime = withTimeoutOrNull(timeoutMs) { settled.await() } != null
        handler.post { precaptureWatch = null }
        Log.d(TAG, "$step: ${(System.nanoTime() - started) / 1_000_000} ms${if (inTime) "" else ", timed out"}$states")
        return inTime
    }

    /** After a flash shot: light off, AE back to normal and (if [focused] triggered it) AF released. */
    private fun endFlashSequence(inf: Info, focused: Boolean) {
        aeMode = CameraMetadata.CONTROL_AE_MODE_ON
        flashMode = CameraMetadata.FLASH_MODE_OFF
        flashBiasEv = 0f
        handler.post {
            val s = session ?: return@post
            runCatching {
                val cancel = request(s, CameraDevice.TEMPLATE_PREVIEW).apply {
                    addTarget(previewSurface ?: return@post)
                    setCommon(inf)
                    if (focused && focusPoint == null) set(CaptureRequest.CONTROL_AF_TRIGGER, CameraMetadata.CONTROL_AF_TRIGGER_CANCEL)
                }.build()
                s.capture(cancel, null, handler)
                repeatPreview()
            }
        }
    }

    /**
     * For `ViewfinderRenderer.Frame.linearToe`: the input up to which the preview's sRGB curve is a straight line from
     * black, when this lens gets the curve at evenly spaced points (its first point); 0 otherwise.
     */
    fun previewLinearToe(inf: Info): Float =
        if (!inf.hasPresetCurve && inf.hasContrastCurve && platform.preview.curveAtEvenPoints) PreviewCurve.evenToe else 0f

    /**
     * A still exposed by Exposure's program ([ExposureProgram]): its manual exposure, and the gain (s x ISO) AE would
     * have given the raw at 0 EV, which [capturedEv] measures the result against.
     */
    class Program(val exposure: ExposureProgram.Exposure, private val meteredGain: Double) {
        /** EV the raw of [result] got over the metered exposure (the develop takes it out and adds the Exposure). */
        fun capturedEv(result: CaptureResult): Float = ExposureProgram.capturedEv(
            result.get(CaptureResult.SENSOR_EXPOSURE_TIME) ?: exposure.exposureNs,
            result.get(CaptureResult.SENSOR_SENSITIVITY) ?: exposure.iso,
            meteredGain,
        )
    }

    /**
     * Exposure's manual exposure for a still shot now at [ev] over [ambient] (the newest preview frame), or null at 0 EV
     * or before anything was metered. The metered exposure is what AE would give the still's raw: on phones whose boost
     * stays digital the preview's time x ISO with the boost moved into time as the still request does ([stillGain]); where
     * the boost reaches the raw ([CompensationModel.AE_GAIN_IN_RAW]) the boost counts as ISO. Any AE compensation of
     * the frame (a flat video's raise) is taken out, so the program starts from 0.
     */
    private fun programFor(inf: Info, ambient: FrameState?, ev: Float, log: Boolean = true): Program? {
        if (ev == 0f || ambient == null || ambient.exposureNs <= 0L || ambient.iso <= 0f) return null
        val isoR = inf.isoRange ?: return null
        val expR = inf.exposureRangeNs ?: return null
        val (t0, iso0) = metered(ambient)
        val e = ExposureProgram.compute(ev, t0, iso0, isoR.lower, isoR.upper, expR.lower, expR.upper, platform.still.maxStillExposureNs)
        if (log) Log.d(TAG, "exposure program: $ev EV over ${ambient.exposureNs / 1000} µs ISO ${ambient.iso.toInt()} boost ${ambient.postRawBoost} " +
            "(metered ${t0 / 1000} µs ISO ${iso0.toInt()}) -> ${e.exposureNs / 1000} µs ISO ${e.iso}")
        return Program(e, t0 / 1e9 * iso0)
    }

    /**
     * What AE would give a still's raw at 0 EV from [ambient]: on phones whose boost stays digital the preview's time x
     * ISO with the boost moved into time as the still request does ([stillGain]); where the boost reaches the raw
     * ([CompensationModel.AE_GAIN_IN_RAW]) the boost counts as ISO. Any AE compensation of the frame is taken out.
     */
    private fun metered(ambient: FrameState): Pair<Long, Float> {
        val atZero = 2.0.pow(-appliedCompensationEv(ambient, ofFrame = true).toDouble())
        // RAW video: no still; the frame as the viewfinder and the recorder show it, its digital boost included.
        if (rawVideoSession) return (ambient.exposureNs * ambient.postRawBoost * atZero).toLong() to ambient.iso
        return when (platform.still.compensation) {
            CompensationModel.BOOST_STAYS_DIGITAL -> (ambient.exposureNs * stillGain(ambient) * atZero).toLong() to ambient.iso
            CompensationModel.AE_GAIN_IN_RAW -> (ambient.exposureNs * atZero).toLong() to ambient.iso * ambient.postRawBoost
        }
    }

    /**
     * AE's metered exposure (s x ISO) a still would get now from [frame] at 0 EV ([metered]): what ISO and shutter by
     * hand count their EV from ([ManualExposure.meteredGain]). null before a frame with an exposure, or while the frames
     * are by hand themselves (they say nothing about the scene then).
     */
    fun meteredGain(frame: FrameState? = _frames.value): Double? {
        if (manualExposure != null) return null
        val f = frame?.takeIf { it.exposureNs > 0L && it.iso > 0f } ?: return null
        val (t0, iso0) = metered(f)
        return (t0 / 1e9 * iso0).takeIf { it > 0.0 }
    }

    /**
     * ISO and shutter by hand for the viewfinder's frames (photo mode), or null for AE. The frames stream at
     * [ManualExposure.preview] of it; the viewfinder makes up [manualPreviewShortfall] digitally.
     */
    fun setManualExposure(exposure: ExposureProgram.Exposure?) {
        handler.post {
            if (manualExposure == exposure) return@post
            manualExposure = exposure
            if (exposure == null) manualPreviewShortfall = 1f
            clearRawRingOnHandler()
            runCatching { repeatPreview() }
        }
    }

    /**
     * A timelapse series runs: the lens stays where it is (an existing focus lock keeps its own request), and so does the
     * white balance of finished photos. A raw's white is the develop's.
     */
    fun setSeriesHold(on: Boolean) {
        handler.post {
            if (seriesHold == on) return@post
            seriesHold = on
            runCatching { repeatPreview() }
        }
    }

    /** [setSeriesHold]; camera thread writes, any thread reads. */
    @Volatile
    private var seriesHold = false

    /** ISO and shutter by hand ([setManualExposure]); camera thread writes, any thread reads. */
    @Volatile
    private var manualExposure: ExposureProgram.Exposure? = null

    /** How much brighter the manual still's raw is than the viewfinder's frames (>= 1, 1 without manual exposure). */
    @Volatile
    var manualPreviewShortfall: Float = 1f
        private set

    /**
     * Exposure's manual exposure for a lens without RAW at [ev] over [ambient], or null at 0 EV or before anything was
     * metered. Its JPEG holds everything AE gave the frame, the post-raw boost included, so the metered gain is the
     * frame's time x ISO x boost (as [programFor] under [CompensationModel.AE_GAIN_IN_RAW]); by hand the boost is 1.
     * Exposing the shot brighter in the camera lets the ISP tone the highlights; adding the EV to its finished JPEG
     * only pushed them into the shoulder.
     */
    private fun jpegProgram(inf: Info, ambient: FrameState?, ev: Float): Program? {
        if (ev == 0f || ambient == null || ambient.exposureNs <= 0L || ambient.iso <= 0f) return null
        val isoR = inf.isoRange ?: return null
        val expR = inf.exposureRangeNs ?: return null
        val atZero = 2.0.pow(-appliedCompensationEv(ambient, ofFrame = true).toDouble())
        val t0 = (ambient.exposureNs * atZero).toLong()
        val iso0 = ambient.iso * ambient.postRawBoost
        val e = ExposureProgram.compute(ev, t0, iso0, isoR.lower, isoR.upper, expR.lower, expR.upper, platform.still.maxStillExposureNs)
        Log.d(TAG, "JPEG exposure program: $ev EV over ${ambient.exposureNs / 1000} µs ISO ${ambient.iso.toInt()} boost " +
            "${ambient.postRawBoost} -> ${e.exposureNs / 1000} µs ISO ${e.iso}")
        return Program(e, t0 / 1e9 * iso0)
    }

    /**
     * The exposure a still at [ev] would get now from [frame] (the newest preview frame by default): Exposure's program,
     * or the metered one at 0 EV (the still's time when AE moves the boost into time). For the viewfinder's readout.
     */
    fun stillExposure(ev: Float, frame: FrameState? = _frames.value): ExposureProgram.Exposure? {
        val inf = info ?: return null
        val f = frame?.takeIf { it.exposureNs > 0L && it.iso > 0f } ?: return null
        programFor(inf, f, ev, log = false)?.let { return it.exposure }
        val boostInTime = if (platform.still.compensation == CompensationModel.BOOST_STAYS_DIGITAL) stillGain(f) else 1f
        return ExposureProgram.Exposure((f.exposureNs * boostInTime).toLong(), f.iso.toInt())
    }

    /** AE off, [exposureNs] x [iso] by hand, nothing digital; the frame as long as the exposure needs. */
    private fun CaptureRequest.Builder.setManual(exposureNs: Long, iso: Int) {
        set(CaptureRequest.CONTROL_AE_MODE, CameraMetadata.CONTROL_AE_MODE_OFF)
        setForLens(CaptureRequest.SENSOR_EXPOSURE_TIME, exposureNs)
        setForLens(CaptureRequest.SENSOR_SENSITIVITY, iso)
        // The HAL raises it to the sensor's minimum frame duration; longer exposures need a longer frame.
        setForLens(CaptureRequest.SENSOR_FRAME_DURATION, exposureNs)
        setForLens(CaptureRequest.CONTROL_POST_RAW_SENSITIVITY_BOOST, 100)
    }

    /**
     * How much brighter the still's raw will be than the preview frame [frame] (in raw terms: exposure time x ISO).
     * In low light the preview is held at its frame-rate cap, and for the still AE moves exposure from its post-raw
     * digital boost back into time, up to the platform's still limit, at the same ISO ([StillGain]). Otherwise the
     * still matches the preview.
     */
    fun stillGain(frame: FrameState): Float {
        val range = info?.previewFpsRange ?: return 1f
        return StillGain.over(frame.exposureNs, frame.postRawBoost, 1_000_000_000L / range.upper, platform.still.maxStillExposureNs)
    }

    /**
     * EXIF orientation of a capture taken with the device turned [deviceDegrees] clockwise from portrait.
     * Front camera: Camera2's front rotation, and mirrored only when [mirrorSelfie] (as the viewfinder shows it);
     * otherwise the true image.
     */
    fun exifOrientation(deviceDegrees: Int, mirrorSelfie: Boolean = false): Int =
        exifOrientationOf(info?.sensorOrientation ?: 90, info?.isFront == true, deviceDegrees, mirrorSelfie)

    /** Completes any capture waiting on [camera] when the system disconnects or errors it. Camera thread. */
    private fun failInFlight(camera: CameraDevice, err: IOException) {
        if (device === camera) {
            device = null
            session = null
        }
        pendingResult?.completeExceptionally(err)
        pendingResult = null
        pendingImage?.completeExceptionally(err)
        pendingImage = null
        pendingBurst?.complete(Unit)
        pendingBurst = null
    }

    /** Closes the camera (on pause, after any in-flight capture); [start] opens it again. */
    fun stop() = stop(alreadyLocked = false, keepPreopenId = null)

    private fun stop(alreadyLocked: Boolean, keepPreopenId: String? = null, keepDeviceId: String? = null) {
        synchronized(preopenLock) { cancelPreopenLocked(keepPreopenId) }
        aeMode = CameraMetadata.CONTROL_AE_MODE_ON
        flashMode = CameraMetadata.FLASH_MODE_OFF
        runCatching { session?.close() }
        session = null
        supportsPerRequestMaxRes = false
        streamingPhysical = null
        focusPoint = null
        tracking = false
        focusWatch = null
        rawVideoSession = false
        exposureLocked = false
        _focusSize.value = FOCUS_SIZE
        if (keepDeviceId == null || device?.id != keepDeviceId) {
            device?.close()
            device = null
        }
        val oldDepth = depthReader
        depthReader = null
        depthCameras = listOf(null)
        synchronized(depthLock) { latestDepth = null }
        var oldRaw: ImageReader? = null
        var oldMaxRes: ImageReader? = null
        if (alreadyLocked) {
            readerCloseDeferred = false
            oldRaw = rawReader
            rawReader = null
            oldMaxRes = maxResReader
            maxResReader = null
        } else if (captureLock.tryLock()) {
            try {
                readerCloseDeferred = false
                oldRaw = rawReader
                rawReader = null
                oldMaxRes = maxResReader
                maxResReader = null
            } finally {
                captureLock.unlock()
            }
        } else {
            // DngCreator may still be reading an Image from rawReader: close it as soon as captureDng finishes.
            readerCloseDeferred = true
        }
        previewSurface?.release()
        previewSurface = null
        val closed = IOException("Camera closed")
        // Close ImageReaders on [handler] (the same thread their onImageAvailable listeners run on) after draining
        // [parked]: closing on the main thread while onImageAvailable copies a raw plane unmaps the GraphicBuffer
        // mid-memcpy and crashes with SIGSEGV (SEGV_MAPERR).
        if (!handler.post {
            streamStamps.clear()
            streamingRaw = false
            while (parked.isNotEmpty()) parked.removeFirst().close()
            runCatching { oldRaw?.close() }
            runCatching { oldMaxRes?.close() }
            runCatching { oldDepth?.close() }
            streamLevels = null
            appliedCompensationSteps = null
            destroyRawRingOnHandler()
            pendingResult?.completeExceptionally(closed)
            pendingResult = null
            pendingImage?.completeExceptionally(closed)
            pendingImage = null
            pendingBurst?.complete(Unit)
            pendingBurst = null
        }) {
            runCatching { oldRaw?.close() }
            runCatching { oldMaxRes?.close() }
            runCatching { oldDepth?.close() }
        }
    }

    /** Closes [reader] on [handler] so it never races with `onImageAvailable` reading its GraphicBuffer. */
    private fun closeReaderOnHandler(reader: ImageReader?) {
        if (reader == null) return
        if (!handler.post { runCatching { reader.close() } }) {
            runCatching { reader.close() }
        }
    }

    override fun close() {
        stop()
        thread.quitSafely()
    }

    private fun CaptureRequest.Builder.setCommon(inf: Info) {
        set(CaptureRequest.CONTROL_MODE, CameraMetadata.CONTROL_MODE_AUTO)
        val fpsRange = if (videoSession) inf.videoFpsRange(videoFps) else inf.previewFpsRange
        fpsRange?.let { set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, it) }
        val continuousAf = if (videoSession) CameraMetadata.CONTROL_AF_MODE_CONTINUOUS_VIDEO else CameraMetadata.CONTROL_AF_MODE_CONTINUOUS_PICTURE
        val lock = focusPoint
        val snapDiopters = if (lock == null) snapFocus.diopters(inf.hyperfocalDiopters, inf.minFocusDiopters) else null
        if (lock != null) {
            // Focus lock: AUTO holds the focus the trigger found, also for captures; meter there too. A tracked
            // subject moves in depth as well, so continuous AF keeps focusing on it there.
            set(
                CaptureRequest.CONTROL_AF_MODE,
                if (tracking) continuousAf else CameraMetadata.CONTROL_AF_MODE_AUTO,
            )
            setRegions(inf, lock)
        } else if (snapDiopters != null) {
            // Street Snap Focus: manual focus at the preset diopter distance (0 ms focus lag).
            set(CaptureRequest.CONTROL_AF_MODE, CameraMetadata.CONTROL_AF_MODE_OFF)
            setForLens(CaptureRequest.LENS_FOCUS_DISTANCE, snapDiopters)
            if ((characteristicsOf(inf).get(CameraCharacteristics.CONTROL_MAX_REGIONS_AE) ?: 0) > 0) {
                set(CaptureRequest.CONTROL_AE_REGIONS, arrayOf(centreRegion(inf)))
            }
        } else {
            // A series: AUTO without a trigger leaves the lens where continuous AF put it.
            set(CaptureRequest.CONTROL_AF_MODE, if (seriesHold) CameraMetadata.CONTROL_AF_MODE_AUTO else continuousAf)
            // Meter the middle half of the frame (width and height), as the auto develop does.
            if ((characteristicsOf(inf).get(CameraCharacteristics.CONTROL_MAX_REGIONS_AE) ?: 0) > 0) {
                set(CaptureRequest.CONTROL_AE_REGIONS, arrayOf(centreRegion(inf)))
            }
        }
        set(CaptureRequest.CONTROL_AE_MODE, aeMode)
        val steps = compensationSteps(inf)
        appliedCompensationSteps = steps
        set(CaptureRequest.CONTROL_AE_EXPOSURE_COMPENSATION, steps)
        // The video torch works with AE on and off (manual ISO/shutter); photo flash sequences own the flash otherwise.
        // Checked per camera: a switch to the selfie camera reaches here before the view model hears it has no torch.
        set(
            CaptureRequest.FLASH_MODE,
            if (videoSession && videoTorch && aeMode == CameraMetadata.CONTROL_AE_MODE_ON && hasTorch(inf)) {
                CameraMetadata.FLASH_MODE_TORCH
            } else {
                flashMode
            },
        )
        set(CaptureRequest.CONTROL_AWB_MODE, CameraMetadata.CONTROL_AWB_MODE_AUTO)
        // Photo mode always keeps video stabilization OFF so viewfinder framing matches the uncropped RAW.
        // In video mode, STANDARD enables hardware PREVIEW_STABILIZATION (API 33+, synchronized EIS + OIS) except when
        // motion data is recording raw camera motion for post-stabilization.
        val usePreviewStab = videoSession && !rawVideoSession && !motionData &&
            stabilizeVideo == VideoStabilizationMode.STANDARD &&
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            inf.supportsPreviewStabilization
        set(
            CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE,
            if (usePreviewStab) CameraMetadata.CONTROL_VIDEO_STABILIZATION_MODE_PREVIEW_STABILIZATION
            else CameraMetadata.CONTROL_VIDEO_STABILIZATION_MODE_OFF,
        )
        if (videoSession && !rawVideoSession && ispNoiseReductionHq &&
            CameraMetadata.NOISE_REDUCTION_MODE_HIGH_QUALITY in noiseReductionModes(inf)
        ) {
            setForLens(CaptureRequest.NOISE_REDUCTION_MODE, CameraMetadata.NOISE_REDUCTION_MODE_HIGH_QUALITY)
        }
        set(CaptureRequest.CONTROL_AE_LOCK, exposureLocked)
        // AE LOCK holds the exposure only: a held white balance is the develop's (ManualWhite), so AWB keeps running.
        // Only a series of finished photos needs the camera's own to stand still.
        set(CaptureRequest.CONTROL_AWB_LOCK, seriesHold && !inf.raw)
        // ISO and shutter by hand (photo mode, no flash): the viewfinder's frames at them, a long time shortened.
        val manual = manualExposure
        if (manual != null && rawVideoSession && aeMode == CameraMetadata.CONTROL_AE_MODE_ON) {
            // RAW video by hand: the time as set but never longer than the frame, every frame at the video's rate.
            manualPreviewShortfall = 1f
            setManual(RawVideoFormat.capExposureNs(manual.exposureNs, videoFps), manual.iso)
            setForLens(CaptureRequest.SENSOR_FRAME_DURATION, RawVideoFormat.frameDurationNs(videoFps))
        } else if (manual != null && !videoSession && aeMode == CameraMetadata.CONTROL_AE_MODE_ON) {
            val isoR = inf.isoRange
            val preview = ManualExposure.preview(manual, isoR?.lower ?: manual.iso, isoR?.upper ?: manual.iso, MAX_MANUAL_PREVIEW_NS)
            manualPreviewShortfall = ManualExposure.previewShortfall(manual, preview)
            setManual(preview.exposureNs, preview.iso)
        }
        // The Pixel's preview template already has OIS on, so video mode with OFF must say OFF explicitly.
        // Photos (null) leave the template's default alone.
        stabilizeVideo?.let { mode ->
            val oisOn = mode != VideoStabilizationMode.OFF
            if (hasOis(inf)) setForLens(
                CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE,
                if (oisOn) CameraMetadata.LENS_OPTICAL_STABILIZATION_MODE_ON else CameraMetadata.LENS_OPTICAL_STABILIZATION_MODE_OFF,
            )
        }
        if (motionData && hasOisData(inf)) {
            setForLens(CaptureRequest.STATISTICS_OIS_DATA_MODE, CameraMetadata.STATISTICS_OIS_DATA_MODE_ON)
        }
        // A known sRGB curve on SDR previews so ViewfinderRenderer can undo it. HLG10 sessions emit the standard
        // ITU-R BT.2100 HLG OETF natively and must not be overridden with an 8-bit sRGB contrast curve.
        if (!hlg10Session) {
            when {
                inf.hasPresetCurve -> {
                    setForLens(CaptureRequest.TONEMAP_MODE, CameraMetadata.TONEMAP_MODE_PRESET_CURVE)
                    setForLens(CaptureRequest.TONEMAP_PRESET_CURVE, CameraMetadata.TONEMAP_PRESET_CURVE_SRGB)
                }
                // Pixel phones offer neither preset nor gamma, only an explicit curve (and ignore anything else:
                // left alone the preview gets their own scene-dependent tone mapping, which can't be undone).
                inf.hasContrastCurve -> {
                    setForLens(CaptureRequest.TONEMAP_MODE, CameraMetadata.TONEMAP_MODE_CONTRAST_CURVE)
                    setForLens(CaptureRequest.TONEMAP_CURVE, if (platform.preview.curveAtEvenPoints) SRGB_CURVE_EVEN else SRGB_CURVE)
                }
                inf.hasGammaCurve -> {
                    setForLens(CaptureRequest.TONEMAP_MODE, CameraMetadata.TONEMAP_MODE_GAMMA_VALUE)
                    setForLens(CaptureRequest.TONEMAP_GAMMA, PREVIEW_GAMMA) // out = in^(1/gamma)
                }
            }
        }
    }

    /**
     * Switches the request to the maximum-resolution sensor mode. Its metering regions are then in the maximum-resolution
     * active array's coordinates, so the ones [setCommon] set are scaled over.
     */
    private fun CaptureRequest.Builder.setMaxResolution(inf: Info) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return
        set(CaptureRequest.SENSOR_PIXEL_MODE, CameraMetadata.SENSOR_PIXEL_MODE_MAXIMUM_RESOLUTION)
        val c = characteristicsOf(inf)
        val normal = (if (streamingPhysical != null) inf.regionArray else inf.activeArray)
        val max = c.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE_MAXIMUM_RESOLUTION) ?: return
        if (normal.width() == 0 || normal.height() == 0) return
        val sx = max.width().toFloat() / normal.width()
        val sy = max.height().toFloat() / normal.height()
        fun scaled(key: CaptureRequest.Key<Array<MeteringRectangle>>) {
            val regions = get(key) ?: return
            set(key, Array(regions.size) { i ->
                val r = regions[i]
                MeteringRectangle(
                    Rect((r.rect.left * sx).toInt(), (r.rect.top * sy).toInt(), (r.rect.right * sx).toInt(), (r.rect.bottom * sy).toInt()),
                    r.meteringWeight,
                )
            })
        }
        scaled(CaptureRequest.CONTROL_AE_REGIONS)
        scaled(CaptureRequest.CONTROL_AF_REGIONS)
    }

    /** Sets [key] on the request and, when a physical lens is streamed, on that lens too (where it's allowed). */
    private fun <T> CaptureRequest.Builder.setForLens(key: CaptureRequest.Key<T>, value: T) {
        set(key, value)
        streamingPhysical?.let { id -> runCatching { setPhysicalCameraKey(key, value, id) } }
    }

    /** The centre box (25-75% both ways) of the request's coordinate space, at full weight. */
    private fun centreRegion(inf: Info): MeteringRectangle {
        val a = if (streamingPhysical != null) inf.regionArray else inf.activeArray
        return MeteringRectangle(
            Rect(a.left + a.width() / 4, a.top + a.height() / 4, a.right - a.width() / 4, a.bottom - a.height() / 4),
            MeteringRectangle.METERING_WEIGHT_MAX - 1,
        )
    }

    /**
     * Shoots with [ev] of AE compensation (Camera's Brightness): a brighter photo is exposed brighter, a longer
     * exposure or more gain on the sensor, so its shadows carry less noise than when only the develop lifted them; a
     * darker one keeps more highlights. The develop takes it back out ([Still.compensationEv], AutoTone's captureEv) and
     * adds the Brightness itself, so the picture is the same. Rounded to the camera's step, within its range.
     */
    fun setExposureBias(ev: Float) {
        exposureBiasEv = ev
        handler.post {
            val next = info?.let(::compensationSteps)
            // A slider drag sends every frame: restart the preview only when the camera's step changes.
            if (next != null && next != appliedCompensationSteps) {
                clearRawRingOnHandler()
                runCatching { repeatPreview() }
            }
        }
    }

    /** Hardware AE compensation range in EV on the active lens (0..0 if unsupported or not open yet). */
    fun compensationRangeEv(): ClosedFloatingPointRange<Float> {
        val inf = info ?: return 0f..0f
        val c = characteristicsOf(inf)
        val range = c.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE) ?: return 0f..0f
        val step = c.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_STEP)?.toFloat() ?: return 0f..0f
        if (step <= 0f || range.upper <= range.lower) return 0f..0f
        return (range.lower * step)..(range.upper * step)
    }

    /** AE compensation steps [exposureBiasEv] rounds to on [inf]'s camera (0 if it has no compensation). */
    private fun compensationSteps(inf: Info): Int {
        val c = characteristicsOf(inf)
        val range = c.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE) ?: return 0
        val step = c.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_STEP)?.toFloat() ?: return 0
        return CompensationSteps.of(exposureBiasEv + flashBiasEv, step, range.lower, range.upper)
    }

    /** The EV of [compensationSteps]: what the preview and stills (without flash) are shot with. */
    fun compensationEv(): Float {
        val inf = info ?: return 0f
        val step = characteristicsOf(inf).get(CameraCharacteristics.CONTROL_AE_COMPENSATION_STEP)?.toFloat() ?: return 0f
        return compensationSteps(inf) * step
    }

    /**
     * The part of [compensationEv] that reached the raw of [frame] (and of a still shot now): in low light the AE can
     * only put a brighter compensation into its post-raw digital boost (see [AppliedCompensation]). This is what the
     * develop takes back out (AutoTone's captureEv); [frame] null: all of it. [ofFrame]: the compensation [frame] was
     * shot with (the viewfinder, which develops that frame, while the AE catches up with a slider move) rather than the
     * one in force now (a still). RAW video counts the boost in: all of it, always.
     */
    fun appliedCompensationEv(frame: FrameState?, ofFrame: Boolean = false): Float {
        val requested = compensationEv()
        if (frame == null) return requested
        // RAW video's frames are drawn and recorded with their boost: all of the compensation is in them.
        if (rawVideoSession) return frame.compensationSteps?.takeIf { ofFrame }?.let { it * (info?.let(::compensationStep) ?: 0f) } ?: requested
        val steps = frame.compensationSteps
        val inf = info
        if (steps != null && inf != null) {
            val ev = steps * compensationStep(inf)
            // A still shot now takes the frame's measurement only while the compensation is the frame's.
            if (ofFrame || ev == requested) return appliedOf(ev, frame)
        }
        return appliedOf(requested, frame, measured = false)
    }

    /** EV of one AE compensation step on [inf]'s camera (0 if it has no compensation). */
    private fun compensationStep(inf: Info): Float =
        characteristicsOf(inf).get(CameraCharacteristics.CONTROL_AE_COMPENSATION_STEP)?.toFloat() ?: 0f

    /**
     * [ev] of compensation as [frame] took it, by the platform's [CompensationModel]; [measured]: [ev] is the frame's own,
     * so [FrameState.appliedCompensationEv] applies where known.
     */
    private fun appliedOf(ev: Float, frame: FrameState, measured: Boolean = true): Float = when (platform.still.compensation) {
        CompensationModel.BOOST_STAYS_DIGITAL ->
            frame.appliedCompensationEv?.takeIf { measured } ?: AppliedCompensation.ev(ev, residual(frame), residualAtZero)
        CompensationModel.AE_GAIN_IN_RAW -> AppliedCompensation.evBelowCeiling(ev, frame.exposureNs / 1e9f * frame.iso * frame.postRawBoost, aeGainCeiling())
    }

    /**
     * The most gain (exposure s x ISO x boost) AE gives a frame: the platform's measured one for this camera, else the
     * still's longest exposure at the sensor's highest ISO (the OnePlus 11's main and ultrawide night previews topped out
     * there, as 1/30 s x ISO 6400 x boost 2.0-2.22). 0 when unknown.
     */
    private fun aeGainCeiling(): Float {
        val inf = info ?: return 0f
        platform.still.aeGainCeilings[inf.physicalId ?: inf.openId]?.let { return it }
        val isoMax = inf.characteristics.get(CameraCharacteristics.SENSOR_INFO_SENSITIVITY_RANGE)?.upper ?: return 0f
        return platform.still.maxStillExposureNs / 1e9f * isoMax
    }

    private fun residual(frame: FrameState): Float = AppliedCompensation.residual(frame.postRawBoost, stillGain(frame))

    /** [frame]'s whole AE gain: exposure s x ISO x post-raw boost. */
    private fun aeGain(frame: FrameState): Float = frame.exposureNs / 1e9f * frame.iso * frame.postRawBoost

    /** The opened camera's characteristics (the logical camera when a physical lens is streamed). */
    private fun characteristicsOf(inf: Info): CameraCharacteristics =
        if (streamingPhysical != null) manager.getCameraCharacteristics(inf.openId) else inf.characteristics

    private fun CaptureRequest.Builder.setRegions(inf: Info, point: Pair<Float, Float>) {
        val (px, py) = uprightToBuffer(inf.sensorOrientation, inf.isFront, point.first, point.second)
        // Viewfinder -> whole sensor, when it shows a centre crop.
        val (cropX, cropY) = rawViewCrop.takeIf { rawVideoSession } ?: (inf.previewCropX to inf.previewCropY)
        val bx = 0.5f + (px - 0.5f) * cropX
        val by = 0.5f + (py - 0.5f) * cropY
        val a = if (streamingPhysical != null) inf.regionArray else inf.activeArray
        // Squares around the point (MeterArea.Spot), moved inside the sensor near an edge rather than cut off.
        fun region(size: Float): MeteringRectangle {
            val (x0, x1, y0, y1) = MeterArea.Spot(bx, by, size).box(a.width(), a.height())
            return MeteringRectangle(Rect(a.left + x0, a.top + y0, a.left + x1, a.top + y1), MeteringRectangle.METERING_WEIGHT_MAX - 1)
        }
        val c = characteristicsOf(inf)
        // Focus on a small box, so a thin subject (a twig, an eyelash) isn't outvoted by the background around it; AE
        // meters the auto develop's larger tap spot, which a few pixels of subject would make jumpy.
        if ((c.get(CameraCharacteristics.CONTROL_MAX_REGIONS_AF) ?: 0) > 0) {
            set(CaptureRequest.CONTROL_AF_REGIONS, arrayOf(region(_focusSize.value)))
        }
        if ((c.get(CameraCharacteristics.CONTROL_MAX_REGIONS_AE) ?: 0) > 0) {
            set(
                CaptureRequest.CONTROL_AE_REGIONS,
                arrayOf(if (tracking && !meterFocus) centreRegion(inf) else region(MeterArea.SPOT_SIZE)),
            )
        }
    }

    private fun frameState(inf: Info, r: CaptureResult, compensationSteps: Int?): FrameState {
        val neutral = r.get(CaptureResult.SENSOR_NEUTRAL_COLOR_POINT)
        val white = if (neutral != null && inf.xyzToCamera != null) {
            whiteFromNeutral(inf.xyzToCamera, DoubleArray(3) { neutral[it].toDouble() })
        } else {
            null
        }
        val a = inf.activeArray
        val faces = r.get(CaptureResult.STATISTICS_FACES).orEmpty().map { face ->
            val b = face.bounds
            // Whole sensor -> preview (centre crop), then upright as shown.
            fun px(x: Int) = 0.5f + ((x - a.left).toFloat() / a.width() - 0.5f) / inf.previewCropX
            fun py(y: Int) = 0.5f + ((y - a.top).toFloat() / a.height() - 0.5f) / inf.previewCropY
            val (u0, v0) = bufferToUpright(inf.sensorOrientation, inf.isFront, px(b.left), py(b.top))
            val (u1, v1) = bufferToUpright(inf.sensorOrientation, inf.isFront, px(b.right), py(b.bottom))
            RectF(min(u0, u1), min(v0, v1), max(u0, u1), max(v0, v1))
        }
        val colorInput = previewColorInput(inf, r, neutral)
        val noise = noiseModel(r)
        val previewColor = (if (hlg10Session) platform.preview.color.rec2020ToRec2020(colorInput)
        else platform.preview.color.toRec2020(colorInput))?.let(Mat3::toGlColumnMajor)
        return FrameState(
            iso = (r.get(CaptureResult.SENSOR_SENSITIVITY) ?: 0).toFloat(),
            postRawBoost = (r.get(CaptureResult.CONTROL_POST_RAW_SENSITIVITY_BOOST) ?: 100) / 100f,
            whiteXY = white,
            faces = faces,
            afState = r.get(CaptureResult.CONTROL_AF_STATE),
            exposureNs = r.get(CaptureResult.SENSOR_EXPOSURE_TIME) ?: 0L,
            tonemapMode = r.get(CaptureResult.TONEMAP_MODE),
            previewColor = previewColor,
            focusDiopters = r.get(CaptureResult.LENS_FOCUS_DISTANCE),
            compensationSteps = compensationSteps,
            neutral = neutral?.takeIf { it.size >= 3 }?.let { n -> DoubleArray(3) { n[it].toDouble() } },
            timestampNs = r.get(CaptureResult.SENSOR_TIMESTAMP) ?: 0L,
            hlg10 = hlg10Session,
            noiseS = noise.first,
            noiseO = noise.second,
        )
    }

    companion object {
        /** Raw viewfinder: streamed frames' timestamps remembered while their images are on the way. */
        private const val STREAM_STAMPS = 16
        /** Preview frame states kept for [frameAt]: ~0.5 s at 30 fps, well past the viewfinder copy's lag. */
        private const val RECENT_FRAMES = 16
        /** Raw images held until it is clear whose frame they are ([parked]). */
        private const val MAX_PARKED = 2

        /** RAW video's raw reader: frames are copied out at once, but the HAL keeps several in flight at 30 fps. */
        private const val RAW_VIDEO_IMAGES = 10

        /** How long a still waits for its depth frame, and how far its timestamp may be off the raw's. */
        private const val DEPTH_WAIT_MS = 600
        private const val DEPTH_STAMP_SLACK_NS = 40_000_000L
        /** How long a parked image waits for a stream frame's start before it goes to the still path. */
        private const val PARKED_MS = 150L
        private const val TAG = "RawBoyCamera"

        /** Focus-flash: how long the torch is on before the AF trigger, and how long AF may take with it. */
        private const val TORCH_WARMUP_MS = 300L
        /** A burst waits this long plus [BURST_FRAME_TIMEOUT_MS] per frame for its frames, then merges what came. */
        private const val BURST_TIMEOUT_MS = 2000L
        private const val BURST_FRAME_TIMEOUT_MS = 250L
        /** Underexposed frames in a highlight-bracketed burst (and after a ZSL ring drain), at [HIGHLIGHT_BRACKET_EV]. */
        private const val HIGHLIGHT_BRACKET_FRAMES = 2
        private const val HIGHLIGHT_BRACKET_EV = -2.0f

        /** Longest viewfinder frame under a manual shutter (1/15 s): the picture keeps moving, the ISO makes up the light. */
        private const val MAX_MANUAL_PREVIEW_NS = 66_666_667L

        /** Share of the merge progress line the arriving frames fill; the final pass and the DNG write take the rest. */
        private const val BURST_PROGRESS_FRAMES = 0.9f

        /** Time constant of the ring buffer merge's progress line (its native merge reports no progress). */
        private const val ZSL_MERGE_EASE_S = 0.8f
        /** Continuous RAW ring buffer: capacity (8 for burst merge, 3 for lightweight Street single-frame ZSL). */
        const val RAW_RING_CAPACITY = 8
        const val STREET_RING_CAPACITY = 3
        /**
         * The ZSL burst ring takes every 2nd streamed frame (15 fps at the viewfinder's 30): half the 25 MB copies,
         * and its 8 frames span ~0.5 s instead of ~0.25 s (more hand shake between frames, which the merge aligns).
         */
        const val RING_STRIDE = 2L
        private const val RAW_RING_RESULT_LIMIT = 16
        private const val RAW_RING_MIN_FRAMES = 2
        private const val RAW_RING_MAX_AGE_NS = 1_500_000_000L
        /** How long to pause ring refilling after Android memory pressure so the ~200 MB buffer isn't reallocated at once. */
        const val RAW_RING_LOW_MEMORY_COOLDOWN_MS = 10_000L

        /** A long exposure submits [LONG_EXPOSURE_CHUNK] requests whenever fewer than [LONG_EXPOSURE_QUEUE] are in flight. */
        /** The live preview's frame is this many times shorter than a still's (ISO higher to match), to leave the sensor to the stills. */
        private const val LONG_EXPOSURE_PREVIEW_SHORTEN = 4
        private const val LONG_EXPOSURE_CHUNK = 3
        private const val LONG_EXPOSURE_QUEUE = 4
        private const val LONG_EXPOSURE_GRACE_MS = 5000L

        /** Longest single frame of a long exposure: long enough to gather light, short enough that Stop answers within a second. */
        private const val LONG_EXPOSURE_FRAME_NS = 500_000_000L

        /** A dark scene is exposed up to this much (EV) brighter than the preview, towards the key AutoTone aims for. */
        private const val LONG_EXPOSURE_MAX_LIFT_EV = 4f
        private const val FOCUS_TIMEOUT_MS = 1500L

        /** How long [flashMetering] waits for the camera's pre-flash metering (OnePlus 11: 0.6-0.9 s), then shoots anyway. */
        private const val FLASH_METERING_TIMEOUT_MS = 2000L

        /**
         * Tap focus: side of the AF box as a share of the sensor's short side (5%: about the reticle's square). Some
         * HALs widen a small region to their own phase-detect grid; tune per lens on the phone if the square misleads.
         */
        const val FOCUS_SIZE = 0.05f


        /** JPEG quality asked of a lens without RAW ([jpegStill]): the develop starts from it, so as little loss as possible. */
        private const val JPEG_STILL_QUALITY: Byte = 100

        /** How long [meterRaw] waits for its frame (a low-light still frame plus the pipeline, with room to spare). */
        private const val METER_TIMEOUT_MS = 2_000L

        private const val MAX_PREVIEW_WIDTH = 1920

        /** 30 fps, with a little slack for HALs that round 33,333,333 ns up. */
        private const val UHD_MAX_FRAME_NS = 33_400_000L

        /**
         * The lens's largest RAW size in the maximum-resolution sensor mode (Android 12+), if larger than [defaultRaw]
         * and of the same field of view (virtual 2x in-sensor crop lenses on the Pixel 9 Pro inherit the parent
         * sensor's uncropped 1x maximum-resolution stream, which would capture a wider frame than the preview).
         */
        fun maxResRaw(c: CameraCharacteristics, defaultRaw: Size): Pair<Size, Int>? {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return null
            if (c.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE_MAXIMUM_RESOLUTION) == null) return null
            val map = c.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP_MAXIMUM_RESOLUTION) ?: return null
            for (format in intArrayOf(ImageFormat.RAW_SENSOR, ImageFormat.RAW10)) {
                val sizes = map.getOutputSizes(format).orEmpty().toList() + map.getHighResolutionOutputSizes(format).orEmpty().toList()
                val size = sizes.maxByOrNull { it.width.toLong() * it.height } ?: continue
                if (size.width.toLong() * size.height <= defaultRaw.width.toLong() * defaultRaw.height) continue
                val intr = c.get(CameraCharacteristics.LENS_INTRINSIC_CALIBRATION_MAXIMUM_RESOLUTION)
                if (intr != null && intr.size >= 2 && intr[0] > 0f) {
                    val maxEquiv = (intr[0] * 43.27 / kotlin.math.hypot(size.width.toDouble(), size.height.toDouble())).toFloat()
                    val normalEquiv = equivalentFocal(c)
                    if (abs(maxEquiv - normalEquiv) > 0.2f * normalEquiv) return null
                }
                return size to format
            }
            return null
        }

        /** Only for asking whether a session configuration is supported. */
        private val NO_SESSION = object : CameraCaptureSession.StateCallback() {
            override fun onConfigured(session: CameraCaptureSession) = Unit
            override fun onConfigureFailed(session: CameraCaptureSession) = Unit
        }

        /** 35 mm-equivalent focal length from the focal length and the sensor's physical size. */
        private fun equivalentFocal(c: CameraCharacteristics): Float {
            val focal = c.get(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)?.firstOrNull() ?: return 26f
            val size = c.get(CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE) ?: return 26f
            val diagonal = sqrt(size.width * size.width + size.height * size.height)
            return if (diagonal > 0f) focal * 43.27f / diagonal else 26f
        }

        /**
         * 35 mm-equivalent focal length from `LENS_INTRINSIC_CALIBRATION` (`fx`) over the active array diagonal,
         * reflecting the actual delivered FOV after sensor crop / distortion correction; falls back to
         * [equivalentFocal] when intrinsics are unavailable or implausible.
         */
        private fun calibratedEquivalentFocal(c: CameraCharacteristics): Float {
            val fallback = equivalentFocal(c)
            val intr = c.get(CameraCharacteristics.LENS_INTRINSIC_CALIBRATION) ?: return fallback
            if (intr.size < 2 || intr[0] <= 0f) return fallback
            val array = c.get(CameraCharacteristics.SENSOR_INFO_PRE_CORRECTION_ACTIVE_ARRAY_SIZE)
                ?: c.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE)
                ?: return fallback
            if (array.width() <= 0 || array.height() <= 0) return fallback
            val diag = kotlin.math.hypot(array.width().toDouble(), array.height().toDouble())
            if (diag <= 0.0) return fallback
            val equiv = (intr[0] * 43.27 / diag).toFloat()
            return if (equiv in (fallback * 0.65f)..(fallback * 1.45f)) equiv else fallback
        }

        /** Gamma for cameras without the sRGB preset curve. */
        private const val PREVIEW_GAMMA = 2.2f

        /** The preview's sRGB curve ([PreviewCurve.dense]); the viewfinder's inverse sRGB undoes it. */
        private val SRGB_CURVE: TonemapCurve = PreviewCurve.dense.let { TonemapCurve(it, it, it) }

        /** The same at evenly spaced points ([PreviewCurve.even]), for HALs that ignore the points' x. */
        private val SRGB_CURVE_EVEN: TonemapCurve = PreviewCurve.even.let { TonemapCurve(it, it, it) }

        private const val ILLUMINANT_D65 = CameraMetadata.SENSOR_REFERENCE_ILLUMINANT1_D65

        /**
         * Upright (portrait) normalised point, as the viewfinder shows it -> sensor buffer normalised point.
         * [mirrored]: the viewfinder is a mirror image (front camera), so its x runs the other way.
         */
        fun uprightToBuffer(rotation: Int, mirrored: Boolean, shownU: Float, v: Float): Pair<Float, Float> {
            val u = if (mirrored) 1f - shownU else shownU
            return when (((rotation / 90) % 4 + 4) % 4) {
                1 -> v to 1f - u
                2 -> 1f - u to 1f - v
                3 -> 1f - v to u
                else -> u to v
            }
        }

        fun bufferToUpright(rotation: Int, mirrored: Boolean, bx: Float, by: Float): Pair<Float, Float> {
            val (u, v) = when (((rotation / 90) % 4 + 4) % 4) {
                1 -> 1f - by to bx
                2 -> 1f - bx to 1f - by
                3 -> by to 1f - bx
                else -> bx to by
            }
            return (if (mirrored) 1f - u else u) to v
        }

        /**
         * What the platform's [PreviewColor] needs from a preview frame, as plain numbers: the raw decoder's matrix and
         * the result's ISP colour matrix, white balance gains (greens averaged) and as-shot neutral, each null when
         * not reported.
         */
        private fun previewColorInput(inf: Info, r: CaptureResult, neutral: Array<android.util.Rational>?): PreviewColorInput {
            val g = r.get(CaptureResult.COLOR_CORRECTION_GAINS)
            return PreviewColorInput(
                cameraToSrgb = inf.cameraToSrgb,
                ispMatrix = r.get(CaptureResult.COLOR_CORRECTION_TRANSFORM)?.let(::toDoubles),
                ispGains = g?.let { doubleArrayOf(it.red.toDouble(), (it.greenEven + it.greenOdd) / 2.0, it.blue.toDouble()) },
                neutral = neutral?.takeIf { it.size >= 3 }?.let { n -> DoubleArray(3) { n[it].toDouble() } },
                cameraId = inf.physicalId ?: inf.openId,
            )
        }

        /**
         * LibRaw's rgb_cam for a DNG from this camera: XYZ -> camera = CameraCalibration x ColorMatrix (the D65 one),
         * times XYZ <- sRGB, rows normalised so camera white maps to sRGB white, inverted.
         */
        private fun rawCameraToSrgb(c: CameraCharacteristics): DoubleArray? {
            val m1 = c.get(CameraCharacteristics.SENSOR_COLOR_TRANSFORM1)
            val m2 = c.get(CameraCharacteristics.SENSOR_COLOR_TRANSFORM2)
            val i2 = c.get(CameraCharacteristics.SENSOR_REFERENCE_ILLUMINANT2)?.toInt()
            val useSecond = m2 != null && i2 == ILLUMINANT_D65 || m1 == null
            val cm = (if (useSecond) m2 else m1)?.let(::toDoubles) ?: return null
            val cal = (if (useSecond) c.get(CameraCharacteristics.SENSOR_CALIBRATION_TRANSFORM2) else c.get(CameraCharacteristics.SENSOR_CALIBRATION_TRANSFORM1))
                ?.let(::toDoubles)
            val camXyz = if (cal != null) Mat3.multiply(cal, cm) else cm
            val camRgb = Mat3.multiply(camXyz, XYZ_FROM_SRGB)
            for (row in 0 until 3) {
                val sum = camRgb[row * 3] + camRgb[row * 3 + 1] + camRgb[row * 3 + 2]
                if (!(sum > 1e-5)) return null
                for (col in 0 until 3) camRgb[row * 3 + col] /= sum
            }
            return runCatching { Mat3.inverse(camRgb) }.getOrNull()
        }

        /** LibRaw's xyz_rgb (sRGB D65 -> XYZ). */
        private val XYZ_FROM_SRGB = doubleArrayOf(
            0.412453, 0.357580, 0.180423,
            0.212671, 0.715160, 0.072169,
            0.019334, 0.119193, 0.950227,
        )

        /** The DNG ColorMatrix for D65 (or the only one given), as the raw decoder sees it. */
        private fun d65ColorMatrix(c: CameraCharacteristics): DoubleArray? {
            val m1 = c.get(CameraCharacteristics.SENSOR_COLOR_TRANSFORM1)
            val m2 = c.get(CameraCharacteristics.SENSOR_COLOR_TRANSFORM2)
            val i2 = c.get(CameraCharacteristics.SENSOR_REFERENCE_ILLUMINANT2)?.toInt()
            val m = if (m2 != null && i2 == ILLUMINANT_D65) m2 else m1 ?: m2
            return m?.let(::toDoubles)
        }

        private fun toDoubles(t: ColorSpaceTransform) = DoubleArray(9) { i -> t.getElement(i % 3, i / 3).toDouble() }

        /** Camera neutral -> white xy, as the decoder estimates the as-shot white. */
        private fun whiteFromNeutral(xyzToCamera: DoubleArray, neutral: DoubleArray): DoubleArray? {
            val xyz = runCatching { Mat3.apply(Mat3.inverse(xyzToCamera), neutral) }.getOrNull() ?: return null
            val sum = xyz[0] + xyz[1] + xyz[2]
            if (!(sum > 0)) return null
            val x = xyz[0] / sum
            val y = xyz[1] / sum
            return if (x > 0.2 && x < 0.6 && y > 0.2 && y < 0.5) doubleArrayOf(x, y) else null
        }

        /** Kelvin and tint for the camera's current white, as the raw's as-shot defaults will be. */
        fun tempTint(whiteXY: DoubleArray): Pair<Float, Float> =
            WhiteBalance.tempTintFromXY(whiteXY[0], whiteXY[1]).let { it[0].toFloat() to it[1].toFloat() }
    }
}

/** Pure form of [CameraController.exifOrientation]. */
internal fun exifOrientationOf(sensor: Int, isFront: Boolean, deviceDegrees: Int, mirrorSelfie: Boolean): Int =
    if (isFront) {
        val r = (sensor - deviceDegrees + 360) % 360
        if (mirrorSelfie) {
            when (r) {
                // flip-horizontal after rotating clockwise by 0 / 90 / 180 / 270 degrees
                90 -> ExifInterface.ORIENTATION_TRANSPOSE
                180 -> ExifInterface.ORIENTATION_FLIP_VERTICAL
                270 -> ExifInterface.ORIENTATION_TRANSVERSE
                else -> ExifInterface.ORIENTATION_FLIP_HORIZONTAL
            }
        } else {
            when (r) {
                90 -> ExifInterface.ORIENTATION_ROTATE_90
                180 -> ExifInterface.ORIENTATION_ROTATE_180
                270 -> ExifInterface.ORIENTATION_ROTATE_270
                else -> ExifInterface.ORIENTATION_NORMAL
            }
        }
    } else {
        when ((sensor + deviceDegrees + 360) % 360) {
            90 -> ExifInterface.ORIENTATION_ROTATE_90
            180 -> ExifInterface.ORIENTATION_ROTATE_180
            270 -> ExifInterface.ORIENTATION_ROTATE_270
            else -> ExifInterface.ORIENTATION_NORMAL
        }
    }

/**
 * One still's 16-bit Bayer raw for [CfaFit]: its colour layout, black and white levels (the frame's own where the camera
 * reports them), as-shot neutral and lens shading map. Null for a raw that isn't Bayer.
 */
private fun cfaRaw(
    characteristics: CameraCharacteristics,
    result: CaptureResult,
    width: Int,
    height: Int,
    buffer: ByteBuffer,
    orientation: Int,
): CfaRaw? {
    val cfa = CfaFit.pattern(characteristics.get(CameraCharacteristics.SENSOR_INFO_COLOR_FILTER_ARRANGEMENT) ?: return null) ?: return null
    val pattern = characteristics.get(CameraCharacteristics.SENSOR_BLACK_LEVEL_PATTERN)
    val black = result.get(CaptureResult.SENSOR_DYNAMIC_BLACK_LEVEL)?.takeIf { it.size == 4 }
        ?: FloatArray(4) { i -> pattern?.getOffsetForIndex(i and 1, i shr 1)?.toFloat() ?: 0f }
    val white = (result.get(CaptureResult.SENSOR_DYNAMIC_WHITE_LEVEL) ?: characteristics.get(CameraCharacteristics.SENSOR_INFO_WHITE_LEVEL) ?: 1023).toFloat()
    val neutral = result.get(CaptureResult.SENSOR_NEUTRAL_COLOR_POINT)?.takeIf { it.size == 3 }?.let { n ->
        FloatArray(3) { n[it].toFloat() }
    } ?: floatArrayOf(1f, 1f, 1f)
    val samples = ShortArray(width * height)
    buffer.duplicate().order(ByteOrder.nativeOrder()).apply { position(0) }.asShortBuffer().get(samples)
    val shading = result.get(CaptureResult.STATISTICS_LENS_SHADING_CORRECTION_MAP)?.let { map ->
        val cols = map.columnCount
        val rows = map.rowCount
        if (cols < 2 || rows < 2) return@let null
        // R, G (even and odd rows), B, as the map's channels.
        val grid = Array(4) { ch -> FloatArray(cols * rows) { i -> map.getGainFactor(ch, i % cols, i / cols) } }
        val lookup: (Float, Float, Int) -> Float = { u, v, colour ->
            val fx = (u.coerceIn(0f, 1f)) * (cols - 1)
            val fy = (v.coerceIn(0f, 1f)) * (rows - 1)
            val i0 = fx.toInt().coerceAtMost(cols - 2)
            val j0 = fy.toInt().coerceAtMost(rows - 2)
            val ax = fx - i0
            val ay = fy - j0
            fun at(ch: Int): Float {
                val g = grid[ch]
                val top = g[j0 * cols + i0] * (1 - ax) + g[j0 * cols + i0 + 1] * ax
                val bottom = g[(j0 + 1) * cols + i0] * (1 - ax) + g[(j0 + 1) * cols + i0 + 1] * ax
                return top * (1 - ay) + bottom * ay
            }
            when (colour) {
                0 -> at(0)
                2 -> at(3)
                else -> (at(1) + at(2)) / 2f
            }
        }
        lookup
    }
    return CfaRaw(width, height, samples, cfa, black, white, neutral, orientation, shading)
}

/** Where a raw-only still's (empty) file output goes when the raw is held in memory instead (the double exposure's shots). */
private object DiscardingOutputStream : OutputStream() {
    override fun write(b: Int) {}

    override fun write(b: ByteArray, off: Int, len: Int) {}
}
