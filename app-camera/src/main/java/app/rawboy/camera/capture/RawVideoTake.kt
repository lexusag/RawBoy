package app.rawboy.camera.capture

import android.content.Context
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraMetadata
import android.os.Environment
import android.os.Process
import android.os.SystemClock
import android.util.Log
import android.util.Size
import app.rawboy.camera.Edition
import app.rawboy.camera.VideoQuality
import app.rawboy.gl.RawPreviewFrames
import app.rawboy.gl.ShaderParams
import app.rawboy.lens.FrameAspect
import app.rawboy.motion.MotionLens
import app.rawboy.motion.MotionRecording
import app.rawboy.motion.MotionSensors
import app.rawboy.rawvideo.LiveRawVideoRecorder
import app.rawboy.rawvideo.RawVideoFormat
import app.rawboy.rawvideo.RecorderRules
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.pow

/**
 * One RAW video recording ([VideoCaptureEngine.RAW]): the engine's [LiveRawVideoRecorder] fed by
 * `CameraController.rawVideoRecorder`, plus its motion data. Made by [start], ended by [stop]; what [RecordingVitals]
 * logs comes from here too.
 */
class RawVideoTake private constructor(
    val recorder: LiveRawVideoRecorder,
    override val name: String,
    private val outWidth: Int,
    private val outHeight: Int,
    val fps: Int,
    val bitrate: Int,
    private val realtime: Boolean,
    private val flat: Boolean,
) : VitalsSource {
    /** The motion data recorded with it, or null. Set before the first frame. */
    var motion: MotionRecording? = null
        private set

    /** When the file started (the warm-up over, [LiveRawVideoRecorder.onRecordingLive]); 0 until then. */
    @Volatile
    var liveAtMs = 0L
        private set

    override val header: String
        get() = "${outWidth}x$outHeight@${fps}fps RAW ${if (flat) "Log" else "graded"}"
    override val framesSent: Int get() = recorder.stats().framesWritten + recorder.queuedFrames
    override val framesEncoded: Int get() = recorder.stats().framesWritten
    override val bytesWritten: Long get() = recorder.stats().bytesWritten
    override val elapsedMs: Long get() = liveAtMs.takeIf { it > 0L }?.let { SystemClock.uptimeMillis() - it } ?: 0L

    /** The recorder has failed (encoder, GPU, memory): stop it; what was written is kept. */
    val failed: Boolean get() = recorder.failed

    /**
     * Ends the recording (blocking, off the main thread) and finishes the motion data against the file's first frame.
     * Returns the recorder's result.
     */
    fun stop(): LiveRawVideoRecorder.Result {
        val result = recorder.stop()
        motion?.let { m ->
            if (result.saved && m.encodedFrames > 3 && realtime) m.finish(result.fileStartSensorNs, 0L) else m.abort()
        }
        Log.i(TAG, "RAW video $name: ${result.framesWritten} frames, ${result.droppedFrames} dropped, ${result.encoder}, ${result.error ?: "ok"}")
        return result
    }

    /** What the take records: the lens and the settings at the press of the button. */
    data class Request(
        val info: CameraController.Info,
        val deviceDegrees: Int,
        val fps: Int,
        val uhd: Boolean,
        val motionData: Boolean,
        val flat: Boolean,
        val quality: VideoQuality,
        val withAudio: Boolean,
        val horizonLock: Boolean,
        val location: Pair<Double, Double>? = null,
        /** 4K demosaiced by the 2x2 bin ([LiveRawVideoRecorder.Config.binnedDemosaic]). */
        val binnedDemosaic: Boolean = false,
        /** The viewfinder's frames ([LiveRawVideoRecorder.Config.viewfinder]). */
        val viewfinder: RawPreviewFrames? = null,
        /** Flat takes: the EV of gain a frame gets over its own exposure, asked per frame (graded ones have it in the develop; the GL thread asks). */
        val flatGainEv: () -> Float = { 0f },
        /** The viewfinder's digital zoom, asked per frame ([LiveRawVideoRecorder.Config.zoomOf]). */
        val zoom: () -> Float = { 1f },
        /** The picture's shape ([RawVideoFormat.shapeSize]); ignored with [motionData]. */
        val shape: FrameAspect = FrameAspect.SIXTEEN_NINE,
    )

    companion object {
        private const val TAG = "RawBoyVideo"

        /** The sensor area a take records (also what the viewfinder shows while video mode is RAW). */
        fun cropOf(info: CameraController.Info, motionData: Boolean, uhd: Boolean, shape: FrameAspect): RawVideoFormat.CropRect =
            VideoCaptureEngines.crop(info.rawSize.width, info.rawSize.height, motionData, uhd, shape)

        /**
         * Starts a take (blocking: the encoder and its GL thread come up, up to a few seconds), or returns null when no
         * encoder would start ([RawVideoFailure.RECORDER_FAILED]). [params] is the viewfinder's newest develop
         * (graded takes); [sensors] the motion sensors when motion data is on.
         */
        /**
         * Raw frames the recorder may fall behind by before it drops one. Losses came in short bursts while the average
         * kept pace (Pixel 9 Pro, Enhanced 1440x1920 graded at 24 fps: 11 of 544 and 29 of 987 frames, each alone, the
         * GPU ~30 ms a frame against 41), so phones with 8 GB or more queue 8 (~25 MB each, outside the Java heap).
         */
        internal fun queueFor(totalMb: Long): Int =
            if (totalMb >= 7_500L) 8 else LiveRawVideoRecorder.DEFAULT_QUEUE

        fun start(context: Context, r: Request, params: () -> ShaderParams?, sensors: MotionSensors?): RawVideoTake? {
            val inf = r.info
            val crop = cropOf(inf, r.motionData, r.uhd, r.shape)
            val rotation = VideoCaptureEngines.rotation(inf.sensorOrientation, inf.isFront, r.deviceDegrees)
            val (outW, outH) = VideoCaptureEngines.outputSize(r.motionData, r.uhd, r.shape, rotation)
            val bitrate = if (r.uhd) VideoRecorder.uhdBitrate(r.quality, r.flat) else r.quality.bitrate(r.flat)
            val caps = LiveRawVideoRecorder.queryHardwareEncoders()
            val encoders = RecorderRules.encoderOrder(
                preferred = RecorderRules.MIME_HEVC,
                // Graded takes are SDR BT.709: 10-bit adds little and Google Photos shows no thumbnail for them (the
                // 8-bit stabilized copies do). Flat (Apple Log) keeps 10 bits, which grading needs.
                wantTenBit = r.flat,
                hasTenBit = caps.hevc10Bit,
                available = caps.available,
                avcFallback = true,
            )
            if (encoders.isEmpty()) return null
            val realtime = inf.characteristics.get(CameraCharacteristics.SENSOR_INFO_TIMESTAMP_SOURCE) ==
                CameraMetadata.SENSOR_INFO_TIMESTAMP_SOURCE_REALTIME
            val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
            val displayName = "VID_$stamp-${if (r.flat) "flat" else Edition.JPEG_SUFFIX}.mp4"
            val config = LiveRawVideoRecorder.Config(
                mode = if (r.flat) LiveRawVideoRecorder.OutputMode.AppleLog else LiveRawVideoRecorder.OutputMode.Graded(params),
                output = LiveRawVideoRecorder.Output.Media(Environment.DIRECTORY_MOVIES + "/" + Edition.FOLDER, displayName),
                crop = crop,
                sensorWidth = inf.rawSize.width,
                sensorHeight = inf.rawSize.height,
                rotation = rotation,
                outputWidth = outW,
                outputHeight = outH,
                fps = r.fps,
                bitrateBps = bitrate,
                encoders = encoders,
                colour = if (r.flat) LiveRawVideoRecorder.ColourTag.LOG_UNTAGGED else LiveRawVideoRecorder.ColourTag.GRADED_BT709,
                withAudio = r.withAudio,
                realtimeTimestamps = realtime,
                location = r.location,
                threadPriority = Process.THREAD_PRIORITY_DISPLAY,
                queueCapacity = queueFor(app.rawboy.device.DeviceMemory.totalMegabytes),
                binnedDemosaic = r.binnedDemosaic,
                viewfinder = r.viewfinder,
                zoomOf = r.zoom,
            ).let { c ->
                if (r.flat) c.copy(gainOf = { f -> c.gainOf(f) * 2f.pow(r.flatGainEv()) }) else c
            }
            val recorder = LiveRawVideoRecorder(context, config)
            val take = RawVideoTake(recorder, displayName.substringBeforeLast('.'), outW, outH, r.fps, bitrate, realtime, r.flat)
            recorder.onRecordingLive = { take.liveAtMs = SystemClock.uptimeMillis() }
            if (r.motionData && sensors != null && realtime) {
                take.motion = startMotion(context, take, r, crop, outW, outH, sensors)
                take.motion?.let { m -> recorder.onPresented = m::onEncoded }
            }
            if (!recorder.start()) {
                take.motion?.abort()
                Log.w(TAG, "RAW video: no encoder started (${encoders.joinToString { "${it.mime}${if (it.tenBit) " 10-bit" else ""}" }})")
                return null
            }
            Log.i(TAG, "RAW video ${take.name}: ${take.header}, crop ${crop.width}x${crop.height}+${crop.x}+${crop.y}, rotation $rotation")
            return take
        }

        /** The take's motion data: frames are the raw [crop], so the lens's intrinsics are scaled and shifted into it. */
        private fun startMotion(
            context: Context,
            take: RawVideoTake,
            r: Request,
            crop: RawVideoFormat.CropRect,
            fileWidth: Int,
            fileHeight: Int,
            sensors: MotionSensors,
        ): MotionRecording? {
            val inf = r.info
            val dir = context.getExternalFilesDir("motion") ?: return null
            val active = inf.characteristics.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE)
            // Intrinsics and OIS shifts are in active-array pixels; the raw buffer may be a scaled mode of it.
            val scale = if (active != null && active.width() > 0) inf.rawSize.width.toFloat() / active.width() else 1f
            return MotionRecording.start(
                context, sensors, File(dir, "${take.name}.motion"), take.name,
                MotionLens(
                    inf.label, inf.openId, inf.physicalId, inf.isFront, inf.sensorOrientation,
                    Size(crop.width, crop.height), 1f, 1f, inf.characteristics,
                ),
                turns = ((r.deviceDegrees / 90) % 4 + 4) % 4,
                // The file's own size (as turned): the stabilized copy is made at it, and the intrinsics (in the crop's
                // pixels, its active array) are scaled to it.
                width = fileWidth,
                height = fileHeight,
                flat = r.flat,
                fps = r.fps,
                bitrate = take.bitrate,
                horizonLock = r.horizonLock,
                activeArray = intArrayOf(0, 0, crop.width, crop.height),
                pixelScale = scale,
                originX = crop.x.toFloat(),
                originY = crop.y.toFloat(),
            )
        }
    }
}
