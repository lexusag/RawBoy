package app.rawboy.export

import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.util.Log

/**
 * Whether this phone can write HEIC in hardware, so [ExportFormat.HEIC] is offered only where it is quick: a hardware
 * HEIC image encoder ([MediaFormat.MIMETYPE_IMAGE_ANDROID_HEIC], e.g. Qualcomm's), else a hardware HEVC encoder with
 * constant-quality mode, which HeifWriter uses for stills. Software HEVC alone doesn't count: encoding a 12 MP photo
 * that way takes seconds. Found once per process.
 */
object HeicSupport {
    /** The hardware encoder HeifWriter will use, or null (no HEIC on this phone). */
    val encoder: String? by lazy { runCatching { find() }.getOrNull().also { Log.d("RawBoy", "HEIC encoder: ${it ?: "none in hardware"}") } }

    val available: Boolean get() = encoder != null

    /** One line for device reports: the encoder found, and why not otherwise. */
    fun describe(): String = encoder?.let { "HEIC: hardware ($it)" } ?: "HEIC: no hardware HEIC encoder or HEVC encoder with constant quality"

    private fun find(): String? {
        val hardware = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos
            .filter { it.isEncoder && it.isHardwareAccelerated && !it.isAlias }
        hardware.firstOrNull { info -> info.supportedTypes.any { it.equals(MediaFormat.MIMETYPE_IMAGE_ANDROID_HEIC, true) } }
            ?.let { return it.name }
        return hardware.firstOrNull { info ->
            info.supportedTypes.any { it.equals(MediaFormat.MIMETYPE_VIDEO_HEVC, true) } && runCatching {
                info.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_HEVC).encoderCapabilities
                    ?.isBitrateModeSupported(MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_CQ) == true
            }.getOrDefault(false)
        }?.name
    }
}
