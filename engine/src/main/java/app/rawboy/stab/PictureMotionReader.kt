package app.rawboy.stab

import android.content.Context
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import app.rawboy.motion.MotionData
import java.io.IOException
import kotlin.math.max

/**
 * Measures a finished video's camera motion from its picture ([PictureMotion]), for videos recorded without gyro data:
 * decodes it once, keeps a [PictureMotion.WIDTH]-ish grey copy of each frame's luma and the step from the frame
 * before, and hands back [MotionData] for [Stabilizer.render]. The video must be stored upright (no rotation tag), as
 * RawBoy's graded exports are.
 */
object PictureMotionReader {
    private const val TIMEOUT_US = 10_000L

    /**
     * The motion of [video]; [fps] and [bitrate] are written into the header for the renderer. [onProgress] gets the
     * share decoded (0..1) and may throw to cancel.
     */
    fun read(context: Context, video: Uri, fps: Int, bitrate: Int, onProgress: (Float) -> Unit = {}): MotionData {
        val extractor = MediaExtractor()
        var decoder: MediaCodec? = null
        try {
            extractor.setDataSource(context, video, null)
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true
            } ?: throw IOException("no video track")
            extractor.selectTrack(track)
            val format = extractor.getTrackFormat(track)
            val width = format.getInteger(MediaFormat.KEY_WIDTH)
            val height = format.getInteger(MediaFormat.KEY_HEIGHT)
            val durationUs = if (format.containsKey(MediaFormat.KEY_DURATION)) format.getLong(MediaFormat.KEY_DURATION) else 0L
            format.setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible)
            val codec = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
            decoder = codec
            codec.configure(format, null, null, 0)
            codec.start()

            // Whole-pixel steps so each grey pixel averages a k x k block of the source's luma.
            val k = max(1, width / PictureMotion.WIDTH)
            val greyW = width / k
            val greyH = height / k
            val steps = ArrayList<PictureMotion.Step>()
            val pts = ArrayList<Long>()
            var previous: GreyFrame? = null
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false
            while (!outputDone) {
                if (!inputDone) {
                    val i = codec.dequeueInputBuffer(TIMEOUT_US)
                    if (i >= 0) {
                        val n = extractor.readSampleData(codec.getInputBuffer(i)!!, 0)
                        if (n < 0) {
                            codec.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            codec.queueInputBuffer(i, 0, n, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }
                val o = codec.dequeueOutputBuffer(info, TIMEOUT_US)
                if (o < 0) continue
                if (info.size > 0) {
                    val grey = codec.getOutputImage(o)?.use { image ->
                        val plane = image.planes[0]
                        val buf = plane.buffer
                        val row = plane.rowStride
                        val step = plane.pixelStride
                        val crop = image.cropRect
                        val px = FloatArray(greyW * greyH)
                        for (y in 0 until greyH) for (x in 0 until greyW) {
                            var sum = 0
                            for (j in 0 until k) {
                                val base = (crop.top + y * k + j) * row + (crop.left + x * k) * step
                                for (i in 0 until k) sum += buf.get(base + i * step).toInt() and 0xFF
                            }
                            px[y * greyW + x] = sum.toFloat() / (k * k)
                        }
                        GreyFrame(greyW, greyH, px)
                    }
                    if (grey != null) {
                        previous?.let { steps += PictureMotion.estimate(it, grey) }
                        previous = grey
                        pts += info.presentationTimeUs * 1000
                        if (durationUs > 0) onProgress((info.presentationTimeUs.toFloat() / durationUs).coerceIn(0f, 1f))
                    }
                }
                codec.releaseOutputBuffer(o, false)
                if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) outputDone = true
            }
            if (pts.size < 4) throw IOException("too few frames decoded")
            return PictureMotion.motionData(steps, pts.toLongArray(), width, height, greyW, fps, bitrate)
        } finally {
            runCatching { decoder?.stop() }
            runCatching { decoder?.release() }
            extractor.release()
        }
    }
}
