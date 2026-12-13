package app.rawboy.video.diagnostics

import android.Manifest
import android.annotation.SuppressLint
import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.graphics.ImageFormat
import android.graphics.SurfaceTexture
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CameraMetadata
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.CaptureResult
import android.hardware.camera2.TotalCaptureResult
import android.hardware.camera2.params.DynamicRangeProfiles
import android.hardware.camera2.params.OutputConfiguration
import android.hardware.camera2.params.SessionConfiguration
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.AudioTimestamp
import android.media.ImageReader
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.media.MediaRecorder
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLExt
import android.opengl.EGLSurface
import android.opengl.GLES30
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.ParcelFileDescriptor
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import android.util.Range
import android.util.Size
import android.view.Surface
import androidx.core.content.ContextCompat
import app.rawboy.video.BuildConfig
import app.rawboy.video.capture.RawVideoCameraController
import app.rawboy.video.capture.SsdRules
import app.rawboy.video.capture.SsdStore
import app.rawboy.video.capture.TakeStore
import app.rawboy.video.raw.DngFrameExporter
import app.rawboy.video.raw.RawVideoNative
import app.rawboy.video.raw.RbrawFormat
import app.rawboy.video.raw.RbrawFrameMeta
import app.rawboy.video.raw.RbrawHeader
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/**
 * Automated active phone/chipset onboarding probe for RawBoy Video.
 *
 * Runs off the main thread while the live viewfinder camera is paused, probes static capabilities,
 * live Camera2 RAW sessions (RAW-only vs RAW+preview, 24p/30p cadence, boost behavior, RAW10 bus,
 * OIS samples, Bayer pixel stats), EGL + hardware encoder input surfaces, AudioRecord BOOTTIME
 * alignment, gyro/accel sensors, and sustained storage throughput, then bundles everything into a
 * single shareable `.zip` under `cacheDir/reports/`.
 */
class OnboardingProbeRunner(
    private val context: Context,
    private val takeStore: TakeStore,
    private val ssdStore: SsdStore,
) {
    /** Progress snapshot pushed to the UI as each probe phase runs. */
    data class Progress(
        val progress: Float,
        val status: String,
    )

    /** Result of a completed (or partially completed on cancel) onboarding probe. */
    data class Outcome(
        val data: OnboardingReportData,
        val verdicts: List<VerdictItem>,
        val reportText: String,
        val zipFile: File,
        val logText: String,
        val cancelled: Boolean,
    )

    private class SampleDngCapture(
        val label: String,
        val dngBytes: ByteArray,
    )

    /**
     * Runs the full 5-phase onboarding probe. Caller must pause the live [RawVideoCameraController]
     * before calling and resume it in `finally`.
     */
    fun runFullProbe(
        discoveredLenses: List<RawVideoCameraController.RawLens>,
        includeSampleDng: Boolean,
        cancelled: AtomicBoolean,
        onProgress: (Progress) -> Unit,
    ): Outcome {
        val logBuf = StringBuilder(16 * 1024)
        val failures = ArrayList<String>()
        val samples = ArrayList<SampleDngCapture>()
        val startMs = SystemClock.elapsedRealtime()

        fun log(msg: String) {
            val dt = SystemClock.elapsedRealtime() - startMs
            val line = String.format(Locale.ROOT, "[+%6dms] %s", dt, msg)
            logBuf.appendLine(line)
            Log.i(TAG, msg)
        }

        log("Starting full onboarding probe (includeSampleDng=$includeSampleDng)")

        // Phase 1: Static identity & full camera topology
        onProgress(Progress(0.05f, "Phase 1/5 · Reading SoC & Camera2 topology…"))
        val identity = collectIdentity()
        val topology = runCatching { collectTopology(discoveredLenses) }.getOrElse { t ->
            failures.add("topology: ${t.javaClass.simpleName}: ${t.message}")
            log("Topology error: $t")
            emptyList()
        }
        log("Phase 1 done: ${topology.size} camera entries (${discoveredLenses.size} discovered back RAW lenses)")

        // Phase 2: Live Camera2 session, 3A, cadence & pixel probes
        val liveResults = ArrayList<LiveLensProbeResult>()
        val hasCamPerm = ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) ==
            PackageManager.PERMISSION_GRANTED
        if (!hasCamPerm) {
            failures.add("camera_probe: CAMERA permission not granted")
            log("Skipping Phase 2: CAMERA permission missing")
        } else if (!cancelled.get()) {
            val probeLenses = discoveredLenses.take(MAX_PROBED_LENSES)
            val camThread = HandlerThread("RawBoyVideo-probe").apply { start() }
            val camHandler = Handler(camThread.looper)
            val camExec = Executor { camHandler.post(it) }
            try {
                for ((idx, lens) in probeLenses.withIndex()) {
                    if (cancelled.get()) break
                    val frac = 0.12f + 0.43f * (idx.toFloat() / max(1, probeLenses.size))
                    onProgress(Progress(frac, "Phase 2/5 · Probing lens ${lens.label} (${idx + 1}/${probeLenses.size})…"))
                    val res = probeLensLive(lens, includeSampleDng && samples.size < 2, camHandler, camExec, cancelled, ::log, samples)
                    liveResults.add(res)
                }
            } finally {
                camThread.quitSafely()
            }
        }

        // Phase 3: GPU / EGL & active hardware video encoder surface smoke tests
        var glCodec: GlCodecProbeResult? = null
        if (!cancelled.get()) {
            onProgress(Progress(0.60f, "Phase 3/5 · Testing EGL & hardware video encoders…"))
            glCodec = runCatching { probeGlAndEncoders(cancelled, ::log) }.getOrElse { t ->
                failures.add("gl_codec: ${t.javaClass.simpleName}: ${t.message}")
                log("Phase 3 error: $t")
                null
            }
        }

        // Phase 4: Audio BOOTTIME alignment & motion sensors
        var audioMotion: AudioMotionProbeResult? = null
        if (!cancelled.get()) {
            onProgress(Progress(0.75f, "Phase 4/5 · Probing audio clocks & gyro/accel…"))
            val oisAny = liveResults.any { it.oisSamplesObserved }
            audioMotion = runCatching { probeAudioAndMotion(oisAny, cancelled, ::log) }.getOrElse { t ->
                failures.add("audio_motion: ${t.javaClass.simpleName}: ${t.message}")
                log("Phase 4 error: $t")
                null
            }
        }

        // Phase 5: Storage sustained write (initial vs tail)
        var storage: StorageProbeResult? = null
        if (!cancelled.get()) {
            onProgress(Progress(0.86f, "Phase 5/5 · Benchmarking /data & storage throughput…"))
            storage = runCatching { probeStorage(cancelled, ::log) }.getOrElse { t ->
                failures.add("storage: ${t.javaClass.simpleName}: ${t.message}")
                log("Phase 5 error: $t")
                null
            }
        }

        onProgress(Progress(0.96f, "Bundling onboarding report…"))
        val data = OnboardingReportData(
            identity = identity,
            topology = topology,
            liveLenses = liveResults,
            glCodec = glCodec,
            audioMotion = audioMotion,
            storage = storage,
            failures = failures,
        )
        val verdicts = OnboardingReport.evaluateVerdicts(data)
        val reportText = OnboardingReport.renderText(data)
        val logText = logBuf.toString()
        val zipFile = writeBundleZip(data, verdicts, reportText, logText, samples)
        onProgress(Progress(1.0f, if (cancelled.get()) "Probe cancelled (partial report saved)" else "Probe complete"))
        return Outcome(
            data = data,
            verdicts = verdicts,
            reportText = reportText,
            zipFile = zipFile,
            logText = logText,
            cancelled = cancelled.get(),
        )
    }

    /**
     * Optional Phase 6: captures a covered-lens dark frame at base ISO and high ISO on [lens],
     * merges the measurements into [previous], and rewrites the `.zip` bundle.
     */
    fun runDarkFrameProbe(
        previous: Outcome,
        lens: RawVideoCameraController.RawLens,
        cancelled: AtomicBoolean,
        onProgress: (Progress) -> Unit,
    ): Outcome {
        val logBuf = StringBuilder(previous.logText)
        fun log(msg: String) {
            logBuf.appendLine("[dark-probe] $msg")
            Log.i(TAG, "[dark] $msg")
        }

        onProgress(Progress(0.2f, "Dark frame · Capturing base ISO on ${lens.label}…"))
        val camThread = HandlerThread("RawBoyVideo-dark").apply { start() }
        val camHandler = Handler(camThread.looper)
        val camExec = Executor { camHandler.post(it) }
        var baseDark: DarkFrameMeasurement? = null
        var highDark: DarkFrameMeasurement? = null
        try {
            val baseIso = lens.isoRange.lower.coerceAtLeast(50)
            val highIso = min(3200, lens.isoRange.upper).coerceAtLeast(baseIso)
            val expNs = (10_000_000L).coerceIn(lens.exposureRangeNs.lower, lens.exposureRangeNs.upper)
            baseDark = captureSingleDarkFrame(lens, baseIso, expNs, camHandler, camExec, cancelled, ::log)
            if (!cancelled.get() && highIso > baseIso) {
                onProgress(Progress(0.65f, "Dark frame · Capturing ISO $highIso on ${lens.label}…"))
                highDark = captureSingleDarkFrame(lens, highIso, expNs, camHandler, camExec, cancelled, ::log)
            }
        } finally {
            camThread.quitSafely()
        }

        val updatedLive = if (previous.data.liveLenses.any { it.label == lens.label }) {
            previous.data.liveLenses.map {
                if (it.label == lens.label) it.copy(darkBaseIso = baseDark, darkHighIso = highDark) else it
            }
        } else {
            previous.data.liveLenses + LiveLensProbeResult(
                label = lens.label,
                cameraId = lens.cameraId,
                physicalId = lens.physicalId,
                darkBaseIso = baseDark,
                darkHighIso = highDark,
            )
        }

        onProgress(Progress(0.92f, "Updating onboarding bundle…"))
        val newData = previous.data.copy(liveLenses = updatedLive)
        val verdicts = OnboardingReport.evaluateVerdicts(newData)
        val reportText = OnboardingReport.renderText(newData)
        val logText = logBuf.toString()
        val zipFile = writeBundleZip(newData, verdicts, reportText, logText, emptyList())
        onProgress(Progress(1.0f, "Dark-frame check added to bundle"))
        return Outcome(
            data = newData,
            verdicts = verdicts,
            reportText = reportText,
            zipFile = zipFile,
            logText = logText,
            cancelled = cancelled.get(),
        )
    }

    // --- Phase 1: Static Identity & Camera2 Topology ---

    private fun collectIdentity(): DeviceIdentity {
        val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        val mi = ActivityManager.MemoryInfo()
        val totalRamMb = if (am != null) {
            am.getMemoryInfo(mi)
            mi.totalMem / (1024L * 1024L)
        } else 0L
        val lowRam = am?.isLowRamDevice ?: false

        val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
        val thermalSupported = if (Build.VERSION.SDK_INT >= 30 && pm != null) {
            runCatching { !pm.getThermalHeadroom(0).isNaN() }.getOrDefault(false)
        } else false

        val battTemp = runCatching {
            val intent = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            val tenths = intent?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE) ?: Int.MIN_VALUE
            if (tenths != Int.MIN_VALUE) tenths / 10f else null
        }.getOrNull()

        val date = SimpleDateFormat("yyyy-MM-dd", Locale.ROOT).format(Date())
        return DeviceIdentity(
            appVersion = "${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})",
            packageName = context.packageName,
            date = date,
            manufacturer = Build.MANUFACTURER,
            brand = Build.BRAND,
            model = Build.MODEL,
            device = Build.DEVICE,
            board = Build.BOARD,
            hardware = Build.HARDWARE,
            display = Build.DISPLAY,
            sdkInt = Build.VERSION.SDK_INT,
            socManufacturer = if (Build.VERSION.SDK_INT >= 31) Build.SOC_MANUFACTURER else null,
            socModel = if (Build.VERSION.SDK_INT >= 31) Build.SOC_MODEL else null,
            totalRamMb = totalRamMb,
            lowRamDevice = lowRam,
            cpuCores = Runtime.getRuntime().availableProcessors(),
            thermalHeadroomSupported = thermalSupported,
            batteryTempC = battTemp,
        )
    }

    private fun collectTopology(discoveredLenses: List<RawVideoCameraController.RawLens>): List<CameraTopologyEntry> {
        val cm = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
        val byKey = discoveredLenses.associateBy {
            if (it.physicalId != null) "${it.cameraId}/${it.physicalId}" else it.cameraId
        }
        val out = ArrayList<CameraTopologyEntry>()
        for (id in cm.cameraIdList) {
            val entry = readCameraEntry(cm, id, id, byKey[id])
            out.add(entry)
            for (phys in entry.physicalIds) {
                val key = "$id/$phys"
                out.add(readCameraEntry(cm, phys, key, byKey[key]))
            }
        }
        return out
    }

    private fun readCameraEntry(
        cm: CameraManager,
        queryId: String,
        displayId: String,
        matchedLens: RawVideoCameraController.RawLens?,
    ): CameraTopologyEntry {
        return try {
            val ch = cm.getCameraCharacteristics(queryId)
            val facingInt = ch.get(CameraCharacteristics.LENS_FACING)
            val facing = when (facingInt) {
                CameraCharacteristics.LENS_FACING_BACK -> "BACK"
                CameraCharacteristics.LENS_FACING_FRONT -> "FRONT"
                CameraCharacteristics.LENS_FACING_EXTERNAL -> "EXTERNAL"
                else -> "UNKNOWN($facingInt)"
            }
            val levelInt = ch.get(CameraCharacteristics.INFO_SUPPORTED_HARDWARE_LEVEL)
            val level = when (levelInt) {
                CameraCharacteristics.INFO_SUPPORTED_HARDWARE_LEVEL_3 -> "LEVEL_3"
                CameraCharacteristics.INFO_SUPPORTED_HARDWARE_LEVEL_FULL -> "FULL"
                CameraCharacteristics.INFO_SUPPORTED_HARDWARE_LEVEL_LIMITED -> "LIMITED"
                CameraCharacteristics.INFO_SUPPORTED_HARDWARE_LEVEL_LEGACY -> "LEGACY"
                CameraCharacteristics.INFO_SUPPORTED_HARDWARE_LEVEL_EXTERNAL -> "EXTERNAL"
                else -> "UNKNOWN($levelInt)"
            }
            val caps = ch.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES)?.toSet() ?: emptySet()
            val isLogical = caps.contains(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES_LOGICAL_MULTI_CAMERA)
            val physIds = if (isLogical && !displayId.contains('/')) {
                ch.physicalCameraIds.sorted()
            } else emptyList()

            val map = ch.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
            val rawSizes = map?.getOutputSizes(ImageFormat.RAW_SENSOR)?.map { s ->
                RawSizeTiming(
                    width = s.width,
                    height = s.height,
                    minFrameDurationNs = map.getOutputMinFrameDuration(ImageFormat.RAW_SENSOR, s),
                    stallDurationNs = map.getOutputStallDuration(ImageFormat.RAW_SENSOR, s),
                )
            }?.sortedByDescending { it.width.toLong() * it.height } ?: emptyList()

            val raw10Sizes = map?.getOutputSizes(ImageFormat.RAW10)?.map { s ->
                RawSizeTiming(
                    width = s.width,
                    height = s.height,
                    minFrameDurationNs = map.getOutputMinFrameDuration(ImageFormat.RAW10, s),
                    stallDurationNs = map.getOutputStallDuration(ImageFormat.RAW10, s),
                )
            }?.sortedByDescending { it.width.toLong() * it.height } ?: emptyList()

            val previewSizes = map?.getOutputSizes(SurfaceTexture::class.java)
                ?.sortedByDescending { it.width.toLong() * it.height }
                ?.map { "${it.width}x${it.height}" } ?: emptyList()

            val hlg10 = if (Build.VERSION.SDK_INT >= 33) {
                ch.get(CameraCharacteristics.REQUEST_AVAILABLE_DYNAMIC_RANGE_PROFILES)
                    ?.supportedProfiles?.contains(DynamicRangeProfiles.HLG10) == true
            } else false

            val focal = ch.get(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)?.firstOrNull()
            val sensorSize = ch.get(CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE)
            val eqFocal = if (focal != null && sensorSize != null && sensorSize.width > 0f && sensorSize.height > 0f) {
                val diag = hypot(sensorSize.width.toDouble(), sensorSize.height.toDouble()).toFloat()
                if (diag > 0f) focal * 43.2666f / diag else null
            } else null

            val black = ch.get(CameraCharacteristics.SENSOR_BLACK_LEVEL_PATTERN)?.let { pat ->
                val arr = IntArray(4)
                pat.copyTo(arr, 0)
                arr.toList()
            } ?: emptyList()

            val fpsRanges = ch.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES)?.toList() ?: emptyList()
            val isoRange = ch.get(CameraCharacteristics.SENSOR_INFO_SENSITIVITY_RANGE)
            val expRange = ch.get(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE)
            val boostRange = ch.get(CameraCharacteristics.CONTROL_POST_RAW_SENSITIVITY_BOOST_RANGE)
            val aeCompRange = ch.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE)
            val aeCompStep = ch.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_STEP)
            val active = ch.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE)

            val allSessionKeys = ch.availableSessionKeys.orEmpty()
            val androidKeys = allSessionKeys.map { it.name }.filter { it.startsWith("android.") }.sorted()
            val vendorKeyCount = allSessionKeys.size - androidKeys.size

            val skipped = when {
                matchedLens != null -> null
                facingInt != CameraCharacteristics.LENS_FACING_BACK -> "not back-facing"
                !caps.contains(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES_RAW) -> "no RAW capability"
                rawSizes.isEmpty() -> "no RAW_SENSOR sizes"
                else -> "not selected by LensChoice"
            }

            val tsSource = when (ch.get(CameraCharacteristics.SENSOR_INFO_TIMESTAMP_SOURCE)) {
                CameraMetadata.SENSOR_INFO_TIMESTAMP_SOURCE_REALTIME -> "REALTIME"
                CameraMetadata.SENSOR_INFO_TIMESTAMP_SOURCE_UNKNOWN -> "UNKNOWN"
                else -> "OTHER"
            }

            CameraTopologyEntry(
                id = displayId,
                facing = facing,
                hardwareLevel = level,
                isLogical = isLogical,
                physicalIds = physIds,
                lensLabel = matchedLens?.label,
                skippedReason = skipped,
                focalMm = focal,
                eqFocalMm = eqFocal,
                apertureF = ch.get(CameraCharacteristics.LENS_INFO_AVAILABLE_APERTURES)?.firstOrNull(),
                activeArray = active?.let { "${it.width()}x${it.height()}" },
                sensorOrientation = ch.get(CameraCharacteristics.SENSOR_ORIENTATION),
                cfaPattern = ch.get(CameraCharacteristics.SENSOR_INFO_COLOR_FILTER_ARRANGEMENT),
                staticBlackLevels = black,
                whiteLevel = ch.get(CameraCharacteristics.SENSOR_INFO_WHITE_LEVEL),
                rawSensorSizes = rawSizes,
                raw10Sizes = raw10Sizes,
                previewSizes = previewSizes,
                hlg10Supported = hlg10,
                aeFpsRanges = fpsRanges.map { "[${it.lower},${it.upper}]" },
                hasExact24Fps = fpsRanges.any { it.lower == 24 && it.upper == 24 },
                hasExact30Fps = fpsRanges.any { it.lower == 30 && it.upper == 30 },
                isoRange = isoRange?.let { "${it.lower}..${it.upper}" },
                exposureRangeUs = expRange?.let { "${it.lower / 1000L}..${it.upper / 1000L}" },
                postRawBoostRange = boostRange?.let { "${it.lower}..${it.upper}" },
                aeCompRange = aeCompRange?.let { "${it.lower}..${it.upper}" },
                aeCompStep = aeCompStep?.let { "${it.numerator}/${it.denominator}" },
                oisModes = ch.get(CameraCharacteristics.LENS_INFO_AVAILABLE_OPTICAL_STABILIZATION)?.toList() ?: emptyList(),
                oisDataModes = ch.get(CameraCharacteristics.STATISTICS_INFO_AVAILABLE_OIS_DATA_MODES)?.toList() ?: emptyList(),
                shadingMapModes = ch.get(CameraCharacteristics.STATISTICS_INFO_AVAILABLE_LENS_SHADING_MAP_MODES)?.toList() ?: emptyList(),
                hasIntrinsics = ch.get(CameraCharacteristics.LENS_INTRINSIC_CALIBRATION) != null,
                hasDistortion = ch.get(CameraCharacteristics.LENS_DISTORTION) != null,
                hasColorMatrices = ch.get(CameraCharacteristics.SENSOR_COLOR_TRANSFORM1) != null,
                hasForwardMatrices = ch.get(CameraCharacteristics.SENSOR_FORWARD_MATRIX1) != null,
                timestampSource = tsSource,
                sessionKeys = androidKeys,
                vendorSessionKeyCount = vendorKeyCount,
            )
        } catch (t: Throwable) {
            CameraTopologyEntry(
                id = displayId,
                facing = "ERROR",
                hardwareLevel = "ERROR",
                isLogical = false,
                failure = "${t.javaClass.simpleName}: ${t.message}",
            )
        }
    }

    // --- Phase 2: Live Camera2 Session, 3A, Cadence & Pixel Stats ---

    private data class StreamWindowResult(
        val sessionSupported: Boolean?,
        val ok: Boolean,
        val frames: Int,
        val neutralValid: Boolean,
        val shadingPresent: Boolean,
        val timestampsNs: List<Long>,
        val dynamicBlack: List<Float>,
        val rollingShutterSkewNs: Long?,
        val postRawBoost: Int?,
        val expIsoProduct: Double,
        val oisSampleCount: Int,
        val pixelStats: PixelChannelStats?,
        val raw10RowStride: Int,
        val raw10NonZero: Boolean,
        val error: String?,
        val sampleDng: SampleDngCapture?,
    )

    @SuppressLint("MissingPermission")
    private fun probeLensLive(
        lens: RawVideoCameraController.RawLens,
        captureSampleDng: Boolean,
        handler: Handler,
        executor: Executor,
        cancelled: AtomicBoolean,
        log: (String) -> Unit,
        samplesOut: MutableList<SampleDngCapture>,
    ): LiveLensProbeResult {
        val cm = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
        val staticBlack = lens.characteristics.get(CameraCharacteristics.SENSOR_BLACK_LEVEL_PATTERN)?.let { pat ->
            val arr = IntArray(4)
            pat.copyTo(arr, 0)
            arr.toList()
        } ?: listOf(64, 64, 64, 64)
        val staticBlackF = FloatArray(4) { staticBlack.getOrElse(it) { 64 }.toFloat() }

        val device = openCameraSync(cm, lens.cameraId, handler, log)
            ?: return LiveLensProbeResult(
                label = lens.label,
                cameraId = lens.cameraId,
                physicalId = lens.physicalId,
                rawOnlyError = "openCamera failed",
                rawPlusPreviewError = "openCamera failed",
                staticBlack = staticBlack,
            )

        try {
            // 2a. RAW-only session (no ISP preview)
            val rawOnly = runStreamWindow(
                device = device,
                lens = lens,
                withPreview = false,
                useRaw10 = false,
                targetFps = 24,
                manual24 = false,
                evComp = 0,
                maxFrames = 16,
                timeoutMs = 2200L,
                staticBlack = staticBlackF,
                captureSampleDng = false,
                handler = handler,
                executor = executor,
                cancelled = cancelled,
                log = log,
            )
            log("Lens ${lens.label} RAW-only: ok=${rawOnly.ok}, frames=${rawOnly.frames}, neutral=${rawOnly.neutralValid}, black=${rawOnly.pixelStats?.looksBlackFrame}")

            if (cancelled.get()) {
                return LiveLensProbeResult(
                    label = lens.label,
                    cameraId = lens.cameraId,
                    physicalId = lens.physicalId,
                    rawOnlySupported = rawOnly.sessionSupported,
                    rawOnlyOk = rawOnly.ok,
                    rawOnlyFrames = rawOnly.frames,
                    rawOnlyNeutralValid = rawOnly.neutralValid,
                    rawOnlyShadingPresent = rawOnly.shadingPresent,
                    rawOnlyBlackFrame = rawOnly.pixelStats?.looksBlackFrame == true,
                    rawOnlyError = rawOnly.error,
                    staticBlack = staticBlack,
                )
            }

            // 2b. RAW + SurfaceTexture preview at 24p (and optional sample DNG)
            val withPrev24 = runStreamWindow(
                device = device,
                lens = lens,
                withPreview = true,
                useRaw10 = false,
                targetFps = 24,
                manual24 = false,
                evComp = 0,
                maxFrames = 24,
                timeoutMs = 2600L,
                staticBlack = staticBlackF,
                captureSampleDng = captureSampleDng,
                handler = handler,
                executor = executor,
                cancelled = cancelled,
                log = log,
            )
            withPrev24.sampleDng?.let { samplesOut.add(it) }
            log("Lens ${lens.label} RAW+preview 24p: ok=${withPrev24.ok}, frames=${withPrev24.frames}, neutral=${withPrev24.neutralValid}, black=${withPrev24.pixelStats?.looksBlackFrame}")

            val usePreviewForFollowups = !rawOnly.ok || !rawOnly.neutralValid || rawOnly.pixelStats?.looksBlackFrame == true

            // 2c. Brief +1 EV nudge to classify BOOST_STAYS_DIGITAL vs AE_GAIN_IN_RAW
            var evBehavior = "UNKNOWN"
            val compStep = lens.characteristics.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_STEP)
            val compRange = lens.characteristics.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE)
            if (!cancelled.get() && compStep != null && compRange != null && compStep.toFloat() > 0f) {
                val stepsFor1Ev = (1f / compStep.toFloat()).toInt().coerceIn(compRange.lower, compRange.upper)
                if (stepsFor1Ev > 0) {
                    val plus1 = runStreamWindow(
                        device = device,
                        lens = lens,
                        withPreview = usePreviewForFollowups,
                        useRaw10 = false,
                        targetFps = 24,
                        manual24 = false,
                        evComp = stepsFor1Ev,
                        maxFrames = 14,
                        timeoutMs = 1800L,
                        staticBlack = staticBlackF,
                        captureSampleDng = false,
                        handler = handler,
                        executor = executor,
                        cancelled = cancelled,
                        log = log,
                    )
                    val baseRef = if (usePreviewForFollowups) withPrev24 else rawOnly
                    if (baseRef.postRawBoost != null && plus1.postRawBoost != null) {
                        evBehavior = OnboardingReport.classifyBoostBehavior(
                            baseBoost = baseRef.postRawBoost,
                            plusEvBoost = plus1.postRawBoost,
                            baseExpIso = baseRef.expIsoProduct,
                            plusEvExpIso = plus1.expIsoProduct,
                        )
                    }
                }
            }

            // 2d. 30p check (only if lens advertises 30 fps)
            var timing30: FrameTimingStats? = null
            if (!cancelled.get() && lens.aeFpsRanges.any { it.upper >= 30 }) {
                val w30 = runStreamWindow(
                    device = device,
                    lens = lens,
                    withPreview = usePreviewForFollowups,
                    useRaw10 = false,
                    targetFps = 30,
                    manual24 = false,
                    evComp = 0,
                    maxFrames = 24,
                    timeoutMs = 2000L,
                    staticBlack = staticBlackF,
                    captureSampleDng = false,
                    handler = handler,
                    executor = executor,
                    cancelled = cancelled,
                    log = log,
                )
                if (w30.timestampsNs.size >= 4) {
                    timing30 = OnboardingReport.computeFrameTiming(w30.timestampsNs, 30)
                }
            }

            // 2e. RAW10 bus check (if advertised at the lens's RAW_SENSOR size)
            var raw10Tested = false
            var raw10Ok = false
            var raw10Stride = 0
            var raw10NonZero = false
            var raw10Err: String? = null
            if (!cancelled.get() && lens.raw10Sizes.any { it.width == lens.rawSize.width && it.height == lens.rawSize.height }) {
                raw10Tested = true
                val r10 = runStreamWindow(
                    device = device,
                    lens = lens,
                    withPreview = usePreviewForFollowups,
                    useRaw10 = true,
                    targetFps = 24,
                    manual24 = false,
                    evComp = 0,
                    maxFrames = 8,
                    timeoutMs = 1800L,
                    staticBlack = staticBlackF,
                    captureSampleDng = false,
                    handler = handler,
                    executor = executor,
                    cancelled = cancelled,
                    log = log,
                )
                raw10Ok = r10.ok && r10.frames >= 2
                raw10Stride = r10.raw10RowStride
                raw10NonZero = r10.raw10NonZero
                raw10Err = r10.error
            }

            val primary = if (withPrev24.ok && withPrev24.frames > 0) withPrev24 else rawOnly
            val dynBlack = primary.dynamicBlack
            val maxFracDiff = if (dynBlack.size == 4) {
                (0 until 4).maxOf { c -> abs(dynBlack[c] - staticBlackF[c]) }
            } else 0f

            val timing24 = if (primary.timestampsNs.size >= 4) {
                OnboardingReport.computeFrameTiming(primary.timestampsNs, 24)
            } else null

            return LiveLensProbeResult(
                label = lens.label,
                cameraId = lens.cameraId,
                physicalId = lens.physicalId,
                rawOnlySupported = rawOnly.sessionSupported,
                rawOnlyOk = rawOnly.ok,
                rawOnlyFrames = rawOnly.frames,
                rawOnlyNeutralValid = rawOnly.neutralValid,
                rawOnlyShadingPresent = rawOnly.shadingPresent,
                rawOnlyBlackFrame = rawOnly.pixelStats?.looksBlackFrame == true,
                rawOnlyError = rawOnly.error,
                rawPlusPreviewOk = withPrev24.ok,
                rawPlusPreviewFrames = withPrev24.frames,
                rawPlusPreviewNeutralValid = withPrev24.neutralValid,
                rawPlusPreviewShadingPresent = withPrev24.shadingPresent,
                rawPlusPreviewBlackFrame = withPrev24.pixelStats?.looksBlackFrame == true,
                rawPlusPreviewError = withPrev24.error,
                raw10BusTested = raw10Tested,
                raw10BusOk = raw10Ok,
                raw10BusRowStride = raw10Stride,
                raw10BusNonZero = raw10NonZero,
                raw10BusError = raw10Err,
                timing24p = timing24,
                timing30p = timing30,
                dynamicBlack = dynBlack,
                staticBlack = staticBlack,
                fractionalBlackMaxDiff = maxFracDiff,
                rollingShutterSkewNs = primary.rollingShutterSkewNs,
                postRawBoostSample = primary.postRawBoost,
                evBoostBehavior = evBehavior,
                oisSamplesObserved = (rawOnly.oisSampleCount + withPrev24.oisSampleCount) > 0,
                oisSampleCount = max(rawOnly.oisSampleCount, withPrev24.oisSampleCount),
                pixelStats = primary.pixelStats,
            )
        } finally {
            runCatching { device.close() }
        }
    }

    @SuppressLint("MissingPermission")
    private fun captureSingleDarkFrame(
        lens: RawVideoCameraController.RawLens,
        iso: Int,
        exposureNs: Long,
        handler: Handler,
        executor: Executor,
        cancelled: AtomicBoolean,
        log: (String) -> Unit,
    ): DarkFrameMeasurement? {
        val cm = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
        val staticBlack = lens.characteristics.get(CameraCharacteristics.SENSOR_BLACK_LEVEL_PATTERN)?.let { pat ->
            val arr = IntArray(4)
            pat.copyTo(arr, 0)
            arr.toList()
        } ?: listOf(64, 64, 64, 64)
        val staticBlackF = FloatArray(4) { staticBlack.getOrElse(it) { 64 }.toFloat() }

        val device = openCameraSync(cm, lens.cameraId, handler, log) ?: return null
        val reader = ImageReader.newInstance(lens.rawSize.width, lens.rawSize.height, ImageFormat.RAW_SENSOR, 4)
        var st: SurfaceTexture? = null
        var prevSurface: Surface? = null
        var session: CameraCaptureSession? = null
        try {
            val outputs = ArrayList<OutputConfiguration>()
            outputs.add(OutputConfiguration(reader.surface).apply {
                lens.physicalId?.let { setPhysicalCameraId(it) }
            })
            st = SurfaceTexture(0).apply { setDefaultBufferSize(640, 480) }
            prevSurface = Surface(st)
            outputs.add(OutputConfiguration(prevSurface).apply {
                lens.physicalId?.let { setPhysicalCameraId(it) }
            })

            val sessionLatch = CountDownLatch(1)
            val sessionRef = AtomicReference<CameraCaptureSession?>(null)
            val cfg = SessionConfiguration(
                SessionConfiguration.SESSION_REGULAR,
                outputs,
                executor,
                object : CameraCaptureSession.StateCallback() {
                    override fun onConfigured(s: CameraCaptureSession) {
                        sessionRef.set(s)
                        sessionLatch.countDown()
                    }
                    override fun onConfigureFailed(s: CameraCaptureSession) {
                        sessionLatch.countDown()
                    }
                },
            )
            device.createCaptureSession(cfg)
            if (!sessionLatch.await(2500, TimeUnit.MILLISECONDS)) return null
            session = sessionRef.get() ?: return null

            val frameLatch = CountDownLatch(1)
            val statsRef = AtomicReference<PixelChannelStats?>(null)
            val dynBlackRef = AtomicReference<List<Float>>(emptyList())
            val seen = AtomicInteger(0)

            reader.setOnImageAvailableListener({ r ->
                val img = r.acquireLatestImage() ?: return@setOnImageAvailableListener
                try {
                    if (seen.incrementAndGet() >= 4 && statsRef.get() == null) {
                        val plane = img.planes[0]
                        val shorts = extractShorts(plane.buffer, img.width, img.height, plane.rowStride)
                        val bl = dynBlackRef.get().takeIf { it.size == 4 }?.toFloatArray() ?: staticBlackF
                        statsRef.set(OnboardingReport.computePixelStats(shorts, img.width, img.height, img.width, bl))
                        frameLatch.countDown()
                    }
                } finally {
                    img.close()
                }
            }, handler)

            val req = device.createCaptureRequest(CameraDevice.TEMPLATE_RECORD).apply {
                addTarget(reader.surface)
                addTarget(prevSurface)
                set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_OFF)
                set(CaptureRequest.SENSOR_SENSITIVITY, iso)
                set(CaptureRequest.SENSOR_EXPOSURE_TIME, exposureNs)
                set(CaptureRequest.SENSOR_FRAME_DURATION, RbrawFormat.FRAME_DURATION_24_NS)
                set(CaptureRequest.CONTROL_POST_RAW_SENSITIVITY_BOOST, 100)
            }.build()

            session.setRepeatingRequest(req, object : CameraCaptureSession.CaptureCallback() {
                override fun onCaptureCompleted(s: CameraCaptureSession, r: CaptureRequest, res: TotalCaptureResult) {
                    val pRes = lens.physicalId?.let { res.physicalCameraResults[it] } ?: res
                    pRes.get(CaptureResult.SENSOR_DYNAMIC_BLACK_LEVEL)?.let { dynBlackRef.set(it.toList()) }
                }
            }, handler)

            if (!cancelled.get()) {
                frameLatch.await(2500, TimeUnit.MILLISECONDS)
            }
            val ps = statsRef.get() ?: return null
            log("Dark frame ${lens.label} ISO $iso: mean=${ps.meanDn.joinToString { String.format(Locale.ROOT, "%.2f", it) }}")
            return DarkFrameMeasurement(
                iso = iso,
                exposureUs = exposureNs / 1000L,
                dynamicBlack = dynBlackRef.get(),
                staticBlack = staticBlack,
                whiteLevel = lens.whiteLevel,
                channelStats = ps,
            )
        } catch (t: Throwable) {
            log("Dark frame failed: ${t.message}")
            return null
        } finally {
            runCatching { session?.stopRepeating() }
            runCatching { session?.close() }
            runCatching { reader.close() }
            runCatching { prevSurface?.release() }
            runCatching { st?.release() }
            runCatching { device.close() }
        }
    }

    private fun runStreamWindow(
        device: CameraDevice,
        lens: RawVideoCameraController.RawLens,
        withPreview: Boolean,
        useRaw10: Boolean,
        targetFps: Int,
        manual24: Boolean,
        evComp: Int,
        maxFrames: Int,
        timeoutMs: Long,
        staticBlack: FloatArray,
        captureSampleDng: Boolean,
        handler: Handler,
        executor: Executor,
        cancelled: AtomicBoolean,
        log: (String) -> Unit,
    ): StreamWindowResult {
        val imgFormat = if (useRaw10) ImageFormat.RAW10 else ImageFormat.RAW_SENSOR
        val reader = ImageReader.newInstance(lens.rawSize.width, lens.rawSize.height, imgFormat, 6)
        var st: SurfaceTexture? = null
        var prevSurface: Surface? = null
        var session: CameraCaptureSession? = null
        var supported: Boolean? = null

        try {
            val outputs = ArrayList<OutputConfiguration>()
            outputs.add(OutputConfiguration(reader.surface).apply {
                lens.physicalId?.let { setPhysicalCameraId(it) }
            })
            if (withPreview) {
                st = SurfaceTexture(0).apply { setDefaultBufferSize(1280, 960) }
                prevSurface = Surface(st)
                outputs.add(OutputConfiguration(prevSurface).apply {
                    lens.physicalId?.let { setPhysicalCameraId(it) }
                })
            }

            val sessionLatch = CountDownLatch(1)
            val sessionRef = AtomicReference<CameraCaptureSession?>(null)
            val cfg = SessionConfiguration(
                SessionConfiguration.SESSION_REGULAR,
                outputs,
                executor,
                object : CameraCaptureSession.StateCallback() {
                    override fun onConfigured(s: CameraCaptureSession) {
                        sessionRef.set(s)
                        sessionLatch.countDown()
                    }
                    override fun onConfigureFailed(s: CameraCaptureSession) {
                        sessionLatch.countDown()
                    }
                },
            )
            supported = runCatching { device.isSessionConfigurationSupported(cfg) }.getOrNull()
            device.createCaptureSession(cfg)
            if (!sessionLatch.await(2500, TimeUnit.MILLISECONDS)) {
                return emptyWindowResult(supported, "session configure timeout")
            }
            session = sessionRef.get() ?: return emptyWindowResult(supported, "onConfigureFailed")

            val timestamps = ArrayList<Long>(maxFrames)
            val frameCount = AtomicInteger(0)
            val doneLatch = CountDownLatch(1)
            val neutralValid = AtomicBoolean(false)
            val shadingPresent = AtomicBoolean(false)
            val dynBlackRef = AtomicReference<List<Float>>(emptyList())
            val neutralRef = AtomicReference<FloatArray>(floatArrayOf(1f, 1f, 1f))
            val rollingRef = AtomicReference<Long?>(null)
            val boostRef = AtomicReference<Int?>(null)
            val expIsoRef = AtomicReference(0.0)
            val oisCount = AtomicInteger(0)
            val pixelStatsRef = AtomicReference<PixelChannelStats?>(null)
            val raw10Stride = AtomicInteger(0)
            val raw10NonZero = AtomicBoolean(false)
            val sampleDngRef = AtomicReference<SampleDngCapture?>(null)

            reader.setOnImageAvailableListener({ r ->
                val img = r.acquireLatestImage() ?: return@setOnImageAvailableListener
                try {
                    val n = frameCount.incrementAndGet()
                    synchronized(timestamps) { timestamps.add(img.timestamp) }
                    if (n == max(4, maxFrames / 2) && pixelStatsRef.get() == null) {
                        val plane = img.planes[0]
                        if (useRaw10) {
                            raw10Stride.set(plane.rowStride)
                            val buf = plane.buffer.duplicate()
                            var nonZero = false
                            val checkBytes = min(buf.remaining(), 8192)
                            for (i in 0 until checkBytes) {
                                if (buf.get(i).toInt() != 0) {
                                    nonZero = true
                                    break
                                }
                            }
                            raw10NonZero.set(nonZero)
                        } else {
                            val shorts = extractShorts(plane.buffer, img.width, img.height, plane.rowStride)
                            val bl = dynBlackRef.get().takeIf { it.size == 4 }?.toFloatArray() ?: staticBlack
                            pixelStatsRef.set(OnboardingReport.computePixelStats(shorts, img.width, img.height, img.width, bl))
                            if (captureSampleDng && sampleDngRef.get() == null) {
                                sampleDngRef.set(buildSampleDng(lens, shorts, img.width, img.height, bl, neutralRef.get(), img.timestamp))
                            }
                        }
                    }
                    if (n >= maxFrames || cancelled.get()) {
                        doneLatch.countDown()
                    }
                } finally {
                    img.close()
                }
            }, handler)

            val reqBuilder = device.createCaptureRequest(CameraDevice.TEMPLATE_RECORD).apply {
                addTarget(reader.surface)
                prevSurface?.let { addTarget(it) }
                val fpsRange = pickFpsRange(lens.aeFpsRanges, targetFps)
                set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, fpsRange)
                if (manual24) {
                    set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_OFF)
                    set(CaptureRequest.SENSOR_FRAME_DURATION, RbrawFormat.FRAME_DURATION_24_NS)
                    set(CaptureRequest.SENSOR_EXPOSURE_TIME, (10_000_000L).coerceIn(lens.exposureRangeNs.lower, lens.exposureRangeNs.upper))
                    set(CaptureRequest.SENSOR_SENSITIVITY, lens.isoRange.lower.coerceAtLeast(100))
                } else {
                    set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)
                    if (evComp != 0) set(CaptureRequest.CONTROL_AE_EXPOSURE_COMPENSATION, evComp)
                }
                set(CaptureRequest.STATISTICS_LENS_SHADING_MAP_MODE, CaptureRequest.STATISTICS_LENS_SHADING_MAP_MODE_ON)
                if (lens.hasOis) {
                    set(CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE, CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE_ON)
                    val oisDataModes = lens.characteristics.get(CameraCharacteristics.STATISTICS_INFO_AVAILABLE_OIS_DATA_MODES)
                    if (oisDataModes?.contains(CaptureRequest.STATISTICS_OIS_DATA_MODE_ON) == true) {
                        set(CaptureRequest.STATISTICS_OIS_DATA_MODE, CaptureRequest.STATISTICS_OIS_DATA_MODE_ON)
                    }
                }
            }

            session.setRepeatingRequest(reqBuilder.build(), object : CameraCaptureSession.CaptureCallback() {
                override fun onCaptureCompleted(s: CameraCaptureSession, r: CaptureRequest, res: TotalCaptureResult) {
                    val pRes = lens.physicalId?.let { res.physicalCameraResults[it] } ?: res
                    val neutral = pRes.get(CaptureResult.SENSOR_NEUTRAL_COLOR_POINT)
                    if (neutral != null && neutral.size >= 3) {
                        val r0 = neutral[0].toFloat()
                        val g0 = neutral[1].toFloat()
                        val b0 = neutral[2].toFloat()
                        if (r0.isFinite() && g0.isFinite() && b0.isFinite() && r0 > 0f && g0 > 0f && b0 > 0f) {
                            neutralValid.set(true)
                            neutralRef.set(floatArrayOf(r0, g0, b0))
                        }
                    }
                    if (pRes.get(CaptureResult.STATISTICS_LENS_SHADING_CORRECTION_MAP) != null) {
                        shadingPresent.set(true)
                    }
                    pRes.get(CaptureResult.SENSOR_DYNAMIC_BLACK_LEVEL)?.let { dynBlackRef.set(it.toList()) }
                    pRes.get(CaptureResult.SENSOR_ROLLING_SHUTTER_SKEW)?.let { rollingRef.set(it) }
                    pRes.get(CaptureResult.CONTROL_POST_RAW_SENSITIVITY_BOOST)?.let { boostRef.set(it) }
                    val exp = pRes.get(CaptureResult.SENSOR_EXPOSURE_TIME)
                    val iso = pRes.get(CaptureResult.SENSOR_SENSITIVITY)
                    if (exp != null && iso != null && exp > 0L && iso > 0) {
                        expIsoRef.set((exp / 1_000_000_000.0) * iso.toDouble())
                    }
                    val ois = pRes.get(CaptureResult.STATISTICS_OIS_SAMPLES)
                    if (ois != null && ois.isNotEmpty()) {
                        oisCount.addAndGet(ois.size)
                    }
                }
            }, handler)

            doneLatch.await(timeoutMs, TimeUnit.MILLISECONDS)
            val tsCopy = synchronized(timestamps) { timestamps.toList() }
            val n = frameCount.get()
            return StreamWindowResult(
                sessionSupported = supported,
                ok = n > 0,
                frames = n,
                neutralValid = neutralValid.get(),
                shadingPresent = shadingPresent.get(),
                timestampsNs = tsCopy,
                dynamicBlack = dynBlackRef.get(),
                rollingShutterSkewNs = rollingRef.get(),
                postRawBoost = boostRef.get(),
                expIsoProduct = expIsoRef.get(),
                oisSampleCount = oisCount.get(),
                pixelStats = pixelStatsRef.get(),
                raw10RowStride = raw10Stride.get(),
                raw10NonZero = raw10NonZero.get(),
                error = if (n == 0) "no frames within ${timeoutMs}ms" else null,
                sampleDng = sampleDngRef.get(),
            )
        } catch (t: Throwable) {
            log("Stream window failed (lens=${lens.label}, prev=$withPreview, raw10=$useRaw10): ${t.message}")
            return emptyWindowResult(supported, "${t.javaClass.simpleName}: ${t.message}")
        } finally {
            runCatching { session?.stopRepeating() }
            runCatching { session?.close() }
            runCatching { reader.close() }
            runCatching { prevSurface?.release() }
            runCatching { st?.release() }
        }
    }

    private fun emptyWindowResult(supported: Boolean?, err: String) = StreamWindowResult(
        sessionSupported = supported,
        ok = false,
        frames = 0,
        neutralValid = false,
        shadingPresent = false,
        timestampsNs = emptyList(),
        dynamicBlack = emptyList(),
        rollingShutterSkewNs = null,
        postRawBoost = null,
        expIsoProduct = 0.0,
        oisSampleCount = 0,
        pixelStats = null,
        raw10RowStride = 0,
        raw10NonZero = false,
        error = err,
        sampleDng = null,
    )

    @SuppressLint("MissingPermission")
    private fun openCameraSync(
        cm: CameraManager,
        cameraId: String,
        handler: Handler,
        log: (String) -> Unit,
    ): CameraDevice? {
        val latch = CountDownLatch(1)
        val ref = AtomicReference<CameraDevice?>(null)
        try {
            cm.openCamera(cameraId, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    ref.set(camera)
                    latch.countDown()
                }
                override fun onDisconnected(camera: CameraDevice) {
                    camera.close()
                    latch.countDown()
                }
                override fun onError(camera: CameraDevice, error: Int) {
                    log("openCamera($cameraId) onError=$error")
                    camera.close()
                    latch.countDown()
                }
            }, handler)
            latch.await(3000, TimeUnit.MILLISECONDS)
        } catch (t: Throwable) {
            log("openCamera($cameraId) threw ${t.message}")
        }
        return ref.get()
    }

    private fun pickFpsRange(ranges: List<Range<Int>>, target: Int): Range<Int> {
        ranges.firstOrNull { it.lower == target && it.upper == target }?.let { return it }
        ranges.filter { it.lower <= target && it.upper >= target }
            .minByOrNull { it.upper - it.lower }
            ?.let { return it }
        return ranges.firstOrNull() ?: Range(target, target)
    }

    private fun extractShorts(buf: ByteBuffer, width: Int, height: Int, rowStrideBytes: Int): ShortArray {
        val dup = buf.duplicate().order(ByteOrder.LITTLE_ENDIAN)
        val out = ShortArray(width * height)
        if (rowStrideBytes == width * 2) {
            dup.position(0)
            dup.asShortBuffer().get(out)
        } else {
            val row = ShortArray(width)
            for (y in 0 until height) {
                dup.position(y * rowStrideBytes)
                dup.asShortBuffer().get(row, 0, width)
                System.arraycopy(row, 0, out, y * width, width)
            }
        }
        return out
    }

    private fun buildSampleDng(
        lens: RawVideoCameraController.RawLens,
        shorts: ShortArray,
        width: Int,
        height: Int,
        black: FloatArray,
        neutral: FloatArray,
        timestampNs: Long,
    ): SampleDngCapture? = runCatching {
        val raw16 = ByteBuffer.allocate(width * height * 2).order(ByteOrder.LITTLE_ENDIAN)
        raw16.asShortBuffer().put(shorts)
        raw16.position(0)
        fun readMat(key: CameraCharacteristics.Key<android.hardware.camera2.params.ColorSpaceTransform>): FloatArray? {
            val c = lens.characteristics.get(key) ?: return null
            return FloatArray(9) { i -> c.getElement(i % 3, i / 3).toFloat() }
        }
        val cm1 = readMat(CameraCharacteristics.SENSOR_COLOR_TRANSFORM1) ?: RbrawHeader.identity3()
        val cm2 = readMat(CameraCharacteristics.SENSOR_COLOR_TRANSFORM2) ?: FloatArray(9)
        val cal1 = readMat(CameraCharacteristics.SENSOR_CALIBRATION_TRANSFORM1) ?: RbrawHeader.identity3()
        val cal2 = readMat(CameraCharacteristics.SENSOR_CALIBRATION_TRANSFORM2) ?: RbrawHeader.identity3()
        val fm1 = readMat(CameraCharacteristics.SENSOR_FORWARD_MATRIX1) ?: FloatArray(9)
        val fm2 = readMat(CameraCharacteristics.SENSOR_FORWARD_MATRIX2) ?: FloatArray(9)
        val ill1 = lens.characteristics.get(CameraCharacteristics.SENSOR_REFERENCE_ILLUMINANT1) ?: 21
        val ill2 = lens.characteristics.get(CameraCharacteristics.SENSOR_REFERENCE_ILLUMINANT2)?.toInt() ?: 17

        val hdr = RbrawHeader(
            sensorWidth = width,
            sensorHeight = height,
            cropX = 0,
            cropY = 0,
            cropWidth = width,
            cropHeight = height,
            cfaPattern = lens.cfa,
            pixelFormat = RawVideoNative.PIXEL_RAW16,
            whiteLevel = lens.whiteLevel,
            sensorOrientation = lens.sensorOrientation,
            targetFpsNum = 24,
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
            cameraModel = Build.MODEL,
            lensLabel = lens.label,
            timestampSource = lens.timestampSource,
        )
        val meta = RbrawFrameMeta(
            frameIndex = 0,
            timestampNs = timestampNs,
            exposureTimeNs = 10_000_000L,
            frameDurationNs = RbrawFormat.FRAME_DURATION_24_NS,
            iso = 100,
            postRawBoost = 100,
            focusDistance = 0f,
            blackLevel = black.copyOf(4),
            asShotNeutral = neutral.copyOf(3),
            noiseProfile = floatArrayOf(0f, 0f),
            flags = 0,
            shadingCols = 0,
            shadingRows = 0,
            shading = null,
        )
        val baos = ByteArrayOutputStream(width * height * 2 + 8192)
        DngFrameExporter.writeDng(baos, hdr, meta, raw16)
        SampleDngCapture(lens.label, baos.toByteArray())
    }.getOrNull()

    // --- Phase 3: GPU / EGL & Active Hardware Encoder Surface Smoke Tests ---

    private fun probeGlAndEncoders(
        cancelled: AtomicBoolean,
        log: (String) -> Unit,
    ): GlCodecProbeResult {
        var glVendor: String? = null
        var glRenderer: String? = null
        var glVersion: String? = null
        var maxTex = 0
        var hasPriority = false
        var hasRecordable = false
        var hasRgba16f = false
        var hasRgb10a2 = false
        var hasYuvTarget = false
        var glErr: String? = null

        val dpy = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        var ctx: EGLContext = EGL14.EGL_NO_CONTEXT
        var pbuf: EGLSurface = EGL14.EGL_NO_SURFACE
        try {
            val ver = IntArray(2)
            if (!EGL14.eglInitialize(dpy, ver, 0, ver, 1)) {
                glErr = "eglInitialize failed"
            } else {
                val eglExts = EGL14.eglQueryString(dpy, EGL14.EGL_EXTENSIONS).orEmpty()
                hasPriority = eglExts.contains("EGL_IMG_context_priority")
                hasRecordable = eglExts.contains("EGL_ANDROID_recordable")

                val cfg = chooseEglConfig(dpy, tenBit = false, recordable = false)
                if (cfg != null) {
                    ctx = EGL14.eglCreateContext(
                        dpy,
                        cfg,
                        EGL14.EGL_NO_CONTEXT,
                        intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 3, EGL14.EGL_NONE),
                        0,
                    )
                    pbuf = EGL14.eglCreatePbufferSurface(
                        dpy,
                        cfg,
                        intArrayOf(EGL14.EGL_WIDTH, 16, EGL14.EGL_HEIGHT, 16, EGL14.EGL_NONE),
                        0,
                    )
                    if (ctx != EGL14.EGL_NO_CONTEXT && pbuf != EGL14.EGL_NO_SURFACE && EGL14.eglMakeCurrent(dpy, pbuf, pbuf, ctx)) {
                        glVendor = GLES30.glGetString(GLES30.GL_VENDOR)
                        glRenderer = GLES30.glGetString(GLES30.GL_RENDERER)
                        glVersion = GLES30.glGetString(GLES30.GL_VERSION)
                        val glExts = GLES30.glGetString(GLES30.GL_EXTENSIONS).orEmpty()
                        hasRgba16f = glExts.contains("GL_EXT_color_buffer_half_float") || glExts.contains("GL_EXT_color_buffer_float")
                        hasYuvTarget = glExts.contains("GL_EXT_YUV_target")
                        hasRgb10a2 = chooseEglConfig(dpy, tenBit = true, recordable = true) != null
                        val maxArr = IntArray(1)
                        GLES30.glGetIntegerv(GLES30.GL_MAX_TEXTURE_SIZE, maxArr, 0)
                        maxTex = maxArr[0]
                    }
                }
            }
        } catch (t: Throwable) {
            glErr = "${t.javaClass.simpleName}: ${t.message}"
        } finally {
            runCatching { EGL14.eglMakeCurrent(dpy, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT) }
            if (pbuf != EGL14.EGL_NO_SURFACE) runCatching { EGL14.eglDestroySurface(dpy, pbuf) }
            if (ctx != EGL14.EGL_NO_CONTEXT) runCatching { EGL14.eglDestroyContext(dpy, ctx) }
            runCatching { EGL14.eglTerminate(dpy) }
        }

        val inventory = collectEncoderInventory()
        val smokeTests = ArrayList<EncoderSmokeResult>()
        val targets = listOf(
            Triple("HEVC 10-bit", MediaFormat.MIMETYPE_VIDEO_HEVC, true),
            Triple("HEVC 8-bit", MediaFormat.MIMETYPE_VIDEO_HEVC, false),
            Triple("H.264 8-bit", MediaFormat.MIMETYPE_VIDEO_AVC, false),
            Triple("AV1 10-bit", MediaFormat.MIMETYPE_VIDEO_AV1, true),
        )
        for ((label, mime, tenBit) in targets) {
            if (cancelled.get()) break
            val hasCodec = inventory.any { it.mime == mime && it.hardwareAccelerated && (!tenBit || it.tenBitSupported) }
            if (!hasCodec && mime == MediaFormat.MIMETYPE_VIDEO_AV1) continue
            val res = runEncoderSmokeTest(label, mime, tenBit, 1920, 1080, log)
            smokeTests.add(res)
            log("Encoder smoke $label: ok=${res.ok}, firstMs=${res.timeToFirstFrameMs}, frames=${res.encodedFrames}, err=${res.error}")
        }

        return GlCodecProbeResult(
            glVendor = glVendor,
            glRenderer = glRenderer,
            glVersion = glVersion,
            supportsContextPriority = hasPriority,
            supportsAndroidRecordable = hasRecordable,
            supportsRgba16fRender = hasRgba16f,
            supportsRgb10A2 = hasRgb10a2,
            supportsExtYuvTarget = hasYuvTarget,
            maxTextureSize = maxTex,
            encoders = inventory,
            smokeTests = smokeTests,
            error = glErr,
        )
    }

    private fun collectEncoderInventory(): List<CodecInventoryEntry> {
        val wantedMimes = setOf(
            MediaFormat.MIMETYPE_VIDEO_HEVC,
            MediaFormat.MIMETYPE_VIDEO_AVC,
            MediaFormat.MIMETYPE_VIDEO_AV1,
        )
        val out = ArrayList<CodecInventoryEntry>()
        val infos = runCatching { MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos }.getOrDefault(emptyArray())
        for (info in infos) {
            if (!info.isEncoder) continue
            for (mime in info.supportedTypes) {
                if (mime !in wantedMimes) continue
                val caps = runCatching { info.getCapabilitiesForType(mime) }.getOrNull() ?: continue
                val vc = caps.videoCapabilities
                val tenBit = when (mime) {
                    MediaFormat.MIMETYPE_VIDEO_HEVC -> caps.profileLevels.any {
                        it.profile == MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10 ||
                            it.profile == MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10HDR10
                    }
                    MediaFormat.MIMETYPE_VIDEO_AV1 -> caps.profileLevels.any {
                        it.profile == MediaCodecInfo.CodecProfileLevel.AV1ProfileMain10 ||
                            it.profile == MediaCodecInfo.CodecProfileLevel.AV1ProfileMain10HDR10
                    }
                    else -> false
                }
                val fps4k = runCatching {
                    if (vc != null && vc.isSizeSupported(3840, 2160)) {
                        vc.getSupportedFrameRatesFor(3840, 2160).upper
                    } else null
                }.getOrNull()
                out.add(
                    CodecInventoryEntry(
                        name = info.name,
                        mime = mime,
                        hardwareAccelerated = info.isHardwareAccelerated,
                        tenBitSupported = tenBit,
                        colorFormats = caps.colorFormats.toList(),
                        maxWidth = vc?.supportedWidths?.upper ?: 0,
                        maxHeight = vc?.supportedHeights?.upper ?: 0,
                        maxFps4k = fps4k,
                        maxBitrateBps = vc?.bitrateRange?.upper ?: 0,
                    ),
                )
            }
        }
        return out.sortedWith(compareBy({ it.mime }, { !it.hardwareAccelerated }, { it.name }))
    }

    private fun runEncoderSmokeTest(
        label: String,
        mime: String,
        tenBit: Boolean,
        width: Int,
        height: Int,
        log: (String) -> Unit,
    ): EncoderSmokeResult {
        var codec: MediaCodec? = null
        var inputSurface: Surface? = null
        var dpy: EGLDisplay = EGL14.EGL_NO_DISPLAY
        var ctx: EGLContext = EGL14.EGL_NO_CONTEXT
        var eglSurf: EGLSurface = EGL14.EGL_NO_SURFACE
        val variant = if (tenBit) "OWN_CONTEXT_10BIT" else "OWN_CONTEXT_8BIT"

        try {
            codec = MediaCodec.createEncoderByType(mime)
            val codecName = codec.name
            val format = MediaFormat.createVideoFormat(mime, width, height).apply {
                setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
                setInteger(MediaFormat.KEY_BIT_RATE, 12_000_000)
                setInteger(MediaFormat.KEY_FRAME_RATE, 24)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
                if (tenBit) {
                    val profile = when (mime) {
                        MediaFormat.MIMETYPE_VIDEO_HEVC -> MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10
                        MediaFormat.MIMETYPE_VIDEO_AV1 -> MediaCodecInfo.CodecProfileLevel.AV1ProfileMain10
                        else -> 0
                    }
                    if (profile != 0) setInteger(MediaFormat.KEY_PROFILE, profile)
                }
            }
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            inputSurface = codec.createInputSurface()
            codec.start()

            dpy = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
            val ver = IntArray(2)
            if (!EGL14.eglInitialize(dpy, ver, 0, ver, 1)) error("eglInitialize failed")
            val cfg = chooseEglConfig(dpy, tenBit = tenBit, recordable = true)
                ?: chooseEglConfig(dpy, tenBit = false, recordable = true)
                ?: error("no recordable EGLConfig")
            ctx = EGL14.eglCreateContext(
                dpy,
                cfg,
                EGL14.EGL_NO_CONTEXT,
                intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 3, EGL14.EGL_NONE),
                0,
            )
            if (ctx == EGL14.EGL_NO_CONTEXT) error("eglCreateContext failed (0x${EGL14.eglGetError().toString(16)})")
            eglSurf = EGL14.eglCreateWindowSurface(dpy, cfg, inputSurface, intArrayOf(EGL14.EGL_NONE), 0)
            if (eglSurf == EGL14.EGL_NO_SURFACE) error("eglCreateWindowSurface failed (0x${EGL14.eglGetError().toString(16)})")
            if (!EGL14.eglMakeCurrent(dpy, eglSurf, eglSurf, ctx)) error("eglMakeCurrent failed")

            val t0 = SystemClock.elapsedRealtime()
            var firstFrameMs: Long? = null
            var encoded = 0
            val info = MediaCodec.BufferInfo()
            val frameStepNs = 41_666_667L

            for (i in 0 until 8) {
                GLES30.glViewport(0, 0, width, height)
                GLES30.glClearColor(0.15f + i * 0.05f, 0.25f, 0.35f, 1f)
                GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT)
                EGLExt.eglPresentationTimeANDROID(dpy, eglSurf, i * frameStepNs)
                EGL14.eglSwapBuffers(dpy, eglSurf)

                val outIdx = codec.dequeueOutputBuffer(info, 25_000L)
                if (outIdx >= 0) {
                    if ((info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0 && info.size > 0) {
                        if (firstFrameMs == null) firstFrameMs = SystemClock.elapsedRealtime() - t0
                        encoded++
                    }
                    codec.releaseOutputBuffer(outIdx, false)
                }
            }
            codec.signalEndOfInputStream()

            val drainDeadline = SystemClock.elapsedRealtime() + 1500L
            while (SystemClock.elapsedRealtime() < drainDeadline) {
                val outIdx = codec.dequeueOutputBuffer(info, 40_000L)
                if (outIdx >= 0) {
                    if ((info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0 && info.size > 0) {
                        if (firstFrameMs == null) firstFrameMs = SystemClock.elapsedRealtime() - t0
                        encoded++
                    }
                    codec.releaseOutputBuffer(outIdx, false)
                    if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) break
                } else if (outIdx == MediaCodec.INFO_TRY_AGAIN_LATER) {
                    if (encoded > 0) break
                }
            }

            return EncoderSmokeResult(
                label = label,
                mime = mime,
                tenBit = tenBit,
                width = width,
                height = height,
                eglVariant = variant,
                ok = encoded > 0,
                timeToFirstFrameMs = firstFrameMs,
                encodedFrames = encoded,
                codecName = codecName,
                error = if (encoded == 0) "no encoded frames output" else null,
            )
        } catch (t: Throwable) {
            log("Encoder smoke $label threw: ${t.message}")
            return EncoderSmokeResult(
                label = label,
                mime = mime,
                tenBit = tenBit,
                width = width,
                height = height,
                eglVariant = variant,
                ok = false,
                error = "${t.javaClass.simpleName}: ${t.message}",
            )
        } finally {
            runCatching {
                if (dpy != EGL14.EGL_NO_DISPLAY) {
                    EGL14.eglMakeCurrent(dpy, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
                    if (eglSurf != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(dpy, eglSurf)
                    if (ctx != EGL14.EGL_NO_CONTEXT) EGL14.eglDestroyContext(dpy, ctx)
                    EGL14.eglTerminate(dpy)
                }
            }
            runCatching { codec?.stop() }
            runCatching { codec?.release() }
            runCatching { inputSurface?.release() }
        }
    }

    private fun chooseEglConfig(dpy: EGLDisplay, tenBit: Boolean, recordable: Boolean): EGLConfig? {
        val attrs = ArrayList<Int>().apply {
            add(EGL14.EGL_RENDERABLE_TYPE); add(EGLExt.EGL_OPENGL_ES3_BIT_KHR)
            add(EGL14.EGL_RED_SIZE); add(if (tenBit) 10 else 8)
            add(EGL14.EGL_GREEN_SIZE); add(if (tenBit) 10 else 8)
            add(EGL14.EGL_BLUE_SIZE); add(if (tenBit) 10 else 8)
            add(EGL14.EGL_ALPHA_SIZE); add(if (tenBit) 2 else 8)
            if (recordable) {
                add(EGL_RECORDABLE_ANDROID); add(1)
            }
            add(EGL14.EGL_NONE)
        }.toIntArray()
        val configs = arrayOfNulls<EGLConfig>(1)
        val num = IntArray(1)
        return if (EGL14.eglChooseConfig(dpy, attrs, 0, configs, 0, 1, num, 0) && num[0] > 0) configs[0] else null
    }

    // --- Phase 4: Audio BOOTTIME & Motion Sensors ---

    @SuppressLint("MissingPermission")
    private fun probeAudioAndMotion(
        oisSamplesOnAnyLens: Boolean,
        cancelled: AtomicBoolean,
        log: (String) -> Unit,
    ): AudioMotionProbeResult {
        val hasAudio = ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED
        val audioProbes = ArrayList<AudioSourceProbe>()

        if (hasAudio && !cancelled.get()) {
            val sources = listOf(
                "UNPROCESSED" to MediaRecorder.AudioSource.UNPROCESSED,
                "CAMCORDER" to MediaRecorder.AudioSource.CAMCORDER,
                "MIC" to MediaRecorder.AudioSource.MIC,
            )
            for ((name, src) in sources) {
                if (cancelled.get()) break
                audioProbes.add(probeSingleAudioSource(name, src))
            }
        }

        // Motion sensors (~550 ms sampling)
        val sm = context.getSystemService(Context.SENSOR_SERVICE) as? SensorManager
        val gyro = sm?.getDefaultSensor(Sensor.TYPE_GYROSCOPE_UNCALIBRATED)
        val accel = sm?.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
        var gyroHz = 0.0
        var accelHz = 0.0
        var gyroClock = "UNKNOWN"

        if (sm != null && (gyro != null || accel != null) && !cancelled.get()) {
            val gyroTs = ArrayList<Long>(256)
            val accelTs = ArrayList<Long>(256)
            val sensorThread = HandlerThread("RawBoyVideo-sensorprobe").apply { start() }
            val sensorHandler = Handler(sensorThread.looper)
            val listener = object : SensorEventListener {
                override fun onSensorChanged(event: SensorEvent) {
                    if (event.sensor.type == Sensor.TYPE_GYROSCOPE_UNCALIBRATED) {
                        synchronized(gyroTs) { gyroTs.add(event.timestamp) }
                    } else if (event.sensor.type == Sensor.TYPE_ACCELEROMETER) {
                        synchronized(accelTs) { accelTs.add(event.timestamp) }
                    }
                }
                override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit
            }
            try {
                gyro?.let { sm.registerListener(listener, it, SensorManager.SENSOR_DELAY_FASTEST, sensorHandler) }
                accel?.let { sm.registerListener(listener, it, SensorManager.SENSOR_DELAY_FASTEST, sensorHandler) }
                Thread.sleep(550L)
            } catch (_: InterruptedException) {
            } finally {
                sm.unregisterListener(listener)
                sensorThread.quitSafely()
            }

            val nowBoottime = SystemClock.elapsedRealtimeNanos()
            val nowMono = System.nanoTime()
            synchronized(gyroTs) {
                if (gyroTs.size >= 4) {
                    val span = (gyroTs.last() - gyroTs.first()) / 1_000_000_000.0
                    if (span > 0.01) gyroHz = (gyroTs.size - 1) / span
                    val last = gyroTs.last()
                    val diffBoot = abs(nowBoottime - last)
                    val diffMono = abs(nowMono - last)
                    gyroClock = when {
                        diffBoot < 2_000_000_000L && diffBoot <= diffMono -> "BOOTTIME"
                        diffMono < 2_000_000_000L -> "MONOTONIC"
                        else -> "OTHER"
                    }
                }
            }
            synchronized(accelTs) {
                if (accelTs.size >= 4) {
                    val span = (accelTs.last() - accelTs.first()) / 1_000_000_000.0
                    if (span > 0.01) accelHz = (accelTs.size - 1) / span
                }
            }
            log(String.format(Locale.ROOT, "Motion probe: gyro=%.1fHz (%s), accel=%.1fHz", gyroHz, gyroClock, accelHz))
        }

        return AudioMotionProbeResult(
            audioPermissionGranted = hasAudio,
            audioSources = audioProbes,
            gyroPresent = gyro != null,
            gyroMeasuredHz = gyroHz,
            gyroClockDomain = gyroClock,
            accelPresent = accel != null,
            accelMeasuredHz = accelHz,
            oisSamplesOnAnyLens = oisSamplesOnAnyLens,
        )
    }

    @SuppressLint("MissingPermission")
    private fun probeSingleAudioSource(name: String, audioSource: Int): AudioSourceProbe {
        val sampleRate = 48_000
        for ((chMask, chCount) in listOf(AudioFormat.CHANNEL_IN_STEREO to 2, AudioFormat.CHANNEL_IN_MONO to 1)) {
            val minBuf = AudioRecord.getMinBufferSize(sampleRate, chMask, AudioFormat.ENCODING_PCM_16BIT)
            if (minBuf <= 0) continue
            var rec: AudioRecord? = null
            try {
                rec = AudioRecord(audioSource, sampleRate, chMask, AudioFormat.ENCODING_PCM_16BIT, max(minBuf * 2, 16384))
                if (rec.state != AudioRecord.STATE_INITIALIZED) continue
                rec.startRecording()
                val pcm = ByteArray(4096)
                var tsOk = false
                var offsetUs: Long? = null
                val ts = AudioTimestamp()
                repeat(4) {
                    rec.read(pcm, 0, pcm.size)
                    if (!tsOk && rec.getTimestamp(ts, AudioTimestamp.TIMEBASE_BOOTTIME) == AudioRecord.SUCCESS && ts.nanoTime > 0L) {
                        val nowBoot = SystemClock.elapsedRealtimeNanos()
                        val audioStartNs = ts.nanoTime - (ts.framePosition * 1_000_000_000L / sampleRate)
                        offsetUs = (audioStartNs - nowBoot) / 1000L
                        tsOk = true
                    }
                }
                return AudioSourceProbe(
                    sourceName = name,
                    opened = true,
                    channels = chCount,
                    sampleRateHz = sampleRate,
                    boottimeTimestampOk = tsOk,
                    offsetToWallBoottimeUs = offsetUs,
                )
            } catch (t: Throwable) {
                if (chCount == 1) {
                    return AudioSourceProbe(sourceName = name, opened = false, error = "${t.javaClass.simpleName}: ${t.message}")
                }
            } finally {
                runCatching { rec?.stop() }
                runCatching { rec?.release() }
            }
        }
        return AudioSourceProbe(sourceName = name, opened = false, error = "init failed")
    }

    // --- Phase 5: Storage Sustained Write (Initial vs Tail) ---

    private fun probeStorage(
        cancelled: AtomicBoolean,
        log: (String) -> Unit,
    ): StorageProbeResult {
        val internalTmp = File(takeStore.takesRoot, ".onboard_bench_128mb.tmp")
        var internalInitial: Double? = null
        var internalTail: Double? = null
        var internalFs: String? = null

        if (!cancelled.get()) {
            val split = benchmarkSplitHalf(internalTmp, totalMb = 128, cancelled = cancelled)
            internalInitial = split?.first
            internalTail = split?.second
            internalFs = split?.third
            log("Internal /data bench: initial=${internalInitial?.let { String.format(Locale.ROOT, "%.1f", it) }}, tail=${internalTail?.let { String.format(Locale.ROOT, "%.1f", it) }}, fs=$internalFs")
        }

        val fuseMbps = if (!cancelled.get()) {
            takeStore.externalTakesRoot?.let { ext ->
                val fuseTmp = File(ext, ".onboard_bench_64mb.tmp")
                runCatching { RawVideoNative.benchmarkWrite(fuseTmp.absolutePath, 64) }
                    .getOrDefault(-1.0).takeIf { it > 0.0 }
            }
        } else null

        val ssdStatus = ssdStore.status()
        val ssdLabel = ssdStatus?.label
        val ssdMbps = ssdStore.measuredMBps
        return StorageProbeResult(
            internalDirectMBps = internalInitial,
            internalTailMBps = internalTail,
            internalFsType = internalFs,
            fuseMBps = fuseMbps,
            ssdLabel = ssdLabel,
            ssdMBps = ssdMbps,
            ssdFsType = null,
        )
    }

    /** Writes [totalMb] MiB in 4 MiB chunks with fsync at half and end to expose SLC cache cliffs. */
    private fun benchmarkSplitHalf(file: File, totalMb: Int, cancelled: AtomicBoolean): Triple<Double, Double, String>? {
        val chunk = ByteArray(4 * 1024 * 1024) { (it and 0xFF).toByte() }
        val halfChunks = max(1, (totalMb / 2) / 4)
        var fsName = "unknown"
        try {
            RandomAccessFile(file, "rw").use { raf ->
                runCatching {
                    val pfd = ParcelFileDescriptor.dup(raf.fd)
                    try {
                        fsName = SsdRules.fileSystemName(RawVideoNative.fileSystemType(pfd.fd))
                    } finally {
                        pfd.close()
                    }
                }
                val t0 = SystemClock.elapsedRealtimeNanos()
                for (i in 0 until halfChunks) {
                    if (cancelled.get()) return null
                    raf.write(chunk)
                }
                raf.fd.sync()
                val t1 = SystemClock.elapsedRealtimeNanos()
                for (i in 0 until halfChunks) {
                    if (cancelled.get()) return null
                    raf.write(chunk)
                }
                raf.fd.sync()
                val t2 = SystemClock.elapsedRealtimeNanos()

                val halfMb = halfChunks * 4.0
                val mbps1 = halfMb / max(0.001, (t1 - t0) / 1_000_000_000.0)
                val mbps2 = halfMb / max(0.001, (t2 - t1) / 1_000_000_000.0)
                return Triple(mbps1, mbps2, fsName)
            }
        } catch (_: Throwable) {
            return null
        } finally {
            runCatching { file.delete() }
        }
    }

    // --- Bundle Writer ---

    private fun writeBundleZip(
        data: OnboardingReportData,
        verdicts: List<VerdictItem>,
        reportText: String,
        logText: String,
        samples: List<SampleDngCapture>,
    ): File {
        val dir = File(context.cacheDir, "reports").apply { mkdirs() }
        val zipFile = File(dir, OnboardingReport.zipFileName(data.identity.model, data.identity.date))
        ZipOutputStream(BufferedOutputStream(FileOutputStream(zipFile))).use { zos ->
            fun putText(name: String, content: String) {
                zos.putNextEntry(ZipEntry(name))
                zos.write(content.toByteArray(Charsets.UTF_8))
                zos.closeEntry()
            }
            putText("report.txt", reportText)
            putText("verdict.txt", OnboardingReport.renderVerdicts(verdicts))
            putText("summary.json", OnboardingReport.renderJson(data))
            putText("probe.log", logText)
            for (s in samples) {
                zos.putNextEntry(ZipEntry("samples/sample_${s.label.lowercase(Locale.ROOT)}.dng"))
                zos.write(s.dngBytes)
                zos.closeEntry()
            }
        }
        return zipFile
    }

    companion object {
        private const val TAG = "RawBoyVideoProbe"
        private const val EGL_RECORDABLE_ANDROID = 0x3142
        private const val MAX_PROBED_LENSES = 4
    }
}
