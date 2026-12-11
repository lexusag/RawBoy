package app.rawboy.video.playback

import app.rawboy.gl.VideoTransfer
import java.util.Locale

/**
 * A recorded MP4 (or any video the phone decodes) that the player can grade: RawBoy Video's own Log HEVC / AV1 clips in
 * `Movies/RawBoy Video`, or a video picked with the system picker. [uri] is a content URI string.
 */
data class VideoClip(
    val uri: String,
    val displayName: String,
    /** Decoded size, before [rotation]. */
    val width: Int,
    val height: Int,
    /** Clockwise turn (0/90/180/270) the track asks for. */
    val rotation: Int,
    val durationMs: Long,
    val fps: Float,
    val sizeBytes: Long,
    val dateMs: Long,
    /** How its pixels are encoded; the player's input chips can change it. */
    val transfer: VideoTransfer,
    /** False when the phone has no decoder for its picture (known only after [VideoClipLibrary.probe]). */
    val decodable: Boolean = true,
) {
    val uprightWidth: Int get() = if (rotation % 180 == 0) width else height
    val uprightHeight: Int get() = if (rotation % 180 == 0) height else width
    val key: String get() = "clip:$uri"
}

/** Pure rules for [VideoClip]s (JVM-tested). */
object VideoClipRules {
    /** MediaFormat.COLOR_TRANSFER_HLG and COLOR_TRANSFER_ST2084 (PQ), as plain numbers so the JVM tests need no Android. */
    private const val TRANSFER_ST2084 = 6
    private const val TRANSFER_HLG = 7

    /**
     * How a clip is most likely encoded: RawBoy Video's Log clips are named `VID_<date>_<time>_Log_HEVC.mp4` /
     * `_Log_AV1.mp4` and RawBoy Camera's flat clips `-flat…`; Apple Log carries no transfer tag of its own. An HLG
     * (or PQ, treated as HLG: no PQ decode yet) transfer tag means HDR; anything else is ordinary SDR video.
     */
    fun guessTransfer(displayName: String, colorTransfer: Int?): VideoTransfer {
        val name = displayName.lowercase(Locale.ROOT)
        return when {
            "_log_hevc" in name || "_log_av1" in name || "-flat" in name || "applelog" in name -> VideoTransfer.APPLE_LOG
            colorTransfer == TRANSFER_HLG || colorTransfer == TRANSFER_ST2084 -> VideoTransfer.HLG
            else -> VideoTransfer.SDR
        }
    }

    /** A clip graded with [lookId]: `VID_x_Log_HEVC.mp4` -> `VID_x_Log_HEVC_vision250d_1080p.mp4`. */
    fun gradedName(displayName: String, lookId: String, tag: String): String {
        val base = displayName.substringBeforeLast('.', displayName).ifBlank { "video" }
        val safeLook = lookId.replace(Regex("[^a-zA-Z0-9_-]"), "_")
        return "${base}_$safeLook$tag.mp4"
    }

    /** True for files this app wrote by grading (`…_<look>_1080p.mp4` etc.), which the Clips list shows apart. */
    fun isGradedExport(displayName: String): Boolean =
        Regex("_(1080p|4K)(-stab)?\\.mp4$", RegexOption.IGNORE_CASE).containsMatchIn(displayName)

    /** Player position of frame [index] at [fps], in ms. */
    fun frameTimeMs(index: Int, fps: Float): Long = if (fps <= 0f) 0L else (index * 1000.0 / fps).toLong()

    /** Frame index shown at [positionMs]. */
    fun frameAt(positionMs: Long, fps: Float): Int = if (fps <= 0f) 0 else (positionMs * fps / 1000.0 + 1e-6).toInt()

    /** Frames in a clip of [durationMs] at [fps] (at least 1). */
    fun frameCount(durationMs: Long, fps: Float): Int = maxOf(1, (durationMs * fps / 1000.0).toInt())
}
