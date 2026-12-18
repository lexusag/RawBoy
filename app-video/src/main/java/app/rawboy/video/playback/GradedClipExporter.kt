package app.rawboy.video.playback

import android.content.ContentValues
import android.content.Context
import android.graphics.SurfaceTexture
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.net.Uri
import android.opengl.GLES11Ext
import android.opengl.GLES30
import android.os.Environment
import android.os.Handler
import android.os.HandlerThread
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import android.util.Log
import android.view.Surface
import app.rawboy.film.FilmData
import app.rawboy.film.FilmStocks
import app.rawboy.gl.RawVideoFrameRenderer
import app.rawboy.gl.VideoTransfer
import java.nio.ByteBuffer
import java.util.concurrent.CancellationException
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Grades a recorded video ([VideoClip]: RawBoy Video's Log HEVC / AV1 clips, or any MP4 the phone decodes) into a new
 * H.264 BT.709 MP4 in `Movies/RawBoy Video`, through the same develop as the player ([RawVideoFrameRenderer]).
 *
 * The clip is decoded by the platform decoder into a [SurfaceTexture] in the renderer's own GL context, each frame
 * goes through [RawVideoFrameRenderer.renderExternalFrame] into the encoder's surface, and the clip's sound is copied
 * across untouched (no re-encode). Run on a background thread.
 */
object GradedClipExporter {
    private const val TAG = "GradedClipExporter"
    private const val FRAME_WAIT_MS = 2_500L

    fun exportToMovies(
        context: Context,
        clip: VideoClip,
        transfer: VideoTransfer,
        options: GradedMp4Exporter.Options,
        isCancelled: () -> Boolean = { false },
        onProgress: (done: Int, total: Int) -> Unit,
    ): GradedMp4Exporter.Result {
        val resolver = context.contentResolver
        val source = Uri.parse(clip.uri)
        val extractor = MediaExtractor()
        var audioExtractor: MediaExtractor? = null
        var decoder: MediaCodec? = null
        var encoder: MediaCodec? = null
        var inputSurface: Surface? = null
        var renderer: RawVideoFrameRenderer? = null
        var surfaceTexture: SurfaceTexture? = null
        var decoderSurface: Surface? = null
        var frameThread: HandlerThread? = null
        var texture = 0
        var pfd: ParcelFileDescriptor? = null
        var muxer: MediaMuxer? = null
        var muxerStarted = false
        var mediaUri: Uri? = null
        try {
            extractor.setDataSource(context, source, null)
            val videoIndex = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true
            } ?: error("${clip.displayName} has no video track")
            extractor.selectTrack(videoIndex)
            val videoFormat = extractor.getTrackFormat(videoIndex)
            val mime = videoFormat.getString(MediaFormat.KEY_MIME)!!

            val rotation = ((clip.rotation % 360) + 360) % 360
            val (outW, outH) = GradedMp4Exporter.computeExportSize(clip.uprightWidth, clip.uprightHeight, options.maxLongEdge)
            val fps = clip.fps.roundToInt().coerceIn(12, 60)
            val total = VideoClipRules.frameCount(clip.durationMs, clip.fps)

            val filmData: FilmData? = options.look.film?.let { id ->
                FilmStocks.byId(context, id)?.let { stock -> runCatching { FilmStocks.load(context, stock) }.getOrNull() }
            }
            val params = GradedMp4Exporter.buildShaderParams(
                clip.uprightWidth, clip.uprightHeight, filmData, options.exposureEv, options.warmth, boostEv = 0f,
            )

            val displayName = VideoClipRules.gradedName(clip.displayName, options.look.id, options.nameTag)
            val outFile = options.outputFile
            val values = ContentValues().apply {
                put(MediaStore.Video.Media.DISPLAY_NAME, displayName)
                put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
                put(MediaStore.Video.Media.RELATIVE_PATH, "${Environment.DIRECTORY_MOVIES}/RawBoy Video")
                put(MediaStore.Video.Media.IS_PENDING, 1)
            }
            val uri: Uri
            val mux: MediaMuxer
            if (outFile != null) {
                outFile.parentFile?.mkdirs()
                outFile.delete()
                mux = MediaMuxer(outFile.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
                uri = Uri.fromFile(outFile)
            } else {
                uri = resolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values)
                    ?: error("MediaStore insert failed for $displayName")
                mediaUri = uri
                val fd = resolver.openFileDescriptor(uri, "rw") ?: error("Cannot open $uri")
                pfd = fd
                mux = MediaMuxer(fd.fileDescriptor, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            }
            muxer = mux

            // Sound is copied as it is: its track goes in before the muxer starts (when the encoder's format is known).
            var audioTrack = -1
            val audioEx = MediaExtractor().also { audioExtractor = it }
            runCatching {
                audioEx.setDataSource(context, source, null)
                val a = (0 until audioEx.trackCount).firstOrNull {
                    audioEx.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
                }
                if (a != null) {
                    audioEx.selectTrack(a)
                    audioTrack = mux.addTrack(audioEx.getTrackFormat(a))
                }
            }.onFailure { Log.w(TAG, "Sound not copied from ${clip.displayName}", it) }

            val enc = GradedMp4Exporter.createVideoEncoder(outW, outH, fps, options.bitrateBps)
            encoder = enc
            val encSurface = enc.createInputSurface()
            inputSurface = encSurface
            enc.start()
            // Makes its EGL context current on this thread: the decoder's texture lives in it.
            val r = RawVideoFrameRenderer(encSurface, outW, outH)
            renderer = r

            val ids = IntArray(1)
            GLES30.glGenTextures(1, ids, 0)
            texture = ids[0]
            GLES30.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, texture)
            GLES30.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
            GLES30.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
            GLES30.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
            GLES30.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
            GLES30.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, 0)

            // One permit per frame the decoder has drawn into the texture.
            val frameArrived = Semaphore(0)
            val thread = HandlerThread("RawBoy-clipframes").also { it.start() }
            frameThread = thread
            val st = SurfaceTexture(texture)
            surfaceTexture = st
            st.setOnFrameAvailableListener({ frameArrived.release() }, Handler(thread.looper))
            val outSurface = Surface(st)
            decoderSurface = outSurface

            // The renderer turns the frame itself ([rotation]): a decoder told the track's rotation would also turn the
            // texture's transform, and a half turn there can't be told apart from the usual flip.
            if (videoFormat.containsKey(MediaFormat.KEY_ROTATION)) videoFormat.setInteger(MediaFormat.KEY_ROTATION, 0)
            val dec = MediaCodec.createDecoderByType(mime)
            decoder = dec
            dec.configure(videoFormat, outSurface, null, 0)
            dec.start()

            val texMatrix = FloatArray(16)
            val info = MediaCodec.BufferInfo()
            val encInfo = MediaCodec.BufferInfo()
            var videoTrack = -1
            var lastPtsUs = Long.MIN_VALUE
            var firstSourceUs = -1L
            var lastSourceUs = 0L

            fun drainEncoder(untilEos: Boolean) {
                var idle = 0
                while (true) {
                    val idx = enc.dequeueOutputBuffer(encInfo, if (untilEos) 10_000L else 0L)
                    when {
                        idx == MediaCodec.INFO_TRY_AGAIN_LATER -> if (!untilEos || ++idle > 500) return
                        idx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            if (videoTrack < 0) {
                                videoTrack = mux.addTrack(enc.outputFormat)
                                mux.start()
                                muxerStarted = true
                            }
                        }
                        idx >= 0 -> {
                            idle = 0
                            val buf = enc.getOutputBuffer(idx)
                            val config = (encInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0
                            if (buf != null && encInfo.size > 0 && !config && muxerStarted) {
                                val pts = if (lastPtsUs == Long.MIN_VALUE) encInfo.presentationTimeUs
                                else max(encInfo.presentationTimeUs, lastPtsUs + 1L)
                                lastPtsUs = pts
                                buf.position(encInfo.offset)
                                buf.limit(encInfo.offset + encInfo.size)
                                val out = MediaCodec.BufferInfo().apply {
                                    set(0, encInfo.size, pts, encInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM.inv())
                                }
                                mux.writeSampleData(videoTrack, buf, out)
                            }
                            val eos = (encInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0
                            enc.releaseOutputBuffer(idx, false)
                            if (eos) return
                        }
                    }
                }
            }

            var inputDone = false
            var outputDone = false
            var frames = 0
            var lastPtsNs = -1L
            while (!outputDone) {
                if (isCancelled()) throw CancellationException("Clip export cancelled")
                if (!inputDone) {
                    val inIdx = dec.dequeueInputBuffer(10_000L)
                    if (inIdx >= 0) {
                        val inBuf = dec.getInputBuffer(inIdx)!!
                        val n = extractor.readSampleData(inBuf, 0)
                        if (n < 0) {
                            dec.queueInputBuffer(inIdx, 0, 0, 0L, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            dec.queueInputBuffer(inIdx, 0, n, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }
                val outIdx = dec.dequeueOutputBuffer(info, 10_000L)
                if (outIdx < 0) continue
                val eos = (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0
                val render = info.size > 0 || !eos
                frameArrived.drainPermits()
                dec.releaseOutputBuffer(outIdx, render)
                if (render) {
                    if (frameArrived.tryAcquire(FRAME_WAIT_MS, TimeUnit.MILLISECONDS)) {
                        st.updateTexImage()
                        st.getTransformMatrix(texMatrix)
                        if (firstSourceUs < 0) firstSourceUs = info.presentationTimeUs
                        lastSourceUs = info.presentationTimeUs
                        val relNs = (info.presentationTimeUs - firstSourceUs).coerceAtLeast(0L) * 1_000L
                        val ptsNs = if (lastPtsNs < 0L) 0L else max(relNs, lastPtsNs + 1_000_000L)
                        lastPtsNs = ptsNs
                        r.renderExternalFrame(
                            textureId = texture,
                            texMatrix = texMatrix,
                            frameWidth = clip.width,
                            frameHeight = clip.height,
                            transfer = transfer,
                            rotation = rotation,
                            params = params,
                            presentationTimeNs = ptsNs,
                            frameIndex = frames,
                        )
                        frames++
                        drainEncoder(untilEos = false)
                        onProgress(frames, max(total, frames))
                    } else {
                        Log.w(TAG, "Decoded frame at ${info.presentationTimeUs} us never reached the texture; skipped")
                    }
                }
                if (eos) outputDone = true
            }
            require(frames > 0) { "No frames decoded from ${clip.displayName}" }
            enc.signalEndOfInputStream()
            drainEncoder(untilEos = true)
            check(muxerStarted) { "The encoder produced nothing" }

            // Sound over the same span as the picture, shifted like it.
            if (audioTrack >= 0 && firstSourceUs >= 0) {
                val buf = ByteBuffer.allocateDirect(1 shl 20)
                val aInfo = MediaCodec.BufferInfo()
                val endUs = lastSourceUs + (1_000_000L / fps)
                var lastAudioUs = Long.MIN_VALUE
                while (true) {
                    val n = audioEx.readSampleData(buf, 0)
                    if (n < 0) break
                    val t = audioEx.sampleTime
                    if (t > endUs) break
                    if (t >= firstSourceUs) {
                        val pts = max(t - firstSourceUs, if (lastAudioUs == Long.MIN_VALUE) 0L else lastAudioUs + 1L)
                        lastAudioUs = pts
                        val keyFrame = (audioEx.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC) != 0
                        aInfo.set(0, n, pts, if (keyFrame) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0)
                        mux.writeSampleData(audioTrack, buf, aInfo)
                    }
                    audioEx.advance()
                }
            }

            mux.stop()
            muxerStarted = false
            if (outFile == null) {
                values.clear()
                values.put(MediaStore.Video.Media.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
                mediaUri = null
            }
            Log.i(TAG, "Graded ${clip.displayName} -> $displayName ($frames frames, ${outW}x$outH, $transfer)")
            return GradedMp4Exporter.Result(uri = uri, displayName = displayName, framesEncoded = frames, width = outW, height = outH)
        } catch (t: Throwable) {
            mediaUri?.let { runCatching { resolver.delete(it, null, null) } }
            options.outputFile?.let { runCatching { it.delete() } }
            throw t
        } finally {
            runCatching { decoder?.stop() }
            runCatching { decoder?.release() }
            runCatching { decoderSurface?.release() }
            runCatching { surfaceTexture?.release() }
            if (texture != 0) runCatching { GLES30.glDeleteTextures(1, intArrayOf(texture), 0) }
            runCatching { renderer?.close() }
            runCatching { inputSurface?.release() }
            runCatching { encoder?.stop() }
            runCatching { encoder?.release() }
            runCatching {
                if (muxerStarted) muxer?.stop()
                muxer?.release()
            }
            runCatching { pfd?.close() }
            runCatching { extractor.release() }
            runCatching { audioExtractor?.release() }
            frameThread?.quitSafely()
        }
    }
}
