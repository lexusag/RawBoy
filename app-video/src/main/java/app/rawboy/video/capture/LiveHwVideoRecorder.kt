package app.rawboy.video.capture

import android.content.Context
import android.net.Uri
import android.os.Environment
import app.rawboy.gl.RawPreviewFrames
import app.rawboy.rawvideo.LiveRawVideoRecorder
import app.rawboy.rawvideo.RawVideoFormat
import app.rawboy.rawvideo.RecorderRules
import app.rawboy.video.raw.RbrawFormat
import app.rawboy.video.raw.RbrawWriterStats
import java.nio.ByteBuffer
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Live hardware-accelerated DirectLog recorder: streams sensor linear Bayer RAW straight through `:engine`'s GPU
 * demosaic + Apple Log (Rec.2020) pass into the phone's hardware 10-bit HEVC or AV1 encoder, muxed with live AAC sound
 * into a standard `.mp4` under `Movies/RawBoy Video/`.
 *
 * The recording itself (warm-up before the file starts, key-frame start, `CLOCK_BOOTTIME` sound cut) is the engine's
 * [LiveRawVideoRecorder], shared with RawBoy Camera's RAW video; this keeps RawBoy Video's codec and bitrate presets,
 * file names and stats.
 */
class LiveHwVideoRecorder(
    context: Context,
    codec: RbrawFormat.RecordingCodec,
    bitratePreset: RbrawFormat.HwBitratePreset,
    crop: RbrawFormat.CropRect,
    sensorWidth: Int,
    sensorHeight: Int,
    rotation: Int,
    fps: Int,
    withAudio: Boolean,
    /** True when the camera's `SENSOR_TIMESTAMP` is `CLOCK_BOOTTIME` (`SENSOR_INFO_TIMESTAMP_SOURCE_REALTIME`). */
    realtimeTimestamps: Boolean = true,
    /** The monitor's frames: it draws from the recorder's uploads ([LiveRawVideoRecorder.Config.viewfinder]). */
    viewfinder: RawPreviewFrames? = null,
) {
    data class HwEncoderCaps(
        val hevcName: String?,
        val hevc10Bit: Boolean,
        val av1Name: String?,
        val av110Bit: Boolean,
    )

    data class Result(
        val displayName: String,
        val uri: Uri?,
        val framesWritten: Int,
        val droppedFrames: Int,
        val bytesWritten: Long,
        val durationSec: Double,
        val actualFps: Double,
        val avgMBps: Double,
        val error: String?,
        /** Sensor timestamp of the file's first frame (ns), 0 if nothing was written. */
        val fileStartSensorNs: Long = 0L,
    )

    private val recorder: LiveRawVideoRecorder

    /** File name in `Movies/RawBoy Video/` (e.g. `VID_20261218_120000_Log_HEVC.mp4`). */
    val displayName: String

    /** Encoded output dimensions (already turned upright with [rotation]). */
    val outputWidth: Int
    val outputHeight: Int

    /** Target encoder bitrate in bit/s. */
    val bitrateBps: Int

    /** Forwarded to [LiveRawVideoRecorder.onPresented] for `MotionRecording.onEncoded`. */
    var onPresented: ((sensorNs: Long, filePtsNs: Long, zoom: Float) -> Unit)?
        get() = recorder.onPresented
        set(value) {
            recorder.onPresented = value
        }

    init {
        val swap = rotation % 180 != 0
        val (outW, outH) = RawVideoFormat.encoderSize(
            if (swap) crop.height else crop.width,
            if (swap) crop.width else crop.height,
        )
        outputWidth = outW
        outputHeight = outH
        bitrateBps = bitratePreset.bitrateFor(crop, fps)
        val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
        val isAv1 = codec == RbrawFormat.RecordingCodec.LOG_AV1
        val tag = if (isAv1) "Log_AV1" else "Log_HEVC"
        displayName = "VID_${stamp}_$tag.mp4"
        val mime = if (isAv1) RecorderRules.MIME_AV1 else RecorderRules.MIME_HEVC
        val caps = LiveRawVideoRecorder.queryHardwareEncoders()
        // HEVC without a hardware encoder tries the platform's own as before (createEncoderByType); AV1 needs hardware.
        val available = if (isAv1) caps.available else caps.available + mime
        recorder = LiveRawVideoRecorder(
            context,
            LiveRawVideoRecorder.Config(
                mode = LiveRawVideoRecorder.OutputMode.AppleLog,
                output = LiveRawVideoRecorder.Output.Media(
                    relativePath = "${Environment.DIRECTORY_MOVIES}/RawBoy Video",
                    displayName = displayName,
                ),
                crop = RawVideoFormat.CropRect(crop.x, crop.y, crop.width, crop.height),
                sensorWidth = sensorWidth,
                sensorHeight = sensorHeight,
                rotation = rotation,
                outputWidth = outW,
                outputHeight = outH,
                fps = fps,
                bitrateBps = bitrateBps,
                iFrameIntervalSec = bitratePreset.iFrameIntervalSec,
                encoders = RecorderRules.encoderOrder(
                    preferred = mime,
                    wantTenBit = true,
                    hasTenBit = caps.tenBit(mime),
                    available = available,
                    avcFallback = false,
                ),
                colour = LiveRawVideoRecorder.ColourTag.LOG_BT2020,
                withAudio = withAudio,
                realtimeTimestamps = realtimeTimestamps,
                threadName = "RawBoyVideo-hwenc",
                viewfinder = viewfinder,
            ),
        )
    }

    /** Starts the hardware video (+ optional AAC audio) encoder threads. Returns true on success. */
    fun start(): Boolean = recorder.start()

    /** Non-blocking frame submission from Camera2's `onRawImage` thread into the FIFO pool. */
    fun submitFrame(
        plane: ByteBuffer,
        width: Int,
        height: Int,
        rowStride: Int,
        cfa: Int,
        black: FloatArray,
        white: Float,
        neutral: FloatArray,
        colorRowMajor: DoubleArray,
        extraBlack: Float,
        shading: FloatArray?,
        shadingCols: Int,
        shadingRows: Int,
        timestampNs: Long,
        postRawBoost: Int,
    ): Boolean = recorder.submitFrame(
        plane, width, height, rowStride, cfa, black, white, neutral, colorRowMajor, extraBlack,
        shading, shadingCols, shadingRows, timestampNs, postRawBoost,
    )

    /** The frame just submitted, shown by the monitor without a copy of its own ([LiveRawVideoRecorder.showLast]). */
    fun showLast(viewfinder: RawPreviewFrames) = recorder.showLast(viewfinder)

    fun stats(): RbrawWriterStats {
        val s = recorder.stats()
        return RbrawWriterStats(
            framesWritten = s.framesWritten,
            droppedFrames = s.droppedFrames,
            queuedFrames = s.queuedFrames,
            maxQueueDepth = s.queueCapacity,
            ringCapacity = s.queueCapacity,
            bytesWritten = s.bytesWritten,
            throughputMBps = s.throughputMBps,
            lastPackMs = 0.0,
            ioError = s.failed,
        )
    }

    /** Stops encoding, flushes EOS, finalizes the MP4 in MediaStore, and releases resources. */
    fun stop(): Result {
        val r = recorder.stop()
        return Result(
            displayName = r.displayName,
            uri = r.uri,
            framesWritten = r.framesWritten,
            droppedFrames = r.droppedFrames,
            bytesWritten = r.bytesWritten,
            durationSec = r.durationSec,
            actualFps = r.actualFps,
            avgMBps = r.avgMBps,
            error = r.error,
            fileStartSensorNs = r.fileStartSensorNs,
        )
    }

    companion object {
        /** Probes available hardware HEVC and AV1 encoders on this device (Tensor G3/G4 exposes both). */
        fun queryHardwareEncoders(): HwEncoderCaps {
            val caps = LiveRawVideoRecorder.queryHardwareEncoders()
            return HwEncoderCaps(caps.hevcName, caps.hevc10Bit, caps.av1Name, caps.av110Bit)
        }
    }
}
