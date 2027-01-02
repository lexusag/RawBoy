package app.rawboy.rawvideo

import app.rawboy.lens.FrameAspect
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.roundToLong

/**
 * Framing, frame-rate and shutter maths for recording video from the camera's RAW_SENSOR stream (RawBoy Camera's RAW
 * video and RawBoy Video's live Log recording). Free of Android classes, so every rule is tested on the JVM
 * (`RawVideoFormatTest`). RawBoy Video's `RbrawFormat` keeps its own crop presets and delegates the shared rules here.
 */
object RawVideoFormat {
    /**
     * A rectangle of the sensor in sensor pixels that keeps the 2×2 colour filter's phase: [x] and [y] even, [width] a
     * multiple of 4 (RawBoy Video packs 4 pixels into 5 bytes), [height] even.
     */
    data class CropRect(val x: Int, val y: Int, val width: Int, val height: Int)

    /** What part of the sensor a RAW video records and how big the file is. */
    enum class Framing(val aspect: Float) {
        /** 16:9 from the sensor's full width, 1920 × 1080 (binned 2×2 before developing). */
        HD_16_9(16f / 9f),

        /** 16:9 from the sensor's full width, 3840 × 2160 (demosaiced at full resolution). */
        UHD_16_9(16f / 9f),

        /**
         * The whole 4:3 sensor at 1920 × 1440: the stabilizer then has the vertical room to cut a steady 16:9 out of
         * it (RawBoy Camera's Enhanced stabilization).
         */
        OPEN_GATE_4_3(4f / 3f),
    }

    /**
     * The largest centred rectangle of [targetW] × [targetH] (clamped to the sensor) inside a [sensorW] × [sensorH]
     * sensor, snapped to the colour filter's phase ([CropRect]).
     */
    fun snapCrop(sensorW: Int, sensorH: Int, targetW: Int, targetH: Int): CropRect {
        require(sensorW >= 8 && sensorH >= 8) { "Sensor too small: ${sensorW}x$sensorH" }
        // Width down to a multiple of 4, height down to even.
        val w = (min(targetW, sensorW) and 3.inv()).coerceAtLeast(4)
        val h = (min(targetH, sensorH) and 1.inv()).coerceAtLeast(2)
        // Centred, with an even origin so RGGB/GRBG/GBRG/BGGR never shifts.
        val x = ((sensorW - w) / 2 and 1.inv()).coerceIn(0, (sensorW - w) and 1.inv())
        val y = ((sensorH - h) / 2 and 1.inv()).coerceIn(0, (sensorH - h) and 1.inv())
        return CropRect(x, y, w, h)
    }

    /** The sensor area [framing] records: the full width cut to its aspect (the whole sensor for 4:3). */
    fun computeCrop(sensorW: Int, sensorH: Int, framing: Framing): CropRect {
        // Open gate keeps every row, whatever the sensor's exact aspect (4080 × 3072 isn't quite 4:3).
        if (framing == Framing.OPEN_GATE_4_3) return snapCrop(sensorW, sensorH, sensorW, sensorH)
        return computeCrop(sensorW, sensorH, framing.aspect)
    }

    /** The largest centred area of [aspect] (width over height, sensor landscape) on the sensor. */
    fun computeCrop(sensorW: Int, sensorH: Int, aspect: Float): CropRect {
        val fullAspect = sensorW.toFloat() / sensorH
        return if (fullAspect >= aspect) {
            // A sensor wider than the picture: full height, centred width.
            snapCrop(sensorW, sensorH, (sensorH * aspect).roundToInt(), sensorH)
        } else {
            snapCrop(sensorW, sensorH, sensorW, (sensorW / aspect).roundToInt())
        }
    }

    /**
     * The file's size, long side to short, for a video of [shape] ([FrameAspect.FULL] is 4:3 here): inside 1920 x 1080
     * ([uhd]: 3840 x 2160), so 16:9 and wider keep the long side and narrower shapes the short one. Multiples of 8, as
     * the encoders take them.
     */
    fun shapeSize(shape: FrameAspect, uhd: Boolean): Pair<Int, Int> {
        val ratio = if (shape == FrameAspect.FULL) 4f / 3f else shape.ratio
        val maxLong = if (uhd) 3840 else 1920
        val maxShort = if (uhd) 2160 else 1080
        val long = min(maxLong, (maxShort * ratio).roundToInt()) and 7.inv()
        val short = min(maxShort, (maxLong / ratio).roundToInt()) and 7.inv()
        return long to short
    }

    /**
     * The file's size for [framing], landscape: 1920 × 1080, 3840 × 2160 or 1920 × 1440. Turned by [rotation]
     * (degrees, clockwise) when the phone was held upright: portrait files are 1080 × 1920 and so on.
     */
    fun outputSize(framing: Framing, rotation: Int): Pair<Int, Int> {
        val (long, short) = when (framing) {
            Framing.HD_16_9 -> 1920 to 1080
            Framing.UHD_16_9 -> 3840 to 2160
            Framing.OPEN_GATE_4_3 -> 1920 to 1440
        }
        return if (rotation % 180 != 0) short to long else long to short
    }

    /**
     * Share of the upright frame's width and height that [crop] keeps of a [sensorW] × [sensorH] sensor, for a picture
     * turned by [rotation]: the renderer's crop fractions are taken after the turn, so they swap at 90° and 270°.
     */
    fun cropFractions(crop: CropRect, sensorW: Int, sensorH: Int, rotation: Int): Pair<Float, Float> {
        val fx = (crop.width.toFloat() / sensorW.coerceAtLeast(1)).coerceIn(0.05f, 1f)
        val fy = (crop.height.toFloat() / sensorH.coerceAtLeast(1)).coerceIn(0.05f, 1f)
        return if (rotation % 180 != 0) fy to fx else fx to fy
    }

    /**
     * Whether a frame of [croppedW] × [croppedH] sensor pixels needs the full-resolution demosaic for an
     * [outputW] × [outputH] file: a 2×2 bin halves each side, so anything larger than that is demosaiced in full.
     */
    fun needsFullResDemosaic(outputW: Int, outputH: Int, croppedW: Int, croppedH: Int): Boolean =
        outputW > croppedW / 2 || outputH > croppedH / 2

    /**
     * The camera's AE frame-rate range for [fps], from the lens's ranges as (lower, upper) pairs: exactly [fps], else
     * one topping out at it, else one containing it. Null when the lens can't run at [fps].
     */
    fun pickFpsRange(ranges: List<Pair<Int, Int>>, fps: Int): Pair<Int, Int>? =
        ranges.firstOrNull { it.first == fps && it.second == fps }
            ?: ranges.firstOrNull { it.second == fps }
            ?: ranges.firstOrNull { it.first <= fps && it.second >= fps }

    /** Whether a lens streams raw at [fps]: its minimum raw frame duration fits and AE offers the rate. */
    fun supportsFps(ranges: List<Pair<Int, Int>>, minFrameDurationNs: Long, fps: Int): Boolean =
        pickFpsRange(ranges, fps) != null &&
            (minFrameDurationNs <= 0L || minFrameDurationNs <= frameDurationNs(fps) + 1_000L)

    /** Sensor frame duration that holds [fps] (`SENSOR_FRAME_DURATION` under manual exposure). */
    fun frameDurationNs(fps: Int): Long = (1_000_000_000.0 / fps.coerceAtLeast(1)).roundToLong()

    /** Readout margin kept between the longest exposure and the frame duration. */
    const val READOUT_MARGIN_NS = 600_000L

    /** The longest exposure that still fits in a frame at [fps]: 1/24 s less a little at 24 fps. */
    fun maxExposureNs(fps: Int): Long = frameDurationNs(fps) - READOUT_MARGIN_NS

    /** Exposure time of a [degrees] shutter angle at [fps]: 180° is 1/48 s at 24 fps and 1/60 s at 30. */
    fun exposureForAngle(degrees: Int, fps: Int): Long =
        (degrees / 360.0 * 1_000_000_000.0 / fps.coerceAtLeast(1)).roundToLong()

    /** The shutter angle [exposureNs] makes at [fps], rounded to whole degrees (360 at most). */
    fun angleOf(exposureNs: Long, fps: Int): Int =
        (exposureNs.toDouble() / frameDurationNs(fps) * 360.0).roundToInt().coerceIn(0, 360)

    /** "1/48", "1/60", "1/250"; "0.5s" from half a second up. */
    fun formatShutter(exposureNs: Long): String {
        if (exposureNs <= 0L) return "—"
        val secs = exposureNs / 1_000_000_000.0
        return if (secs >= 0.5) String.format(java.util.Locale.ROOT, "%.1fs", secs)
        else "1/${(1.0 / secs).roundToInt().coerceAtLeast(1)}"
    }

    /** The common angles' hint for a shutter time at [fps], e.g. "180° · 1/48"; null when it isn't 360/180/90/45°. */
    fun angleHint(exposureNs: Long, fps: Int): String? {
        val angle = angleOf(exposureNs, fps)
        if (angle !in COMMON_ANGLES) return null
        // Within 3% of the exact angle's time, so a camera's rounded exposure still counts.
        val exact = exposureForAngle(angle, fps)
        if (kotlin.math.abs(exposureNs - exact) > exact * 3 / 100) return null
        return "$angle° · ${formatShutter(exact)}"
    }

    private val COMMON_ANGLES = setOf(360, 180, 90, 45)

    /** A manual exposure time held to what fits in a frame at [fps]. */
    fun capExposureNs(exposureNs: Long, fps: Int): Long = min(exposureNs, maxExposureNs(fps)).coerceAtLeast(1L)

    /**
     * Encoder bitrate scaled from a 24 fps figure to [fps] (30 fps carries 25% more frames), never below the base.
     */
    fun scaleBitrate(base24: Int, fps: Int): Int = if (fps > 24) (base24 * (fps / 24.0)).roundToInt() else base24

    /** The [width] × [height] size rounded down to multiples of 8 (what hardware encoders accept), at least 16. */
    fun encoderSize(width: Int, height: Int): Pair<Int, Int> =
        max(16, width and 7.inv()) to max(16, height and 7.inv())
}
