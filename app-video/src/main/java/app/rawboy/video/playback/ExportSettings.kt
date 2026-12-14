package app.rawboy.video.playback

import app.rawboy.rawvideo.VideoDenoise
import kotlin.math.max

/** Size of a graded MP4 export. The picture is never upscaled: a take narrower than the choice exports at its own size. */
enum class ExportResolution(val label: String, val maxLongEdge: Int, val tag: String) {
    HD("1080p", 1920, "1080p"),
    UHD("4K", 3840, "4K"),
}

/** Video bitrate steps; the Mbit/s depend on the size (see [ExportSettings.bitrateBps]). */
enum class ExportBitrate(val label: String) {
    LOW("Low"),
    STANDARD("Standard"),
    HIGH("High"),
}

/**
 * What the MP4 button asks for: size, bitrate, denoise and whether the picture goes through the stabilizer (needs the take's
 * motion data, [StabilizedMp4Exporter]).
 */
data class ExportSettings(
    val resolution: ExportResolution = ExportResolution.HD,
    val bitrate: ExportBitrate = ExportBitrate.STANDARD,
    val stabilize: Boolean = false,
    /** Extra clockwise rotation in degrees (0, 90, 180, 270) applied on top of the take's recorded orientation. */
    val extraRotationDeg: Int = 0,
    /** RAW takes only (graded clips were denoised by the phone). Opt-in: Off exports the sensor's noise as recorded. */
    val denoise: VideoDenoise.Level = VideoDenoise.Level.OFF,
) {
    val bitrateBps: Int get() = bitrateMbps(resolution, bitrate) * 1_000_000

    companion object {
        /** H.264 at 24 fps; the encoder clamps to what it supports. */
        fun bitrateMbps(resolution: ExportResolution, bitrate: ExportBitrate): Int = when (resolution) {
            ExportResolution.HD -> when (bitrate) {
                ExportBitrate.LOW -> 12
                ExportBitrate.STANDARD -> 24
                ExportBitrate.HIGH -> 48
            }
            ExportResolution.UHD -> when (bitrate) {
                ExportBitrate.LOW -> 50
                ExportBitrate.STANDARD -> 100
                ExportBitrate.HIGH -> 150
            }
        }

        /** The first pass of a stabilized export is rendered again, so it gets twice the bitrate (at most 200 Mbit/s). */
        fun intermediateBitrateBps(finalBps: Int): Int = (finalBps.toLong() * 2).coerceAtMost(200_000_000L).toInt().let { max(it, finalBps) }

        /** Whether a take of [takeLongEdge] pixels (0 = unknown) has the pixels for [resolution]. */
        fun fits(resolution: ExportResolution, takeLongEdge: Int): Boolean =
            takeLongEdge <= 0 || takeLongEdge >= resolution.maxLongEdge * 15 / 16 || resolution == ExportResolution.HD
    }
}
