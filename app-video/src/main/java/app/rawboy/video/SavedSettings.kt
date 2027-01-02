package app.rawboy.video

import app.rawboy.video.playback.ExportBitrate
import app.rawboy.video.playback.ExportResolution
import app.rawboy.video.raw.RbrawFormat

/**
 * The capture choices kept between launches, as preference strings. Exposure (shutter, ISO, EV), the lock and the torch
 * are left out: they belong to the scene in front of the camera, not to the next one.
 */
data class SavedSettings(
    /** [lensKey] of the chosen lens, or null for the app's own pick. */
    val lens: String? = null,
    val crop: RbrawFormat.CropPreset = RbrawFormat.CropPreset.UHD_4K_16_9,
    val codec: RbrawFormat.RecordingCodec = RbrawFormat.RecordingCodec.LOSSLESS10,
    val hwBitrate: RbrawFormat.HwBitratePreset = RbrawFormat.HwBitratePreset.STANDARD,
    val sensorBus: RbrawFormat.SensorBusFormat = RbrawFormat.SensorBusFormat.RAW16,
    val frameRate: RbrawFormat.FrameRate = RbrawFormat.FrameRate.FPS_24,
    val motionData: Boolean = false,
    /** The crop to go back to when gyro is switched off. */
    val cropBeforeGyro: RbrawFormat.CropPreset? = null,
    val monitorMode: MonitorMode = DEFAULT_MONITOR_MODE,
    val look: String? = null,
) {
    fun toStrings(): Map<String, String?> = mapOf(
        LENS to lens,
        CROP to crop.name,
        CODEC to codec.name,
        HW_BITRATE to hwBitrate.name,
        SENSOR_BUS to sensorBus.name,
        FRAME_RATE to frameRate.name,
        MOTION_DATA to motionData.toString(),
        CROP_BEFORE_GYRO to cropBeforeGyro?.name,
        MONITOR_MODE to monitorMode.name,
        LOOK to look,
    )

    companion object {
        private const val LENS = "lens"
        private const val CROP = "crop"
        private const val CODEC = "codec"
        private const val HW_BITRATE = "hwBitrate"
        private const val SENSOR_BUS = "sensorBus"
        private const val FRAME_RATE = "frameRate"
        private const val MOTION_DATA = "motionData"
        private const val CROP_BEFORE_GYRO = "cropBeforeGyro"
        private const val MONITOR_MODE = "monitorMode"
        private const val LOOK = "look"

        const val EXPORT_RESOLUTION = "exportResolution"
        const val EXPORT_BITRATE = "exportBitrate"
        const val EXPORT_STABILIZE = "exportStabilize"

        fun lensKey(cameraId: String, physicalId: String?): String = "$cameraId/${physicalId.orEmpty()}"

        inline fun <reified T : Enum<T>> named(name: String?): T? = enumValues<T>().firstOrNull { it.name == name }

        /** Missing or unknown values (an older or newer build) fall back to the defaults. */
        fun from(read: (String) -> String?): SavedSettings {
            val d = SavedSettings()
            return SavedSettings(
                lens = read(LENS),
                crop = named<RbrawFormat.CropPreset>(read(CROP)) ?: d.crop,
                codec = named<RbrawFormat.RecordingCodec>(read(CODEC)) ?: d.codec,
                hwBitrate = named<RbrawFormat.HwBitratePreset>(read(HW_BITRATE)) ?: d.hwBitrate,
                sensorBus = named<RbrawFormat.SensorBusFormat>(read(SENSOR_BUS)) ?: d.sensorBus,
                frameRate = named<RbrawFormat.FrameRate>(read(FRAME_RATE)) ?: d.frameRate,
                motionData = read(MOTION_DATA)?.toBoolean() ?: d.motionData,
                cropBeforeGyro = named<RbrawFormat.CropPreset>(read(CROP_BEFORE_GYRO)),
                monitorMode = named<MonitorMode>(read(MONITOR_MODE)) ?: d.monitorMode,
                look = read(LOOK),
            )
        }

        /** What an export dialog starts from after a restart (denoise is remembered apart). */
        fun exportResolution(name: String?) = named<ExportResolution>(name)

        fun exportBitrate(name: String?) = named<ExportBitrate>(name)
    }
}
