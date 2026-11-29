package app.rawboy.camera.capture

import android.app.ActivityManager
import android.content.Context
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CameraMetadata
import android.media.CamcorderProfile
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.os.Build
import android.util.Log

/**
 * The 4K spike's capability facts (docs/video-4k30.md, "Capability detection"), logged once per process under tag
 * `RawBoy4K` when `video4k=1` is set: per camera (logical and physical) the 3840 x 2160 viewfinder stream and its
 * minimum frame duration, the AE frame-rate ranges, the hardware level, the 2160p camcorder profile, whether the
 * session can be queried without opening the camera; per H.264/HEVC encoder whether it takes 4K30 landscape and
 * portrait and its performance points; the phone's memory. Read-only: the input for the detection rules.
 */
object Video4kFacts {
    private const val TAG = "RawBoy4K"

    fun log(context: Context) {
        val manager = context.getSystemService(CameraManager::class.java)
        val am = context.getSystemService(ActivityManager::class.java)
        val mem = ActivityManager.MemoryInfo().also { am.getMemoryInfo(it) }
        Log.i(TAG, "phone ${Build.MANUFACTURER} ${Build.MODEL} (${socModel()}) SDK ${Build.VERSION.SDK_INT}, " +
            "memory ${mem.totalMem / (1 shl 20)} MB, lowRam ${am.isLowRamDevice}")
        val seen = HashSet<String>()
        for (id in manager.cameraIdList) {
            val c = manager.getCameraCharacteristics(id)
            logCamera(manager, id, c, logical = true)
            seen += id
            for (physical in c.physicalCameraIds) {
                if (!seen.add(physical)) continue
                runCatching { logCamera(manager, physical, manager.getCameraCharacteristics(physical), logical = false) }
                    .onFailure { Log.i(TAG, "camera $id/$physical: no characteristics (${it.message})") }
            }
        }
        logEncoders()
    }

    private fun socModel(): String = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) Build.SOC_MODEL else Build.HARDWARE

    private fun logCamera(manager: CameraManager, id: String, c: CameraCharacteristics, logical: Boolean) {
        val level = when (c.get(CameraCharacteristics.INFO_SUPPORTED_HARDWARE_LEVEL)) {
            CameraMetadata.INFO_SUPPORTED_HARDWARE_LEVEL_LEGACY -> "LEGACY"
            CameraMetadata.INFO_SUPPORTED_HARDWARE_LEVEL_LIMITED -> "LIMITED"
            CameraMetadata.INFO_SUPPORTED_HARDWARE_LEVEL_FULL -> "FULL"
            CameraMetadata.INFO_SUPPORTED_HARDWARE_LEVEL_3 -> "LEVEL_3"
            CameraMetadata.INFO_SUPPORTED_HARDWARE_LEVEL_EXTERNAL -> "EXTERNAL"
            else -> "?"
        }
        val facing = if (c.get(CameraCharacteristics.LENS_FACING) == CameraMetadata.LENS_FACING_FRONT) "front" else "back"
        val raw = c.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES)?.contains(CameraMetadata.REQUEST_AVAILABLE_CAPABILITIES_RAW) == true
        val map = c.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
        val sizes = map?.getOutputSizes(SurfaceTexture::class.java).orEmpty()
        val big = sizes.filter { it.width >= 3840 || it.height >= 3840 }.joinToString(" ") { s ->
            val ns = runCatching { map!!.getOutputMinFrameDuration(SurfaceTexture::class.java, s) }.getOrDefault(-1L)
            "${s.width}x${s.height}@${if (ns > 0) String.format(java.util.Locale.ROOT, "%.1f", 1e9 / ns) else "?"}fps"
        }.ifEmpty { "none" }
        val fps = c.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES).orEmpty().joinToString(" ")
        val profile = camcorder2160p(id)
        val setup = if (Build.VERSION.SDK_INT >= 35) {
            runCatching { manager.isCameraDeviceSetupSupported(id).toString() }.getOrElse { "error ${it.message}" }
        } else "n/a (SDK < 35)"
        Log.i(
            TAG,
            "camera $id (${if (logical) "listed" else "physical"}, $facing, $level, raw $raw): PRIV >= 3840: $big; " +
                "AE fps $fps; camcorder 2160p: $profile; device setup query: $setup",
        )
    }

    /** The maker's 2160p camcorder profile for a numeric camera id: frame rate, size, codec, bitrate; or why none. */
    private fun camcorder2160p(id: String): String {
        val n = id.toIntOrNull() ?: return "id not numeric"
        if (!runCatching { CamcorderProfile.hasProfile(n, CamcorderProfile.QUALITY_2160P) }.getOrDefault(false)) return "no"
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return "yes"
        val all = runCatching { CamcorderProfile.getAll(id, CamcorderProfile.QUALITY_2160P) }.getOrNull() ?: return "yes (no details)"
        return all.videoProfiles.filterNotNull().joinToString(", ") { v ->
            "${v.width}x${v.height}@${v.frameRate} ${v.mediaType} ${v.bitrate / 1_000_000} Mbit/s"
        }.ifEmpty { "yes (no video profiles)" }
    }

    private fun logEncoders() {
        for (info in MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos) {
            if (!info.isEncoder) continue
            for (mime in listOf(MediaFormat.MIMETYPE_VIDEO_HEVC, MediaFormat.MIMETYPE_VIDEO_AVC)) {
                if (mime !in info.supportedTypes) continue
                val caps = runCatching { info.getCapabilitiesForType(mime) }.getOrNull() ?: continue
                val v = caps.videoCapabilities ?: continue
                val landscape = runCatching { v.areSizeAndRateSupported(3840, 2160, 30.0) }.getOrDefault(false)
                val portrait = runCatching { v.areSizeAndRateSupported(2160, 3840, 30.0) }.getOrDefault(false)
                val points = v.supportedPerformancePoints
                val covers = points?.any { it.covers(MediaCodecInfo.VideoCapabilities.PerformancePoint(3840, 2160, 30)) }
                val surface = MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface in caps.colorFormats
                Log.i(
                    TAG,
                    "encoder ${info.name} ($mime, ${if (info.isHardwareAccelerated) "hardware" else "software"}, " +
                        "surface $surface): 4K30 landscape $landscape portrait $portrait; widths ${v.supportedWidths} " +
                        "heights ${v.supportedHeights}; bitrate ${v.bitrateRange}; performance points covering 4K30: " +
                        "${covers ?: "none listed"} (${points?.joinToString(" ") ?: "-"})",
                )
            }
        }
    }
}
