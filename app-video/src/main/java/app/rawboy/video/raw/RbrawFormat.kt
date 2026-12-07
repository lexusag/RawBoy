package app.rawboy.video.raw

import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.roundToLong

/**
 * Pure format, framing, shutter-angle, bandwidth, and A/V sync math for RawBoy Video.
 * Kept free of Android framework dependencies so every rule is unit-tested on the JVM.
 */
object RbrawFormat {
    const val TARGET_FPS = 24
    const val FRAME_DURATION_24_NS = 41_666_667L // 1e9 / 24
    const val MAX_RING_BYTES = 260L * 1024L * 1024L // ~260 MB default native ring cap
    const val HIGH_RAM_RING_BYTES = 384L * 1024L * 1024L // ~384 MB on 12-16 GB phones (~60 LOSSLESS10 4K slots = 2.5 s)
    const val LOW_RAM_RING_BYTES = 200L * 1024L * 1024L

    /** Picks a native ring RAM budget scaled to total physical device RAM. */
    fun ringBudgetForTotalRam(totalRamBytes: Long): Long = when {
        totalRamBytes >= 10L * 1024L * 1024L * 1024L -> HIGH_RAM_RING_BYTES
        totalRamBytes >= 7L * 1024L * 1024L * 1024L -> MAX_RING_BYTES
        else -> LOW_RAM_RING_BYTES
    }

    enum class CropPreset(val label: String, val shortLabel: String, val aspect: Float) {
        UHD_4K_16_9("4K 16:9", "4K", 16f / 9f),
        SCOPE_239("2.39:1 Scope", "2.39", 2.39f),
        OPEN_GATE("Open Gate 4:3", "4:3", 4f / 3f),
        CROP_2K_2X("2K 2× Crop", "2K", 16f / 9f),
    }

    /** Recording frame rates. 30 fps writes 25% more data per second than 24. */
    enum class FrameRate(val fps: Int) {
        FPS_24(24),
        FPS_30(30);

        val label: String get() = "${fps}p"

        /** Sensor frame duration that locks the rate (manual exposure, `SENSOR_FRAME_DURATION`). */
        val frameDurationNs: Long get() = (1_000_000_000.0 / fps).roundToLong()

        /** Longest exposure that still fits in a frame (with readout margin). */
        val maxExposureNs: Long get() = frameDurationNs - 600_000L
    }

    /**
     * Shutter presets. The angle presets follow the frame rate (180° = 1/48 s at 24 fps, 1/60 s at 30); the others
     * are fixed times.
     */
    enum class ShutterPreset(private val angle: Int?, private val fixedNs: Long?) {
        AUTO(null, null),
        ANGLE_180(180, null),
        ANGLE_90(90, null),
        ANGLE_45(45, null),
        S_1_250(null, 4_000_000L),
        S_1_500(null, 2_000_000L),
        S_1_1000(null, 1_000_000L);

        /** True for every preset but [AUTO]: exposure is set by hand. */
        val isManual: Boolean get() = this != AUTO

        /** Exposure time at [fps], or null for [AUTO]. */
        fun exposureNs(fps: Int): Long? = when {
            angle != null -> (angle / 360.0 * 1_000_000_000.0 / fps).roundToLong()
            else -> fixedNs
        }

        /** "180° · 1/48" at 24 fps, "180° · 1/60" at 30, "1/250", "Auto". */
        fun label(fps: Int): String {
            val ns = exposureNs(fps) ?: return "Auto"
            val time = "1/${(1_000_000_000.0 / ns).roundToInt()}"
            return if (angle != null) "$angle° · $time" else time
        }
    }

    /**
     * The camera's AE frame-rate range for [fps], from the lens's ranges as (lower, upper) pairs: exactly [fps],
     * else one topping out at it, else one containing it. Null when the lens can't run at [fps].
     */
    fun pickFpsRange(ranges: List<Pair<Int, Int>>, fps: Int): Pair<Int, Int>? =
        ranges.firstOrNull { it.first == fps && it.second == fps }
            ?: ranges.firstOrNull { it.second == fps }
            ?: ranges.firstOrNull { it.first <= fps && it.second >= fps }

    /** Whether a lens streams raw at [fps]: its minimum raw frame duration fits and AE offers the rate. */
    fun supportsFps(ranges: List<Pair<Int, Int>>, minFrameDurationNs: Long, fps: Int): Boolean =
        pickFpsRange(ranges, fps) != null &&
            (minFrameDurationNs <= 0L || minFrameDurationNs <= (1_000_000_000.0 / fps).roundToLong() + 1_000L)

    /**
     * Sensor crop rectangle in sensor pixels. Always guarantees:
     * - [x] and [y] are even (preserves 2×2 Bayer CFA phase!)
     * - [width] is a multiple of 4 (matches 10-bit 4-pixel-to-5-byte packing)
     * - [height] is even
     */
    data class CropRect(
        val x: Int,
        val y: Int,
        val width: Int,
        val height: Int,
    ) {
        val packed10FrameBytes: Long get() = ((width / 4L) * 5L) * height.toLong()
        val raw16FrameBytes: Long get() = width.toLong() * height.toLong() * 2L
    }

    /**
     * Computes a centred, Bayer-phase-preserving [CropRect] inside a `[sensorW] × [sensorH]` sensor buffer.
     */
    fun computeCrop(sensorW: Int, sensorH: Int, preset: CropPreset): CropRect {
        require(sensorW >= 8 && sensorH >= 8) { "Sensor too small: ${sensorW}x${sensorH}" }
        val (targetW, targetH) = when (preset) {
            CropPreset.UHD_4K_16_9 -> {
                val w = min(sensorW, 3840)
                val h = min(sensorH, (w / (16.0 / 9.0)).roundToInt())
                w to h
            }
            CropPreset.SCOPE_239 -> {
                val w = sensorW
                val h = min(sensorH, (w / 2.39).roundToInt())
                w to h
            }
            CropPreset.OPEN_GATE -> sensorW to sensorH
            CropPreset.CROP_2K_2X -> {
                val w = min(sensorW, 2048)
                val h = min(sensorH, (w / (16.0 / 9.0)).roundToInt())
                w to h
            }
        }

        // Round width down to multiple of 4, height down to even.
        val w = (targetW and 3.inv()).coerceAtLeast(4)
        val h = (targetH and 1.inv()).coerceAtLeast(2)
        // Centre and snap origin to even coordinates so RGGB/GRBG/GBRG/BGGR phase never shifts.
        val x = (((sensorW - w) / 2) and 1.inv()).coerceIn(0, (sensorW - w) and 1.inv())
        val y = (((sensorH - h) / 2) and 1.inv()).coerceIn(0, (sensorH - h) and 1.inv())
        return CropRect(x, y, w, h)
    }

    /** Picks a safe ring capacity (slots) that stays within [budgetBytes]: up to 64 slots (~2.7 s) for LOSSLESS10 on 12-16 GB phones. */
    fun recommendedRingCapacity(
        crop: CropRect,
        pixelFormat: Int = RawVideoNative.PIXEL_LOSSLESS10,
        budgetBytes: Long = MAX_RING_BYTES,
    ): Int {
        val slotBytes = when (pixelFormat) {
            RawVideoNative.PIXEL_LOSSLESS10 -> (crop.packed10FrameBytes * 0.62).roundToLong() + 256L * 1024L
            RawVideoNative.PIXEL_PACKED10 -> crop.packed10FrameBytes
            else -> crop.raw16FrameBytes
        }
        if (slotBytes <= 0L) return 24
        val capMax = if (pixelFormat == RawVideoNative.PIXEL_LOSSLESS10) 64 else 32
        return (budgetBytes / slotBytes).toInt().coerceIn(12, capMax)
    }

    /** Estimated sequential disk write rate in MiB/s at [fps] (including ~192 KB/s 48 kHz stereo PCM audio). */
    fun estimatedMBps(crop: CropRect, fps: Int = TARGET_FPS, pixelFormat: Int = RawVideoNative.PIXEL_LOSSLESS10): Double {
        val frameBytes = when (pixelFormat) {
            RawVideoNative.PIXEL_LOSSLESS10 -> (crop.packed10FrameBytes * 0.55).roundToLong()
            RawVideoNative.PIXEL_PACKED10 -> crop.packed10FrameBytes
            else -> crop.raw16FrameBytes
        }
        val alignedFrame = ((frameBytes + 4095L) and 4095L.inv()) + 4096L // header + alignment overhead
        val audioBytesPerSec = 48_000L * 2L * 2L
        return (alignedFrame * fps.toLong() + audioBytesPerSec) / (1024.0 * 1024.0)
    }

    /** Estimated remaining recording seconds given [availableBytes] (reserving 1 GB safety margin). */
    fun estimatedRemainingSeconds(
        availableBytes: Long,
        crop: CropRect,
        fps: Int = TARGET_FPS,
        pixelFormat: Int = RawVideoNative.PIXEL_LOSSLESS10,
        reserveBytes: Long = 1024L * 1024L * 1024L,
    ): Long {
        val usable = (availableBytes - reserveBytes).coerceAtLeast(0L)
        val bytesPerSec = estimatedMBps(crop, fps, pixelFormat) * 1024.0 * 1024.0
        if (bytesPerSec <= 0.0) return 0L
        return (usable / bytesPerSec).toLong()
    }

    /**
     * Computes `audioOffsetUs = (audioStartBoottimeNs - videoFrame0MidpointNs) / 1000`.
     * Negative means audio started before frame 0's exposure midpoint (trim leading audio);
     * positive means audio started after frame 0 (delay audio / prepend silence).
     */
    fun computeAudioOffsetUs(
        audioStartBoottimeNs: Long,
        frame0TimestampNs: Long,
        frame0ExposureNs: Long,
    ): Long {
        val videoMidpointNs = frame0TimestampNs + frame0ExposureNs / 2L
        return (audioStartBoottimeNs - videoMidpointNs) / 1_000L
    }

    /** Converts [audioOffsetUs] into signed PCM sample frames at [sampleRate]. */
    fun audioOffsetSamples(audioOffsetUs: Long, sampleRate: Int = 48_000): Long =
        ((audioOffsetUs.toDouble() / 1_000_000.0) * sampleRate.toDouble()).roundToLong()

    /** Formats a 44-byte little-endian PCM WAV header for [dataBytes] of audio payload. */
    fun buildWavHeader(
        dataBytes: Long,
        sampleRate: Int = 48_000,
        channels: Int = 2,
        bitsPerSample: Int = 16,
    ): ByteArray {
        val blockAlign = channels * (bitsPerSample / 8)
        val byteRate = sampleRate * blockAlign
        val clampedData = dataBytes.coerceIn(0L, 0xFFFF_FFFFL - 36L)
        val riffSize = (36L + clampedData).toInt()
        val buf = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        buf.put("RIFF".toByteArray(Charsets.US_ASCII))
        buf.putInt(riffSize)
        buf.put("WAVE".toByteArray(Charsets.US_ASCII))
        buf.put("fmt ".toByteArray(Charsets.US_ASCII))
        buf.putInt(16) // PCM fmt chunk size
        buf.putShort(1) // PCM format
        buf.putShort(channels.toShort())
        buf.putInt(sampleRate)
        buf.putInt(byteRate)
        buf.putShort(blockAlign.toShort())
        buf.putShort(bitsPerSample.toShort())
        buf.put("data".toByteArray(Charsets.US_ASCII))
        buf.putInt(clampedData.toInt())
        return buf.array()
    }

    /** Formats exposure time in ns as human-readable shutter speed (e.g. "1/48"). */
    fun formatShutter(exposureNs: Long): String {
        if (exposureNs <= 0L) return "—"
        val secs = exposureNs / 1_000_000_000.0
        return if (secs >= 0.5) String.format(java.util.Locale.ROOT, "%.1fs", secs)
        else "1/${(1.0 / secs).roundToInt().coerceAtLeast(1)}"
    }

    /** Formats shutter angle in degrees relative to [fps] (e.g. 1/48 s at 24 fps = 180°). */
    fun formatShutterAngle(exposureNs: Long, fps: Int = TARGET_FPS): String {
        if (exposureNs <= 0L) return "—"
        val angle = (exposureNs.toDouble() / (1_000_000_000.0 / fps)) * 360.0
        return "${angle.roundToInt()}°"
    }

    /** Formats duration in seconds as `MM:SS`. */
    fun formatDuration(seconds: Long): String {
        val s = seconds.coerceAtLeast(0L)
        return String.format(java.util.Locale.ROOT, "%02d:%02d", s / 60L, s % 60L)
    }
}
