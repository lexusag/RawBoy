package app.rawboy.video.diagnostics

import org.json.JSONArray
import org.json.JSONObject
import java.util.Locale
import kotlin.math.max
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * Pure data model, analysis helpers, and deterministic formatters for the RawBoy Video phone/chipset
 * onboarding probe.
 *
 * Kept free of Android framework types so every metric, verdict rule, and text/JSON formatter is
 * covered by fast JVM unit tests. Nothing in [OnboardingReportData] identifies the user (no serial
 * numbers, accounts, locations, or file paths).
 */
data class OnboardingReportData(
    val formatVersion: Int = FORMAT_VERSION,
    val identity: DeviceIdentity,
    val topology: List<CameraTopologyEntry> = emptyList(),
    val liveLenses: List<LiveLensProbeResult> = emptyList(),
    val glCodec: GlCodecProbeResult? = null,
    val audioMotion: AudioMotionProbeResult? = null,
    val storage: StorageProbeResult? = null,
    val failures: List<String> = emptyList(),
) {
    companion object {
        const val FORMAT_VERSION = 1
    }
}

/** Static device, SoC, memory, and build identity (zero PII). */
data class DeviceIdentity(
    val appVersion: String,
    val packageName: String,
    val date: String,
    val manufacturer: String,
    val brand: String,
    val model: String,
    val device: String,
    val board: String,
    val hardware: String,
    val display: String,
    val sdkInt: Int,
    val socManufacturer: String?,
    val socModel: String?,
    val totalRamMb: Long,
    val lowRamDevice: Boolean,
    val cpuCores: Int,
    val thermalHeadroomSupported: Boolean,
    val batteryTempC: Float?,
)

/** One RAW output size with its advertised minimum frame duration and stall duration. */
data class RawSizeTiming(
    val width: Int,
    val height: Int,
    val minFrameDurationNs: Long,
    val stallDurationNs: Long,
) {
    val maxFps: Double
        get() = if (minFrameDurationNs > 0L) 1_000_000_000.0 / minFrameDurationNs else 0.0
}

/** One camera ID or physical lens of a logical camera, including cameras skipped by lens discovery. */
data class CameraTopologyEntry(
    val id: String,
    val facing: String,
    val hardwareLevel: String,
    val isLogical: Boolean,
    val physicalIds: List<String> = emptyList(),
    val lensLabel: String? = null,
    val skippedReason: String? = null,
    val focalMm: Float? = null,
    val eqFocalMm: Float? = null,
    val apertureF: Float? = null,
    val activeArray: String? = null,
    val sensorOrientation: Int? = null,
    val cfaPattern: Int? = null,
    val staticBlackLevels: List<Int> = emptyList(),
    val whiteLevel: Int? = null,
    val rawSensorSizes: List<RawSizeTiming> = emptyList(),
    val raw10Sizes: List<RawSizeTiming> = emptyList(),
    val previewSizes: List<String> = emptyList(),
    val hlg10Supported: Boolean = false,
    val aeFpsRanges: List<String> = emptyList(),
    val hasExact24Fps: Boolean = false,
    val hasExact30Fps: Boolean = false,
    val isoRange: String? = null,
    val exposureRangeUs: String? = null,
    val postRawBoostRange: String? = null,
    val aeCompRange: String? = null,
    val aeCompStep: String? = null,
    val oisModes: List<Int> = emptyList(),
    val oisDataModes: List<Int> = emptyList(),
    val shadingMapModes: List<Int> = emptyList(),
    val hasIntrinsics: Boolean = false,
    val hasDistortion: Boolean = false,
    val hasColorMatrices: Boolean = false,
    val hasForwardMatrices: Boolean = false,
    val timestampSource: String = "UNKNOWN",
    val sessionKeys: List<String> = emptyList(),
    val vendorSessionKeyCount: Int = 0,
    val failure: String? = null,
)

/** Per-channel summary statistics of a sampled 16-bit Bayer RAW frame. */
data class PixelChannelStats(
    val sampleCountPerChannel: Int,
    /** 4 CFA channel indices in 2x2 tile order: [0]=(0,0), [1]=(1,0), [2]=(0,1), [3]=(1,1). */
    val minDn: IntArray,
    val p01Dn: IntArray,
    val p50Dn: IntArray,
    val p99Dn: IntArray,
    val maxDn: IntArray,
    val meanDn: DoubleArray,
    val stdDn: DoubleArray,
    /** Fraction of samples at or below the reported black level per channel (catches clipped-at-black HALs). */
    val clippedAtBlackFraction: DoubleArray,
    /** True if the frame's median sits within 4 DN of black across all 4 channels (black-frame HAL bug). */
    val looksBlackFrame: Boolean,
)

/** Measured frame cadence statistics over a short live capture window. */
data class FrameTimingStats(
    val targetFps: Int,
    val frameCount: Int,
    val measuredFps: Double,
    val medianDeltaMs: Double,
    val p95DeltaMs: Double,
    val droppedSlots: Int,
)

/** Optional covered-lens dark-frame measurement for one ISO point. */
data class DarkFrameMeasurement(
    val iso: Int,
    val exposureUs: Long,
    val dynamicBlack: List<Float>,
    val staticBlack: List<Int>,
    val whiteLevel: Int,
    val channelStats: PixelChannelStats,
)

/** Live runtime probe results for one back RAW lens. */
data class LiveLensProbeResult(
    val label: String,
    val cameraId: String,
    val physicalId: String?,
    val rawOnlySupported: Boolean? = null,
    val rawOnlyOk: Boolean = false,
    val rawOnlyFrames: Int = 0,
    val rawOnlyNeutralValid: Boolean = false,
    val rawOnlyShadingPresent: Boolean = false,
    val rawOnlyBlackFrame: Boolean = false,
    val rawOnlyError: String? = null,
    val rawPlusPreviewOk: Boolean = false,
    val rawPlusPreviewFrames: Int = 0,
    val rawPlusPreviewNeutralValid: Boolean = false,
    val rawPlusPreviewShadingPresent: Boolean = false,
    val rawPlusPreviewBlackFrame: Boolean = false,
    val rawPlusPreviewError: String? = null,
    val raw10BusTested: Boolean = false,
    val raw10BusOk: Boolean = false,
    val raw10BusRowStride: Int = 0,
    val raw10BusNonZero: Boolean = false,
    val raw10BusError: String? = null,
    /** 24p with AE on, at the AE target range the app asks for, in the session the app would use. */
    val timing24p: FrameTimingStats? = null,
    val timing30p: FrameTimingStats? = null,
    /** 24p as the app records with manual exposure: AE off, `SENSOR_FRAME_DURATION` 1/24 s, boost 100. */
    val timingManual24p: FrameTimingStats? = null,
    val dynamicBlack: List<Float> = emptyList(),
    val staticBlack: List<Int> = emptyList(),
    val fractionalBlackMaxDiff: Float = 0f,
    val rollingShutterSkewNs: Long? = null,
    val postRawBoostSample: Int? = null,
    /** Classified boost behaviour under +1 EV nudge: BOOST_STAYS_DIGITAL, AE_GAIN_IN_RAW,
     *  MIXED_RAW_AND_BOOST, NO_BOOST_IN_THIS_LIGHT (bright scene: inconclusive), FIXED_100, or UNKNOWN. */
    val evBoostBehavior: String = "UNKNOWN",
    val oisSamplesObserved: Boolean = false,
    val oisSampleCount: Int = 0,
    val pixelStats: PixelChannelStats? = null,
    val darkBaseIso: DarkFrameMeasurement? = null,
    val darkHighIso: DarkFrameMeasurement? = null,
)

/** Static capabilities of one MediaCodec video encoder. */
data class CodecInventoryEntry(
    val name: String,
    val mime: String,
    val hardwareAccelerated: Boolean,
    val tenBitSupported: Boolean,
    val colorFormats: List<Int> = emptyList(),
    val maxWidth: Int = 0,
    val maxHeight: Int = 0,
    val maxFps4k: Double? = null,
    val maxBitrateBps: Int = 0,
)

/** Result of an active EGL -> MediaCodec input-surface smoke test. */
data class EncoderSmokeResult(
    val label: String,
    val mime: String,
    val tenBit: Boolean,
    val width: Int,
    val height: Int,
    val eglVariant: String,
    val ok: Boolean,
    val timeToFirstFrameMs: Long? = null,
    val encodedFrames: Int = 0,
    val codecName: String? = null,
    val error: String? = null,
)

/** GPU / EGL capabilities and active hardware encoder smoke-test outcomes. */
data class GlCodecProbeResult(
    val glVendor: String?,
    val glRenderer: String?,
    val glVersion: String?,
    val supportsContextPriority: Boolean,
    val supportsAndroidRecordable: Boolean,
    val supportsRgba16fRender: Boolean,
    /** An EGL config with 10-bit colour and `EGL_RECORDABLE_ANDROID` exists (what a 10-bit encoder surface needs). */
    val hasRecordable10BitConfig: Boolean,
    val supportsExtYuvTarget: Boolean,
    val maxTextureSize: Int,
    val encoders: List<CodecInventoryEntry> = emptyList(),
    val smokeTests: List<EncoderSmokeResult> = emptyList(),
    val error: String? = null,
)

/** Result of probing one AudioRecord audio source and its BOOTTIME timestamp alignment. */
data class AudioSourceProbe(
    val sourceName: String,
    val opened: Boolean,
    val channels: Int = 0,
    val sampleRateHz: Int = 0,
    val boottimeTimestampOk: Boolean = false,
    val offsetToWallBoottimeUs: Long? = null,
    val error: String? = null,
)

/** Audio capture, gyroscope, accelerometer, and OIS timestamp alignment probe results. */
data class AudioMotionProbeResult(
    val audioPermissionGranted: Boolean,
    val audioSources: List<AudioSourceProbe> = emptyList(),
    val gyroPresent: Boolean = false,
    val gyroMeasuredHz: Double = 0.0,
    val gyroClockDomain: String = "UNKNOWN",
    val accelPresent: Boolean = false,
    val accelMeasuredHz: Double = 0.0,
    val oisSamplesOnAnyLens: Boolean = false,
)

/**
 * Storage sustained write speeds (initial vs tail to detect SLC cache cliffs) and filesystem types. The internal figures
 * are a buffered write with `fsync` after each half, not the native UFS Bench's method, so they are reported apart.
 */
data class StorageProbeResult(
    val internalInitialMBps: Double? = null,
    val internalTailMBps: Double? = null,
    val internalFsType: String? = null,
    val fuseMBps: Double? = null,
    val ssdLabel: String? = null,
    val ssdMBps: Double? = null,
    val ssdFsType: String? = null,
)

enum class VerdictStatus { PASS, WARN, FAIL }

/** One actionable onboarding finding shown in the UI and saved to `verdict.txt`. */
data class VerdictItem(
    val area: String,
    val status: VerdictStatus,
    val summary: String,
    val detail: String,
)

object OnboardingReport {

    /** Sanitizes a device model and date into `rawboy-video-onboard-<model>-<date>.zip`. */
    fun zipFileName(model: String, date: String): String {
        val slug = model.lowercase(Locale.ROOT)
            .replace(Regex("[^a-z0-9]+"), "-")
            .trim('-')
            .ifEmpty { "device" }
        val cleanDate = date.replace(Regex("[^0-9-]"), "").ifEmpty { "unknown" }
        return "rawboy-video-onboard-$slug-$cleanDate.zip"
    }

    /**
     * Computes per-CFA-channel summary statistics on a subsampled grid of a 16-bit Bayer buffer.
     *
     * Samples every [stepPairs] 2x2 Bayer cell (default 8 -> 1/64 of cells, ~48k samples on a 12 MP
     * sensor) so the calculation finishes in a few milliseconds on-device and stays exact for unit tests.
     */
    fun computePixelStats(
        samples: ShortArray,
        width: Int,
        height: Int,
        rowStrideShorts: Int = width,
        blackLevels: FloatArray = floatArrayOf(64f, 64f, 64f, 64f),
        stepPairs: Int = 8,
    ): PixelChannelStats {
        val step = max(1, stepPairs) * 2
        val maxY = (height and 1.inv()) - 1
        val maxX = (width and 1.inv()) - 1
        val buckets = Array(4) { ArrayList<Int>(4096) }
        val sums = DoubleArray(4)
        val clippedCounts = IntArray(4)

        var y = 0
        while (y < maxY) {
            val row0 = y * rowStrideShorts
            val row1 = (y + 1) * rowStrideShorts
            var x = 0
            while (x < maxX) {
                val v0 = samples[row0 + x].toInt() and 0xFFFF
                val v1 = samples[row0 + x + 1].toInt() and 0xFFFF
                val v2 = samples[row1 + x].toInt() and 0xFFFF
                val v3 = samples[row1 + x + 1].toInt() and 0xFFFF
                val vals = intArrayOf(v0, v1, v2, v3)
                for (c in 0 until 4) {
                    val v = vals[c]
                    buckets[c].add(v)
                    sums[c] += v.toDouble()
                    val bl = blackLevels.getOrElse(c) { 0f }
                    if (v.toFloat() <= bl + 0.5f) clippedCounts[c]++
                }
                x += step
            }
            y += step
        }

        val minDn = IntArray(4)
        val p01Dn = IntArray(4)
        val p50Dn = IntArray(4)
        val p99Dn = IntArray(4)
        val maxDn = IntArray(4)
        val meanDn = DoubleArray(4)
        val stdDn = DoubleArray(4)
        val clippedFrac = DoubleArray(4)
        val count = buckets[0].size

        for (c in 0 until 4) {
            val list = buckets[c]
            if (list.isEmpty()) continue
            list.sort()
            val n = list.size
            minDn[c] = list.first()
            maxDn[c] = list.last()
            p01Dn[c] = list[((n - 1) * 0.01).roundToInt().coerceIn(0, n - 1)]
            p50Dn[c] = list[((n - 1) * 0.50).roundToInt().coerceIn(0, n - 1)]
            p99Dn[c] = list[((n - 1) * 0.99).roundToInt().coerceIn(0, n - 1)]
            val mean = sums[c] / n
            meanDn[c] = mean
            var sq = 0.0
            for (v in list) {
                val d = v - mean
                sq += d * d
            }
            stdDn[c] = sqrt(sq / n)
            clippedFrac[c] = clippedCounts[c].toDouble() / n
        }

        val looksBlack = count > 0 && (0 until 4).all { c ->
            val bl = blackLevels.getOrElse(c) { 0f }
            p50Dn[c] <= bl + 4.0f && p99Dn[c] <= bl + 16.0f
        }

        return PixelChannelStats(
            sampleCountPerChannel = count,
            minDn = minDn,
            p01Dn = p01Dn,
            p50Dn = p50Dn,
            p99Dn = p99Dn,
            maxDn = maxDn,
            meanDn = meanDn,
            stdDn = stdDn,
            clippedAtBlackFraction = clippedFrac,
            looksBlackFrame = looksBlack,
        )
    }

    /** Computes actual FPS, median/p95 inter-frame deltas, and dropped-slot count from sensor timestamps. */
    fun computeFrameTiming(timestampsNs: List<Long>, targetFps: Int): FrameTimingStats {
        if (timestampsNs.size < 2) {
            return FrameTimingStats(targetFps, timestampsNs.size, 0.0, 0.0, 0.0, 0)
        }
        val deltasMs = ArrayList<Double>(timestampsNs.size - 1)
        val expectedMs = 1000.0 / max(1, targetFps)
        var dropped = 0
        for (i in 1 until timestampsNs.size) {
            val dMs = (timestampsNs[i] - timestampsNs[i - 1]) / 1_000_000.0
            if (dMs > 0.0) {
                deltasMs.add(dMs)
                if (dMs > expectedMs * 1.55) {
                    dropped += max(1, (dMs / expectedMs).roundToInt() - 1)
                }
            }
        }
        if (deltasMs.isEmpty()) {
            return FrameTimingStats(targetFps, timestampsNs.size, 0.0, 0.0, 0.0, 0)
        }
        deltasMs.sort()
        val spanSec = (timestampsNs.last() - timestampsNs.first()) / 1_000_000_000.0
        val measuredFps = if (spanSec > 0.001) (timestampsNs.size - 1) / spanSec else 0.0
        val median = deltasMs[deltasMs.size / 2]
        val p95 = deltasMs[((deltasMs.size - 1) * 0.95).roundToInt().coerceIn(0, deltasMs.size - 1)]
        return FrameTimingStats(
            targetFps = targetFps,
            frameCount = timestampsNs.size,
            measuredFps = measuredFps,
            medianDeltaMs = median,
            p95DeltaMs = p95,
            droppedSlots = dropped,
        )
    }

    /**
     * Classifies how the HAL distributes a +1 EV exposure compensation nudge between sensor exposure
     * (shutter * ISO) and post-raw digital boost (`POST_RAW_SENSITIVITY_BOOST`).
     */
    fun classifyBoostBehavior(
        baseBoost: Int,
        plusEvBoost: Int,
        baseExpIso: Double,
        plusEvExpIso: Double,
    ): String {
        if (baseExpIso <= 0.0 || plusEvExpIso <= 0.0) return "UNKNOWN"
        if (baseBoost <= 100 && plusEvBoost <= 100) {
            // No boost at either step: the scene was bright enough for AE to add the stop as shutter and ISO, which every
            // phone does. The Pixel 9 Pro (BOOST_STAYS_DIGITAL) read as AE_GAIN_IN_RAW here in daylight: this tells
            // nothing about where its boost goes. Run the probe in dim light (boost over 100) to classify.
            return if (plusEvExpIso / baseExpIso >= 1.25) "NO_BOOST_IN_THIS_LIGHT" else "FIXED_100"
        }
        val boostRatio = plusEvBoost.toDouble() / max(1, baseBoost).toDouble()
        val rawRatio = plusEvExpIso / baseExpIso
        return when {
            boostRatio >= 1.25 && rawRatio < 1.25 -> "BOOST_STAYS_DIGITAL"
            rawRatio >= 1.25 && boostRatio < 1.25 -> "AE_GAIN_IN_RAW"
            boostRatio >= 1.25 && rawRatio >= 1.25 -> "MIXED_RAW_AND_BOOST"
            else -> "UNKNOWN"
        }
    }

    /** Produces actionable pass/warn/fail onboarding verdicts from the collected probe data. */
    fun evaluateVerdicts(data: OnboardingReportData): List<VerdictItem> {
        val out = ArrayList<VerdictItem>()

        // 1. RAW lenses & session 3A behaviour
        val backRawCount = data.topology.count { it.lensLabel != null }
        if (backRawCount == 0 && data.liveLenses.isEmpty()) {
            out.add(
                VerdictItem(
                    area = "RAW Lenses",
                    status = VerdictStatus.FAIL,
                    summary = "No back RAW_SENSOR lenses found",
                    detail = "Camera2 reported no back-facing camera with RAW_SENSOR output.",
                ),
            )
        } else {
            val needPreview = data.liveLenses.filter {
                (!it.rawOnlyOk || !it.rawOnlyNeutralValid || it.rawOnlyBlackFrame) &&
                    it.rawPlusPreviewOk && it.rawPlusPreviewNeutralValid && !it.rawPlusPreviewBlackFrame
            }
            val brokenAll = data.liveLenses.filter {
                (!it.rawOnlyOk || it.rawOnlyBlackFrame) && (!it.rawPlusPreviewOk || it.rawPlusPreviewBlackFrame)
            }
            val healthy = data.liveLenses.filter { it.rawOnlyOk && it.rawOnlyNeutralValid && !it.rawOnlyBlackFrame }
            val noNeutral = data.liveLenses.filter { it !in brokenAll && it !in needPreview && it !in healthy }
            when {
                brokenAll.isNotEmpty() -> out.add(
                    VerdictItem(
                        area = "RAW Session",
                        status = VerdictStatus.FAIL,
                        summary = "RAW stream failed or black on ${brokenAll.joinToString { it.label }}",
                        detail = brokenAll.joinToString("; ") { "${it.label}: ${it.rawPlusPreviewError ?: it.rawOnlyError ?: "black frames"}" },
                    ),
                )
                needPreview.isNotEmpty() -> out.add(
                    VerdictItem(
                        area = "RAW Session",
                        status = VerdictStatus.WARN,
                        summary = "Needs ISP preview stream (${needPreview.joinToString { it.label }})",
                        detail = "RAW-only session lacked 3A neutral/frames; RAW + SurfaceTexture preview succeeded. Add maker to needsPreviewStream.",
                    ),
                )
                noNeutral.isNotEmpty() -> out.add(
                    VerdictItem(
                        area = "RAW Session",
                        status = VerdictStatus.WARN,
                        summary = "No as-shot neutral (${noNeutral.joinToString { it.label }})",
                        detail = "RAW frames came, but neither the RAW-only nor the RAW + preview session reported a usable " +
                            "SENSOR_NEUTRAL_COLOR_POINT; white balance would fall back to the default neutral.",
                    ),
                )
                data.liveLenses.isNotEmpty() -> out.add(
                    VerdictItem(
                        area = "RAW Session",
                        status = VerdictStatus.PASS,
                        summary = "RAW-only 3A healthy on ${data.liveLenses.size} lens(es)",
                        detail = "Valid neutral white balance, shading map, and non-black pixels without an ISP preview target.",
                    ),
                )
            }
        }

        // 2. 24p / 30p cadence
        // Both ways the app records count (AE, and manual exposure); the worst window decides.
        val all24 = data.liveLenses.flatMap { l ->
            listOfNotNull(
                l.timing24p?.let { Triple(l.label, "AE", it) },
                l.timingManual24p?.let { Triple(l.label, "manual", it) },
            )
        }
        if (all24.isNotEmpty()) {
            fun ok(t: FrameTimingStats) = t.measuredFps in 22.0..26.0 && t.droppedSlots <= 1
            val (label, mode, worst) = all24.minWith(
                compareBy<Triple<String, String, FrameTimingStats>> { ok(it.third) }.thenBy { it.third.measuredFps },
            )
            val ok24 = ok(worst)
            out.add(
                VerdictItem(
                    area = "24p Cadence",
                    status = if (ok24) VerdictStatus.PASS else VerdictStatus.WARN,
                    summary = String.format(
                        Locale.ROOT,
                        "%.1f fps (p95 %.1f ms, drops %d; %s %s)",
                        worst.measuredFps,
                        worst.p95DeltaMs,
                        worst.droppedSlots,
                        label,
                        mode,
                    ),
                    detail = if (ok24) {
                        "Steady 24 fps sensor delivery with AE and with manual exposure."
                    } else if (mode == "manual") {
                        "Manual 24p (AE off, SENSOR_FRAME_DURATION 1/24 s) drifted or dropped slots."
                    } else {
                        "24p with AE drifted or dropped slots; check the AE FPS range."
                    },
                ),
            )
        }

        // 3. Fractional black & black-clipping quirks (OnePlus-class)
        val fracLenses = data.liveLenses.filter { it.fractionalBlackMaxDiff >= 0.25f }
        val clippedLenses = data.liveLenses.filter { l ->
            val ps = l.darkBaseIso?.channelStats ?: l.pixelStats
            ps != null && ps.clippedAtBlackFraction.any { it > 0.35 }
        }
        if (fracLenses.isNotEmpty() || clippedLenses.isNotEmpty()) {
            out.add(
                VerdictItem(
                    area = "Sensor Black",
                    status = VerdictStatus.WARN,
                    summary = "Black-level quirk detected",
                    detail = buildString {
                        if (fracLenses.isNotEmpty()) {
                            append("Fractional dynamic black diff on ${fracLenses.joinToString { it.label }} (consider exactBlack=true). ")
                        }
                        if (clippedLenses.isNotEmpty()) {
                            append("High pixel clipping at black on ${clippedLenses.joinToString { it.label }} (consider blackPedestal).")
                        }
                    }.trim(),
                ),
            )
        }

        // 4. Hardware video encoders (EGL surface smoke tests)
        val gl = data.glCodec
        if (gl != null) {
            val hevc10 = gl.smokeTests.firstOrNull { it.mime == "video/hevc" && it.tenBit }
            val hevc8 = gl.smokeTests.firstOrNull { it.mime == "video/hevc" && !it.tenBit }
            val avc = gl.smokeTests.firstOrNull { it.mime == "video/avc" }
            when {
                hevc10?.ok == true -> out.add(
                    VerdictItem(
                        area = "HW Encoder",
                        status = VerdictStatus.PASS,
                        summary = "10-bit HEVC ready (${hevc10.eglVariant}, ${hevc10.timeToFirstFrameMs ?: 0} ms)",
                        detail = "Live Apple Log 10-bit HEVC surface encoding verified on ${hevc10.codecName ?: "HW HEVC"}.",
                    ),
                )
                hevc8?.ok == true || avc?.ok == true -> {
                    val working = if (hevc8?.ok == true) hevc8 else avc!!
                    out.add(
                        VerdictItem(
                            area = "HW Encoder",
                            status = VerdictStatus.WARN,
                            summary = "8-bit ${working.label} only (${working.eglVariant})",
                            detail = "10-bit HEVC failed (${hevc10?.error ?: "unavailable"}); 8-bit fallback works.",
                        ),
                    )
                }
                gl.smokeTests.isNotEmpty() -> out.add(
                    VerdictItem(
                        area = "HW Encoder",
                        status = VerdictStatus.FAIL,
                        summary = "All hardware encoder surface tests failed",
                        detail = gl.smokeTests.joinToString("; ") { "${it.label}: ${it.error ?: "failed"}" },
                    ),
                )
            }
        }

        // 5. Audio & Motion clock alignment
        val am = data.audioMotion
        if (am != null) {
            val workingAudio = am.audioSources.firstOrNull { it.opened && it.boottimeTimestampOk }
            val realtimeCam = data.topology.any { it.lensLabel != null && it.timestampSource == "REALTIME" }
            when {
                !am.audioPermissionGranted -> out.add(
                    VerdictItem(
                        area = "Audio Sync",
                        status = VerdictStatus.WARN,
                        summary = "Mic permission not granted",
                        detail = "Grant microphone permission to verify UNPROCESSED audio and BOOTTIME A/V sync.",
                    ),
                )
                workingAudio != null && realtimeCam -> out.add(
                    VerdictItem(
                        area = "Audio Sync",
                        status = VerdictStatus.PASS,
                        summary = "${workingAudio.sourceName} ${workingAudio.channels}ch · BOOTTIME OK",
                        detail = "Camera SENSOR_TIMESTAMP and AudioRecord both support CLOCK_BOOTTIME.",
                    ),
                )
                workingAudio != null -> out.add(
                    VerdictItem(
                        area = "Audio Sync",
                        status = VerdictStatus.WARN,
                        summary = "${workingAudio.sourceName} OK, camera clock not REALTIME",
                        detail = "Sensor timestamp source is UNKNOWN; A/V sync will rely on wall-clock fallback.",
                    ),
                )
                else -> out.add(
                    VerdictItem(
                        area = "Audio Sync",
                        status = VerdictStatus.FAIL,
                        summary = "AudioRecord BOOTTIME timestamp unavailable",
                        detail = am.audioSources.joinToString("; ") { "${it.sourceName}: ${it.error ?: "no timestamp"}" },
                    ),
                )
            }

            if (am.gyroPresent) {
                val gyroGood = am.gyroMeasuredHz >= 100.0
                out.add(
                    VerdictItem(
                        area = "Motion / OIS",
                        status = if (gyroGood) VerdictStatus.PASS else VerdictStatus.WARN,
                        summary = String.format(
                            Locale.ROOT,
                            "Gyro %.0f Hz (%s) · OIS samples: %s",
                            am.gyroMeasuredHz,
                            am.gyroClockDomain,
                            if (am.oisSamplesOnAnyLens) "yes" else "none",
                        ),
                        detail = if (am.oisSamplesOnAnyLens) {
                            "Gyro and hardware OIS samples available for post-stabilization."
                        } else {
                            "No OIS shift samples observed; Stabilizer will use OpticalModel when OIS is on."
                        },
                    ),
                )
            }
        }

        // 6. Storage throughput
        val st = data.storage
        if (st?.internalInitialMBps != null) {
            val sustained = st.internalTailMBps ?: st.internalInitialMBps
            val (status, summary) = when {
                sustained >= 260.0 -> VerdictStatus.PASS to String.format(Locale.ROOT, "%.0f MB/s tail — 4K L10 & P10 ready", sustained)
                sustained >= 145.0 -> VerdictStatus.PASS to String.format(Locale.ROOT, "%.0f MB/s tail — 4K L10 ready", sustained)
                sustained >= 80.0 -> VerdictStatus.WARN to String.format(Locale.ROOT, "%.0f MB/s tail — 4K C8/W10 or 2K L10", sustained)
                else -> VerdictStatus.FAIL to String.format(Locale.ROOT, "%.0f MB/s tail — 2K Crop or Log HEVC only", sustained)
            }
            out.add(
                VerdictItem(
                    area = "Storage (/data)",
                    status = status,
                    summary = summary,
                    detail = buildString {
                        append(String.format(Locale.ROOT, "Initial %.0f MB/s, tail %.0f MB/s", st.internalInitialMBps, sustained))
                        st.internalFsType?.let { append(" ($it)") }
                        st.fuseMBps?.let { append(String.format(Locale.ROOT, ", FUSE %.0f MB/s", it)) }
                        st.ssdMBps?.let { append(String.format(Locale.ROOT, ", SSD %.0f MB/s (%s)", it, st.ssdFsType ?: "?")) }
                    },
                ),
            )
        }

        return out
    }

    /** Renders a compact, human-readable verdict sheet (`verdict.txt`). */
    fun renderVerdicts(verdicts: List<VerdictItem>): String = buildString {
        appendLine("RawBoy Video Onboarding Verdict")
        appendLine("===============================")
        for (v in verdicts) {
            appendLine("[${v.status.name}] ${v.area}: ${v.summary}")
            appendLine("       ${v.detail}")
        }
    }

    /**
     * Renders the deterministic, fixed-order `key: value` onboarding report (`report.txt`) using
     * [Locale.ROOT] so reports from different phones diff cleanly.
     */
    fun renderText(data: OnboardingReportData): String = buildString {
        val id = data.identity
        appendLine("format: ${data.formatVersion}")
        appendLine("kind: rawboy-video-onboarding")
        appendLine("app: ${id.appVersion} (${id.packageName})")
        appendLine("date: ${id.date}")
        appendLine()

        appendLine("[device]")
        appendLine("manufacturer: ${id.manufacturer}")
        appendLine("brand: ${id.brand}")
        appendLine("model: ${id.model}")
        appendLine("device: ${id.device}")
        appendLine("board: ${id.board}")
        appendLine("hardware: ${id.hardware}")
        appendLine("display: ${id.display}")
        appendLine("sdk: ${id.sdkInt}")
        appendLine("soc_manufacturer: ${id.socManufacturer ?: "none"}")
        appendLine("soc_model: ${id.socModel ?: "none"}")
        appendLine("ram_mb: ${id.totalRamMb}")
        appendLine("low_ram: ${id.lowRamDevice}")
        appendLine("cpu_cores: ${id.cpuCores}")
        appendLine("thermal_headroom_api: ${id.thermalHeadroomSupported}")
        appendLine("battery_temp_c: ${id.batteryTempC?.let { String.format(Locale.ROOT, "%.1f", it) } ?: "unknown"}")
        appendLine()

        val verdicts = evaluateVerdicts(data)
        if (verdicts.isNotEmpty()) {
            appendLine("[verdicts]")
            for (v in verdicts) {
                appendLine("${v.area.lowercase(Locale.ROOT).replace(Regex("[^a-z0-9]+"), "_")}: ${v.status.name} | ${v.summary}")
            }
            appendLine()
        }

        appendLine("[cameras]")
        appendLine("count: ${data.topology.size}")
        for (c in data.topology) {
            appendLine("camera.${c.id}.facing: ${c.facing}")
            appendLine("camera.${c.id}.level: ${c.hardwareLevel}")
            appendLine("camera.${c.id}.logical: ${c.isLogical}")
            if (c.physicalIds.isNotEmpty()) {
                appendLine("camera.${c.id}.physical_ids: ${c.physicalIds.joinToString(",")}")
            }
            c.lensLabel?.let { appendLine("camera.${c.id}.lens_label: $it") }
            c.skippedReason?.let { appendLine("camera.${c.id}.skipped: $it") }
            c.failure?.let { appendLine("camera.${c.id}.failure: $it") }
            if (c.focalMm != null) {
                appendLine(
                    String.format(
                        Locale.ROOT,
                        "camera.%s.optics: %.2fmm (%.1fmm eq) f/%.2f",
                        c.id,
                        c.focalMm,
                        c.eqFocalMm ?: 0f,
                        c.apertureF ?: 0f,
                    ),
                )
            }
            c.activeArray?.let { appendLine("camera.${c.id}.active_array: $it") }
            c.sensorOrientation?.let { appendLine("camera.${c.id}.orientation: $it") }
            c.cfaPattern?.let { appendLine("camera.${c.id}.cfa: $it") }
            if (c.staticBlackLevels.isNotEmpty()) {
                appendLine("camera.${c.id}.static_black: ${c.staticBlackLevels.joinToString(",")}")
            }
            c.whiteLevel?.let { appendLine("camera.${c.id}.white_level: $it") }
            if (c.rawSensorSizes.isNotEmpty()) {
                appendLine(
                    "camera.${c.id}.raw_sensor: " + c.rawSensorSizes.joinToString("; ") {
                        String.format(
                            Locale.ROOT,
                            "%dx%d@%.1ffps(min=%dms,stall=%dms)",
                            it.width,
                            it.height,
                            it.maxFps,
                            it.minFrameDurationNs / 1_000_000L,
                            it.stallDurationNs / 1_000_000L,
                        )
                    },
                )
            }
            if (c.raw10Sizes.isNotEmpty()) {
                appendLine(
                    "camera.${c.id}.raw10: " + c.raw10Sizes.joinToString("; ") {
                        String.format(Locale.ROOT, "%dx%d@%.1ffps", it.width, it.height, it.maxFps)
                    },
                )
            }
            if (c.previewSizes.isNotEmpty()) {
                appendLine("camera.${c.id}.preview_sizes: ${c.previewSizes.take(6).joinToString(",")}")
            }
            appendLine("camera.${c.id}.hlg10: ${c.hlg10Supported}")
            if (c.aeFpsRanges.isNotEmpty()) {
                appendLine("camera.${c.id}.ae_fps_ranges: ${c.aeFpsRanges.joinToString(",")} (exact24=${c.hasExact24Fps},exact30=${c.hasExact30Fps})")
            }
            c.isoRange?.let { appendLine("camera.${c.id}.iso_range: $it") }
            c.exposureRangeUs?.let { appendLine("camera.${c.id}.exposure_us: $it") }
            c.postRawBoostRange?.let { appendLine("camera.${c.id}.post_raw_boost: $it") }
            c.aeCompRange?.let { appendLine("camera.${c.id}.ae_comp: $it (step=${c.aeCompStep ?: "?"})") }
            appendLine("camera.${c.id}.ois_modes: ${c.oisModes.joinToString(",")}")
            appendLine("camera.${c.id}.ois_data_modes: ${c.oisDataModes.joinToString(",")}")
            appendLine("camera.${c.id}.shading_modes: ${c.shadingMapModes.joinToString(",")}")
            appendLine("camera.${c.id}.calibration_flags: intrinsics=${c.hasIntrinsics},distortion=${c.hasDistortion},colorMat=${c.hasColorMatrices},fwdMat=${c.hasForwardMatrices}")
            appendLine("camera.${c.id}.timestamp_source: ${c.timestampSource}")
            appendLine("camera.${c.id}.session_keys: ${c.sessionKeys.joinToString(",")} (+${c.vendorSessionKeyCount} vendor)")
        }
        appendLine()

        if (data.liveLenses.isNotEmpty()) {
            appendLine("[live_camera_probes]")
            for (l in data.liveLenses) {
                val idStr = if (l.physicalId != null) "${l.cameraId}/${l.physicalId}" else l.cameraId
                val p = "lens.${l.label}"
                appendLine("$p.id: $idStr")
                appendLine(
                    "$p.raw_only: supported=${l.rawOnlySupported},ok=${l.rawOnlyOk},frames=${l.rawOnlyFrames}," +
                        "neutral=${l.rawOnlyNeutralValid},shading=${l.rawOnlyShadingPresent},blackFrame=${l.rawOnlyBlackFrame}" +
                        (l.rawOnlyError?.let { ",err=$it" } ?: ""),
                )
                appendLine(
                    "$p.raw_plus_preview: ok=${l.rawPlusPreviewOk},frames=${l.rawPlusPreviewFrames}," +
                        "neutral=${l.rawPlusPreviewNeutralValid},shading=${l.rawPlusPreviewShadingPresent},blackFrame=${l.rawPlusPreviewBlackFrame}" +
                        (l.rawPlusPreviewError?.let { ",err=$it" } ?: ""),
                )
                if (l.raw10BusTested) {
                    appendLine(
                        "$p.raw10_bus: ok=${l.raw10BusOk},stride=${l.raw10BusRowStride},nonZero=${l.raw10BusNonZero}" +
                            (l.raw10BusError?.let { ",err=$it" } ?: ""),
                    )
                }
                l.timing24p?.let { appendLine("$p.timing_24p: ${formatTiming(it)}") }
                l.timing30p?.let { appendLine("$p.timing_30p: ${formatTiming(it)}") }
                l.timingManual24p?.let { appendLine("$p.timing_manual_24p: ${formatTiming(it)}") }
                if (l.dynamicBlack.isNotEmpty()) {
                    appendLine(
                        "$p.black: dynamic=[${l.dynamicBlack.joinToString(",") { String.format(Locale.ROOT, "%.2f", it) }}]," +
                            "static=[${l.staticBlack.joinToString(",")}],maxFracDiff=${String.format(Locale.ROOT, "%.2f", l.fractionalBlackMaxDiff)}",
                    )
                }
                l.rollingShutterSkewNs?.let { appendLine(String.format(Locale.ROOT, "%s.rolling_shutter_ms: %.2f", p, it / 1_000_000.0)) }
                l.postRawBoostSample?.let { appendLine("$p.post_raw_boost_sample: $it") }
                appendLine("$p.ev_boost_behavior: ${l.evBoostBehavior}")
                appendLine("$p.ois_samples: observed=${l.oisSamplesObserved},count=${l.oisSampleCount}")
                l.pixelStats?.let { appendLine("$p.pixel_stats: ${formatPixelStats(it)}") }
                l.darkBaseIso?.let { appendLine("$p.dark_base_iso: ${formatDark(it)}") }
                l.darkHighIso?.let { appendLine("$p.dark_high_iso: ${formatDark(it)}") }
            }
            appendLine()
        }

        data.glCodec?.let { gl ->
            appendLine("[gl_and_codecs]")
            appendLine("gl.vendor: ${gl.glVendor ?: "unknown"}")
            appendLine("gl.renderer: ${gl.glRenderer ?: "unknown"}")
            appendLine("gl.version: ${gl.glVersion ?: "unknown"}")
            appendLine("gl.max_texture: ${gl.maxTextureSize}")
            appendLine(
                "egl.caps: contextPriority=${gl.supportsContextPriority},recordable=${gl.supportsAndroidRecordable}," +
                    "rgba16f=${gl.supportsRgba16fRender},recordable10bit=${gl.hasRecordable10BitConfig},yuvTarget=${gl.supportsExtYuvTarget}",
            )
            gl.error?.let { appendLine("gl.error: $it") }
            for ((i, e) in gl.encoders.withIndex()) {
                appendLine(
                    "encoder.$i: ${e.name} | mime=${e.mime} | hw=${e.hardwareAccelerated} | 10bit=${e.tenBitSupported} | " +
                        "max=${e.maxWidth}x${e.maxHeight} | 4kFps=${e.maxFps4k?.let { String.format(Locale.ROOT, "%.1f", it) } ?: "n/a"} | " +
                        "maxBitrateMbps=${String.format(Locale.ROOT, "%.1f", e.maxBitrateBps / 1_000_000.0)}",
                )
            }
            for ((i, s) in gl.smokeTests.withIndex()) {
                appendLine(
                    "smoke.$i: ${s.label} (${s.width}x${s.height}, ${s.eglVariant}) | ok=${s.ok} | " +
                        "firstFrameMs=${s.timeToFirstFrameMs ?: -1} | frames=${s.encodedFrames} | codec=${s.codecName ?: "none"}" +
                        (s.error?.let { " | err=$it" } ?: ""),
                )
            }
            appendLine()
        }

        data.audioMotion?.let { am ->
            appendLine("[audio_and_motion]")
            appendLine("audio.permission: ${am.audioPermissionGranted}")
            for (a in am.audioSources) {
                appendLine(
                    "audio.${a.sourceName}: opened=${a.opened},ch=${a.channels},rate=${a.sampleRateHz}," +
                        "boottimeOk=${a.boottimeTimestampOk},offsetUs=${a.offsetToWallBoottimeUs ?: "n/a"}" +
                        (a.error?.let { ",err=$it" } ?: ""),
                )
            }
            appendLine(String.format(Locale.ROOT, "motion.gyro: present=%b,hz=%.1f,clock=%s", am.gyroPresent, am.gyroMeasuredHz, am.gyroClockDomain))
            appendLine(String.format(Locale.ROOT, "motion.accel: present=%b,hz=%.1f", am.accelPresent, am.accelMeasuredHz))
            appendLine("motion.ois_samples_any_lens: ${am.oisSamplesOnAnyLens}")
            appendLine()
        }

        data.storage?.let { st ->
            appendLine("[storage]")
            st.internalInitialMBps?.let { appendLine(String.format(Locale.ROOT, "internal.initial_mbps: %.1f", it)) }
            st.internalTailMBps?.let { appendLine(String.format(Locale.ROOT, "internal.tail_mbps: %.1f", it)) }
            st.internalFsType?.let { appendLine("internal.fs: $it") }
            st.fuseMBps?.let { appendLine(String.format(Locale.ROOT, "external.fuse_mbps: %.1f", it)) }
            st.ssdLabel?.let { appendLine("ssd.label: $it") }
            st.ssdMBps?.let { appendLine(String.format(Locale.ROOT, "ssd.mbps: %.1f", it)) }
            st.ssdFsType?.let { appendLine("ssd.fs: $it") }
            appendLine()
        }

        if (data.failures.isNotEmpty()) {
            appendLine("[failures]")
            for (f in data.failures) appendLine("failure: $f")
        }
    }

    /** Renders a structured machine-readable JSON representation (`summary.json`). */
    fun renderJson(data: OnboardingReportData): String {
        val root = JSONObject()
        root.put("formatVersion", data.formatVersion)
        root.put("identity", JSONObject().apply {
            val id = data.identity
            put("appVersion", id.appVersion)
            put("packageName", id.packageName)
            put("date", id.date)
            put("manufacturer", id.manufacturer)
            put("brand", id.brand)
            put("model", id.model)
            put("device", id.device)
            put("board", id.board)
            put("hardware", id.hardware)
            put("display", id.display)
            put("sdkInt", id.sdkInt)
            put("socManufacturer", id.socManufacturer ?: JSONObject.NULL)
            put("socModel", id.socModel ?: JSONObject.NULL)
            put("totalRamMb", id.totalRamMb)
            put("lowRamDevice", id.lowRamDevice)
            put("cpuCores", id.cpuCores)
            put("thermalHeadroomSupported", id.thermalHeadroomSupported)
            put("batteryTempC", id.batteryTempC?.toDouble() ?: JSONObject.NULL)
        })

        root.put("verdicts", JSONArray().apply {
            for (v in evaluateVerdicts(data)) {
                put(JSONObject().apply {
                    put("area", v.area)
                    put("status", v.status.name)
                    put("summary", v.summary)
                    put("detail", v.detail)
                })
            }
        })

        root.put("topology", JSONArray().apply {
            for (c in data.topology) {
                put(JSONObject().apply {
                    put("id", c.id)
                    put("facing", c.facing)
                    put("hardwareLevel", c.hardwareLevel)
                    put("isLogical", c.isLogical)
                    put("physicalIds", JSONArray(c.physicalIds))
                    put("lensLabel", c.lensLabel ?: JSONObject.NULL)
                    put("skippedReason", c.skippedReason ?: JSONObject.NULL)
                    put("focalMm", c.focalMm?.toDouble() ?: JSONObject.NULL)
                    put("eqFocalMm", c.eqFocalMm?.toDouble() ?: JSONObject.NULL)
                    put("apertureF", c.apertureF?.toDouble() ?: JSONObject.NULL)
                    put("activeArray", c.activeArray ?: JSONObject.NULL)
                    put("sensorOrientation", c.sensorOrientation ?: JSONObject.NULL)
                    put("cfaPattern", c.cfaPattern ?: JSONObject.NULL)
                    put("staticBlackLevels", JSONArray(c.staticBlackLevels))
                    put("whiteLevel", c.whiteLevel ?: JSONObject.NULL)
                    put("hlg10Supported", c.hlg10Supported)
                    put("hasExact24Fps", c.hasExact24Fps)
                    put("hasExact30Fps", c.hasExact30Fps)
                    put("timestampSource", c.timestampSource)
                    put("vendorSessionKeyCount", c.vendorSessionKeyCount)
                })
            }
        })

        root.put("liveLenses", JSONArray().apply {
            for (l in data.liveLenses) {
                put(JSONObject().apply {
                    put("label", l.label)
                    put("cameraId", l.cameraId)
                    put("physicalId", l.physicalId ?: JSONObject.NULL)
                    put("rawOnlyOk", l.rawOnlyOk)
                    put("rawOnlyNeutralValid", l.rawOnlyNeutralValid)
                    put("rawOnlyShadingPresent", l.rawOnlyShadingPresent)
                    put("rawOnlyBlackFrame", l.rawOnlyBlackFrame)
                    put("rawPlusPreviewOk", l.rawPlusPreviewOk)
                    put("rawPlusPreviewNeutralValid", l.rawPlusPreviewNeutralValid)
                    put("rawPlusPreviewBlackFrame", l.rawPlusPreviewBlackFrame)
                    put("raw10BusTested", l.raw10BusTested)
                    put("raw10BusOk", l.raw10BusOk)
                    put("fractionalBlackMaxDiff", l.fractionalBlackMaxDiff.toDouble())
                    put("evBoostBehavior", l.evBoostBehavior)
                    put("oisSamplesObserved", l.oisSamplesObserved)
                    put("oisSampleCount", l.oisSampleCount)
                    l.timing24p?.let { t ->
                        put("timing24p", JSONObject().apply {
                            put("measuredFps", t.measuredFps)
                            put("p95DeltaMs", t.p95DeltaMs)
                            put("droppedSlots", t.droppedSlots)
                        })
                    }
                    l.timing30p?.let { t ->
                        put("timing30p", JSONObject().apply {
                            put("measuredFps", t.measuredFps)
                            put("p95DeltaMs", t.p95DeltaMs)
                            put("droppedSlots", t.droppedSlots)
                        })
                    }
                    l.timingManual24p?.let { t ->
                        put("timingManual24p", JSONObject().apply {
                            put("measuredFps", t.measuredFps)
                            put("p95DeltaMs", t.p95DeltaMs)
                            put("droppedSlots", t.droppedSlots)
                        })
                    }
                    l.darkBaseIso?.let { d ->
                        put("darkBaseIso", JSONObject().apply {
                            put("iso", d.iso)
                            put("exposureUs", d.exposureUs)
                            put("meanDn", JSONArray(d.channelStats.meanDn.toList()))
                            put("stdDn", JSONArray(d.channelStats.stdDn.toList()))
                            put("clippedAtBlackFraction", JSONArray(d.channelStats.clippedAtBlackFraction.toList()))
                        })
                    }
                    l.darkHighIso?.let { d ->
                        put("darkHighIso", JSONObject().apply {
                            put("iso", d.iso)
                            put("exposureUs", d.exposureUs)
                            put("meanDn", JSONArray(d.channelStats.meanDn.toList()))
                            put("stdDn", JSONArray(d.channelStats.stdDn.toList()))
                            put("clippedAtBlackFraction", JSONArray(d.channelStats.clippedAtBlackFraction.toList()))
                        })
                    }
                })
            }
        })

        data.glCodec?.let { gl ->
            root.put("glCodec", JSONObject().apply {
                put("glVendor", gl.glVendor ?: JSONObject.NULL)
                put("glRenderer", gl.glRenderer ?: JSONObject.NULL)
                put("glVersion", gl.glVersion ?: JSONObject.NULL)
                put("supportsContextPriority", gl.supportsContextPriority)
                put("supportsAndroidRecordable", gl.supportsAndroidRecordable)
                put("supportsRgba16fRender", gl.supportsRgba16fRender)
                put("hasRecordable10BitConfig", gl.hasRecordable10BitConfig)
                put("supportsExtYuvTarget", gl.supportsExtYuvTarget)
                put("maxTextureSize", gl.maxTextureSize)
                put("smokeTests", JSONArray().apply {
                    for (s in gl.smokeTests) {
                        put(JSONObject().apply {
                            put("label", s.label)
                            put("mime", s.mime)
                            put("tenBit", s.tenBit)
                            put("eglVariant", s.eglVariant)
                            put("ok", s.ok)
                            put("timeToFirstFrameMs", s.timeToFirstFrameMs ?: JSONObject.NULL)
                            put("encodedFrames", s.encodedFrames)
                            put("codecName", s.codecName ?: JSONObject.NULL)
                            put("error", s.error ?: JSONObject.NULL)
                        })
                    }
                })
            })
        }

        data.audioMotion?.let { am ->
            root.put("audioMotion", JSONObject().apply {
                put("audioPermissionGranted", am.audioPermissionGranted)
                put("gyroPresent", am.gyroPresent)
                put("gyroMeasuredHz", am.gyroMeasuredHz)
                put("gyroClockDomain", am.gyroClockDomain)
                put("accelPresent", am.accelPresent)
                put("accelMeasuredHz", am.accelMeasuredHz)
                put("oisSamplesOnAnyLens", am.oisSamplesOnAnyLens)
            })
        }

        data.storage?.let { st ->
            root.put("storage", JSONObject().apply {
                put("internalInitialMBps", st.internalInitialMBps ?: JSONObject.NULL)
                put("internalTailMBps", st.internalTailMBps ?: JSONObject.NULL)
                put("internalFsType", st.internalFsType ?: JSONObject.NULL)
                put("fuseMBps", st.fuseMBps ?: JSONObject.NULL)
                put("ssdLabel", st.ssdLabel ?: JSONObject.NULL)
                put("ssdMBps", st.ssdMBps ?: JSONObject.NULL)
                put("ssdFsType", st.ssdFsType ?: JSONObject.NULL)
            })
        }

        root.put("failures", JSONArray(data.failures))
        return root.toString(2)
    }

    private fun formatTiming(t: FrameTimingStats): String =
        String.format(
            Locale.ROOT,
            "%.2f fps (n=%d, med=%.2fms, p95=%.2fms, drops=%d)",
            t.measuredFps,
            t.frameCount,
            t.medianDeltaMs,
            t.p95DeltaMs,
            t.droppedSlots,
        )

    private fun formatPixelStats(s: PixelChannelStats): String = buildString {
        append("n=${s.sampleCountPerChannel},blackFrame=${s.looksBlackFrame},")
        append("p50=[${s.p50Dn.joinToString(",")}],")
        append("p99=[${s.p99Dn.joinToString(",")}],")
        append("max=[${s.maxDn.joinToString(",")}],")
        append("clipAtBlack=[${s.clippedAtBlackFraction.joinToString(",") { String.format(Locale.ROOT, "%.2f", it) }}]")
    }

    private fun formatDark(d: DarkFrameMeasurement): String =
        String.format(
            Locale.ROOT,
            "iso=%d,exp=%dus,mean=[%s],std=[%s],clip=[%s]",
            d.iso,
            d.exposureUs,
            d.channelStats.meanDn.joinToString(",") { String.format(Locale.ROOT, "%.2f", it) },
            d.channelStats.stdDn.joinToString(",") { String.format(Locale.ROOT, "%.2f", it) },
            d.channelStats.clippedAtBlackFraction.joinToString(",") { String.format(Locale.ROOT, "%.2f", it) },
        )
}
