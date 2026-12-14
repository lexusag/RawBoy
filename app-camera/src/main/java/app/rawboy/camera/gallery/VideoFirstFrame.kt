package app.rawboy.camera.gallery

import android.content.Context
import android.graphics.Bitmap
import android.graphics.ImageFormat
import android.graphics.Matrix
import android.media.Image
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.util.Log
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * A video's first frame decoded with MediaCodec into YUV buffers and converted here: the system's thumbnailer timed
 * out (FrameDecoder error -110) on RawBoy Camera's 10-bit HEVC takes on the Pixel 9 Pro, so the shutter button and
 * the gallery had no picture for them. 8-bit and 10-bit (P010) output, BT.709 limited range (a Flat take shows flat).
 */
internal object VideoFirstFrame {
    private const val TAG = "RawBoyGallery"
    private const val TIMEOUT_US = 10_000L
    private const val MAX_WAIT_MS = 3_000L

    fun decode(context: Context, uri: Uri, maxSide: Int): Bitmap? {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            extractor.setDataSource(context, uri, null)
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true
            } ?: return null
            extractor.selectTrack(track)
            val format = extractor.getTrackFormat(track)
            val rotation = if (format.containsKey(MediaFormat.KEY_ROTATION)) format.getInteger(MediaFormat.KEY_ROTATION) else 0
            format.setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible)
            val c = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
            codec = c
            c.configure(format, null, null, 0)
            c.start()
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            val deadline = System.currentTimeMillis() + MAX_WAIT_MS
            while (System.currentTimeMillis() < deadline) {
                if (!inputDone) {
                    val i = c.dequeueInputBuffer(TIMEOUT_US)
                    if (i >= 0) {
                        val n = extractor.readSampleData(c.getInputBuffer(i)!!, 0)
                        if (n < 0) {
                            c.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            c.queueInputBuffer(i, 0, n, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }
                val o = c.dequeueOutputBuffer(info, TIMEOUT_US)
                if (o < 0) continue
                if (info.size <= 0 && info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return null
                val bitmap = c.getOutputImage(o)?.use { toBitmap(it, maxSide) }
                c.releaseOutputBuffer(o, false)
                if (bitmap != null) return rotate(bitmap, rotation)
            }
            Log.w(TAG, "no first frame for $uri within $MAX_WAIT_MS ms")
            return null
        } catch (e: Exception) {
            Log.w(TAG, "first frame of $uri failed", e)
            return null
        } finally {
            runCatching { codec?.stop() }
            runCatching { codec?.release() }
            extractor.release()
        }
    }

    /**
     * Averages [image] (YUV 4:2:0, 8-bit or 16-bit samples) down to at most [maxSide]: up to 4x4 samples per output
     * pixel, since a single sample per pixel showed the take's grain as coloured speckles.
     */
    private fun toBitmap(image: Image, maxSide: Int): Bitmap? {
        val crop = image.cropRect
        val w = crop.width()
        val h = crop.height()
        if (w <= 0 || h <= 0 || image.planes.size < 3) return null
        val scale = max(1f, max(w, h) / maxSide.toFloat())
        val outW = (w / scale).roundToInt().coerceAtLeast(1)
        val outH = (h / scale).roundToInt().coerceAtLeast(1)
        val (yP, uP, vP) = image.planes
        // 10-bit output can come labelled YUV_420_888 with 2-byte luma samples: reading one byte of each gave noise.
        val tenBit = image.format == ImageFormat.YCBCR_P010 || yP.pixelStride >= 2
        val taps = scale.toInt().coerceIn(1, 4)
        val pixels = IntArray(outW * outH)
        for (oy in 0 until outH) {
            for (ox in 0 until outW) {
                var rs = 0f
                var gs = 0f
                var bs = 0f
                for (ty in 0 until taps) {
                    val y = crop.top + ((oy + (ty + 0.5f) / taps) * scale).toInt().coerceAtMost(h - 1)
                    for (tx in 0 until taps) {
                        val x = crop.left + ((ox + (tx + 0.5f) / taps) * scale).toInt().coerceAtMost(w - 1)
                        val l = (sample(yP, x, y, tenBit) - 16f) * 1.164f
                        val u = sample(uP, x / 2, y / 2, tenBit) - 128f
                        val v = sample(vP, x / 2, y / 2, tenBit) - 128f
                        rs += l + 1.793f * v
                        gs += l - 0.213f * u - 0.533f * v
                        bs += l + 2.112f * u
                    }
                }
                val n = (taps * taps).toFloat()
                val r = (rs / n).roundToInt().coerceIn(0, 255)
                val g = (gs / n).roundToInt().coerceIn(0, 255)
                val b = (bs / n).roundToInt().coerceIn(0, 255)
                pixels[oy * outW + ox] = (0xFF shl 24) or (r shl 16) or (g shl 8) or b
            }
        }
        return Bitmap.createBitmap(pixels, outW, outH, Bitmap.Config.ARGB_8888)
    }

    /** One sample as 8-bit (P010 keeps its 10 bits at the top of 16). */
    private fun sample(plane: Image.Plane, x: Int, y: Int, tenBit: Boolean): Float {
        val i = y * plane.rowStride + x * plane.pixelStride
        val buf = plane.buffer
        return if (tenBit) {
            val lo = buf.get(i).toInt() and 0xFF
            val hi = buf.get(i + 1).toInt() and 0xFF
            ((hi shl 8) or lo) / 256f
        } else {
            (buf.get(i).toInt() and 0xFF).toFloat()
        }
    }

    private fun rotate(b: Bitmap, degrees: Int): Bitmap =
        if (degrees % 360 == 0) b else Bitmap.createBitmap(b, 0, 0, b.width, b.height, Matrix().apply { postRotate(degrees.toFloat()) }, true)
}
