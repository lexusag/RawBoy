package app.rawboy.export

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import android.util.Log
import android.view.Surface
import app.rawboy.gl.OffscreenDeveloper
import app.rawboy.gl.PreviewImage
import app.rawboy.gl.ShaderParams
import java.io.File
import java.io.IOException

/**
 * A silent MP4 made of developed photos, one a frame: a timelapse. Each photo is developed on the GPU straight into the video
 * encoder's surface (HEVC, or H.264 where the phone has no HEVC of that size), so no pixel comes back to the CPU. All calls on one
 * thread, [close] included; without a [finish] the file isn't playable.
 */
class FrameClip(private val file: File, private val width: Int, private val height: Int, private val fps: Int) : AutoCloseable {
    private val encoder: MediaCodec
    private var input: Surface? = null
    private var muxer: MediaMuxer? = null
    private var developer: OffscreenDeveloper? = null
    private val info = MediaCodec.BufferInfo()
    private var track = -1
    private var written = 0

    /** Frames of the clip so far. */
    var frames = 0
        private set

    init {
        encoder = encoderFor(MediaFormat.MIMETYPE_VIDEO_HEVC) ?: encoderFor(MediaFormat.MIMETYPE_VIDEO_AVC)
            ?: throw IOException("No video encoder for $width x $height")
        try {
            input = encoder.createInputSurface()
            encoder.start()
            muxer = MediaMuxer(file.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        } catch (t: Throwable) {
            close()
            throw t
        }
    }

    private fun encoderFor(mime: String): MediaCodec? {
        val codec = runCatching { MediaCodec.createEncoderByType(mime) }.getOrNull() ?: return null
        // AVC needs more for the same picture.
        val wanted = (width.toDouble() * height * fps * if (mime == MediaFormat.MIMETYPE_VIDEO_HEVC) BITS_PER_PIXEL else BITS_PER_PIXEL * 1.5).toInt()
        return try {
            val bitrate = codec.codecInfo.getCapabilitiesForType(mime).videoCapabilities?.bitrateRange?.clamp(wanted) ?: wanted
            val format = MediaFormat.createVideoFormat(mime, width, height).apply {
                setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
                setInteger(MediaFormat.KEY_BIT_RATE, bitrate)
                setInteger(MediaFormat.KEY_FRAME_RATE, fps)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
                setInteger(MediaFormat.KEY_BITRATE_MODE, MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_VBR)
                setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
                setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT709)
                setInteger(MediaFormat.KEY_COLOR_TRANSFER, MediaFormat.COLOR_TRANSFER_SDR_VIDEO)
                setInteger(MediaFormat.KEY_COLOR_RANGE, MediaFormat.COLOR_RANGE_LIMITED)
            }
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            codec
        } catch (e: Exception) {
            Log.w(TAG, "encoder $mime refused ${width}x$height", e)
            codec.release()
            null
        }
    }

    /** Develops a photo from its downscaled [preview] and adds it as the next frame. */
    fun add(params: ShaderParams, preview: PreviewImage) {
        val dev = developer ?: OffscreenDeveloper(preview.fullWidth, preview.fullHeight, recordable = true).also {
            developer = it
            it.attach(input!!)
        }
        dev.setImageSize(preview.fullWidth, preview.fullHeight)
        dev.developPreview(params, preview, width, height)
        repeat()
    }

    /** Adds the last picture once more. */
    fun repeat() {
        val dev = developer ?: throw IllegalStateException("No picture yet")
        drain(false)
        dev.present(frames * NANOS / fps)
        frames++
        drain(false)
    }

    /** Ends the clip: the file is whole after this. */
    fun finish() {
        // A frame still on its way into the encoder is lost if the stream ends at once.
        val deadline = System.currentTimeMillis() + LAST_FRAME_WAIT_MS
        while (written < frames && System.currentTimeMillis() < deadline) {
            drain(false)
            if (written < frames) Thread.sleep(5)
        }
        encoder.signalEndOfInputStream()
        drain(true)
        if (written == 0) throw IOException("The encoder gave no frames")
        muxer?.stop()
        Log.i(TAG, "clip ${width}x$height: $frames frames, $written written")
    }

    private fun drain(end: Boolean) {
        val out = muxer ?: return
        val deadline = System.currentTimeMillis() + END_WAIT_MS
        while (true) {
            val o = encoder.dequeueOutputBuffer(info, if (end) TIMEOUT_US else 0)
            when {
                o == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                    if (!end) return
                    if (System.currentTimeMillis() > deadline) throw IOException("The encoder didn't end")
                }
                o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    track = out.addTrack(encoder.outputFormat)
                    out.start()
                }
                o >= 0 -> {
                    if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0 && info.size > 0 && track >= 0) {
                        val buffer = encoder.getOutputBuffer(o) ?: throw IOException("The encoder lost a frame")
                        buffer.position(info.offset).limit(info.offset + info.size)
                        out.writeSampleData(track, buffer, info)
                        written++
                    }
                    encoder.releaseOutputBuffer(o, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
                }
            }
        }
    }

    override fun close() {
        runCatching { developer?.close() }
        developer = null
        runCatching { encoder.stop() }
        runCatching { encoder.release() }
        input?.release()
        input = null
        // Throws when it was never started or is stopped already; either way it lets go of the file.
        runCatching { muxer?.release() }
        muxer = null
    }

    private companion object {
        const val TAG = "RawBoyClip"
        const val BITS_PER_PIXEL = 0.12
        const val NANOS = 1_000_000_000L
        const val TIMEOUT_US = 10_000L
        const val LAST_FRAME_WAIT_MS = 2_000L
        const val END_WAIT_MS = 10_000L
    }
}
