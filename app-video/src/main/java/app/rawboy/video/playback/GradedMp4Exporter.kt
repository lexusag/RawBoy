package app.rawboy.video.playback

import android.content.ContentValues
import android.content.Context
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import android.net.Uri
import android.os.Environment
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import android.util.Log
import android.view.Surface
import app.rawboy.auto.looks.Look
import app.rawboy.develop.DevelopParams
import app.rawboy.film.FilmData
import app.rawboy.film.FilmStocks
import app.rawboy.gl.RawPreviewFrames
import app.rawboy.gl.RawVideoFrameRenderer
import app.rawboy.gl.ShaderParams
import app.rawboy.lens.LensInfo
import app.rawboy.lens.LensTransform
import app.rawboy.rawvideo.VideoDenoise
import app.rawboy.video.capture.TakeSummary
import app.rawboy.video.raw.RawVideoNative
import app.rawboy.video.raw.RbrawFormat
import app.rawboy.video.raw.RbrawFrameMeta
import app.rawboy.video.raw.RbrawHeader
import java.io.File
import java.io.FileInputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.CancellationException
import kotlin.math.abs
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Offline GPU-accelerated `.rbraw` + synced `.wav` -> graded H.264/AAC `.mp4` exporter.
 *
 * Renders every RAW frame through RawBoy's [RawVideoFrameRenderer] (exact Film/AgX pipeline) into
 * a hardware `video/avc` [MediaCodec] Surface, encodes time-aligned 48 kHz PCM audio to AAC, and
 * muxes directly into public `Movies/RawBoy Video/<take>_<look>.mp4` via [MediaStore.Video].
 */
object GradedMp4Exporter {
    private const val TAG = "GradedMp4Exporter"

    data class Options(
        val look: Look,
        val exposureEv: Float = 0f,
        val warmth: Float = 0f,
        val maxLongEdge: Int = 1920,
        val bitrateBps: Int = 24_000_000,
        /** Write here instead of into `Movies/RawBoy Video` (the stabilized export's intermediate). */
        val outputFile: File? = null,
        /** Added to the file name before the extension, e.g. the size ("4K"). */
        val nameTag: String = "",
        /** Extra clockwise rotation (0/90/180/270) added to header.sensorOrientation. */
        val extraRotationDeg: Int = 0,
        /** RAW takes only: temporal + spatial denoise from each frame's noise profile (`shaders/video_denoise.frag`). */
        val denoise: VideoDenoise.Level = VideoDenoise.Level.OFF,
    )

    data class Result(
        val uri: Uri,
        val displayName: String,
        val framesEncoded: Int,
        val width: Int,
        val height: Int,
    )

    fun exportToMovies(
        context: Context,
        take: TakeSummary,
        options: Options,
        isCancelled: () -> Boolean = { false },
        onProgress: (done: Int, total: Int) -> Unit,
    ): Result {
        val ints = IntArray(20)
        val floats = FloatArray(66)
        val longs = LongArray(2)
        val strings = Array(2) { "" }
        val readerHandle = RawVideoNative.readerOpen(take.rbrawFile.absolutePath, ints, floats, longs, strings)
        require(readerHandle != 0L) { "Cannot open ${take.rbrawFile.name}" }

        var pfd: ParcelFileDescriptor? = null
        var muxer: MediaMuxer? = null
        var videoEncoder: MediaCodec? = null
        var audioEncoder: MediaCodec? = null
        var inputSurface: Surface? = null
        var renderer: RawVideoFrameRenderer? = null
        var pcmReader: SyncedPcmReader? = null
        var mediaUri: Uri? = null
        var muxerStarted = false
        val outFile = options.outputFile

        val resolver = context.contentResolver
        try {
            val header = RbrawHeader.fromNative(ints, floats, longs, strings)
            val frameCount = header.frameCount
            require(frameCount > 0) { "Take has 0 frames" }

            val fps = header.targetFpsNum.coerceIn(12, 60)
            val frameStepNs = 1_000_000_000L / fps
            val rotation = ((header.sensorOrientation + options.extraRotationDeg) % 360 + 360) % 360
            val swap = rotation % 180 != 0
            val fullW = if (swap) header.cropHeight else header.cropWidth
            val fullH = if (swap) header.cropWidth else header.cropHeight
            val (outW, outH) = computeExportSize(fullW, fullH, options.maxLongEdge)

            val filmData: FilmData? = options.look.film?.let { id ->
                FilmStocks.byId(context, id)?.let { stock ->
                    runCatching { FilmStocks.load(context, stock) }.getOrNull()
                }
            }

            val safeLookId = options.look.id.replace(Regex("[^a-zA-Z0-9_-]"), "_")
            val displayName = "${take.id}_${safeLookId}${options.nameTag}.mp4"
            val values = ContentValues().apply {
                put(MediaStore.Video.Media.DISPLAY_NAME, displayName)
                put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
                put(MediaStore.Video.Media.RELATIVE_PATH, "${Environment.DIRECTORY_MOVIES}/RawBoy Video")
                put(MediaStore.Video.Media.IS_PENDING, 1)
            }
            val uri: Uri
            if (outFile != null) {
                outFile.parentFile?.mkdirs()
                outFile.delete()
                muxer = MediaMuxer(outFile.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
                uri = Uri.fromFile(outFile)
            } else {
                uri = resolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values)
                    ?: error("MediaStore insert failed for $displayName")
                mediaUri = uri
                pfd = resolver.openFileDescriptor(uri, "rw")
                    ?: error("Cannot open file descriptor for $uri")
                muxer = MediaMuxer(pfd.fileDescriptor, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            }

            val vEnc = createVideoEncoder(outW, outH, fps, options.bitrateBps)
            videoEncoder = vEnc
            inputSurface = vEnc.createInputSurface()
            vEnc.start()
            renderer = RawVideoFrameRenderer(inputSurface, outW, outH)

            val wavFile = take.wavFile?.takeIf { it.exists() && it.length() > 44 }
            val sampleRate = header.audioSampleRate.coerceIn(8000, 96000)
            val channels = header.audioChannels.coerceIn(1, 2)
            val hasAudio = wavFile != null
            if (wavFile != null) {
                val aEnc = createAudioEncoder(sampleRate, channels)
                audioEncoder = aEnc
                aEnc.start()
                pcmReader = SyncedPcmReader(wavFile, header.audioOffsetUs, sampleRate, channels)
            }

            var videoTrack = -1
            var audioTrack = -1
            var lastMuxVideoPtsUs = Long.MIN_VALUE
            var lastMuxAudioPtsUs = Long.MIN_VALUE
            val pendingPackets = ArrayDeque<BufferedPacket>()
            val bufferInfo = MediaCodec.BufferInfo()

            fun writeOrQueue(isVideo: Boolean, data: ByteBuffer, info: MediaCodec.BufferInfo) {
                if (info.size <= 0 || (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0) return
                val ptsUs = if (isVideo) {
                    val p = if (lastMuxVideoPtsUs == Long.MIN_VALUE) info.presentationTimeUs
                    else max(info.presentationTimeUs, lastMuxVideoPtsUs + 1L)
                    lastMuxVideoPtsUs = p
                    p
                } else {
                    val p = if (lastMuxAudioPtsUs == Long.MIN_VALUE) info.presentationTimeUs
                    else max(info.presentationTimeUs, lastMuxAudioPtsUs + 1L)
                    lastMuxAudioPtsUs = p
                    p
                }

                if (muxerStarted) {
                    val track = if (isVideo) videoTrack else audioTrack
                    if (track >= 0) {
                        data.position(info.offset)
                        data.limit(info.offset + info.size)
                        val outInfo = MediaCodec.BufferInfo().apply {
                            set(0, info.size, ptsUs, info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM.inv())
                        }
                        muxer.writeSampleData(track, data, outInfo)
                    }
                } else {
                    val copy = ByteArray(info.size)
                    data.position(info.offset)
                    data.get(copy)
                    pendingPackets.addLast(
                        BufferedPacket(
                            isVideo = isVideo,
                            bytes = copy,
                            ptsUs = ptsUs,
                            flags = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM.inv(),
                        ),
                    )
                }
            }

            fun maybeStartMuxer(forceWithoutAudio: Boolean = false) {
                if (muxerStarted) return
                if (videoTrack >= 0 && (!hasAudio || audioTrack >= 0 || forceWithoutAudio)) {
                    muxer.start()
                    muxerStarted = true
                    while (pendingPackets.isNotEmpty()) {
                        val pkt = pendingPackets.removeFirst()
                        val track = if (pkt.isVideo) videoTrack else audioTrack
                        if (track >= 0) {
                            val buf = ByteBuffer.wrap(pkt.bytes)
                            val outInfo = MediaCodec.BufferInfo().apply {
                                set(0, pkt.bytes.size, pkt.ptsUs, pkt.flags)
                            }
                            muxer.writeSampleData(track, buf, outInfo)
                        }
                    }
                }
            }

            fun drainEncoder(codec: MediaCodec, isVideo: Boolean, waitForEos: Boolean) {
                val timeoutUs = if (waitForEos) 10_000L else 0L
                var eosRetries = 0
                while (true) {
                    val outIdx = codec.dequeueOutputBuffer(bufferInfo, timeoutUs)
                    when {
                        outIdx == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                            if (!waitForEos || ++eosRetries > 500) return
                        }
                        outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            val fmt = codec.outputFormat
                            if (isVideo) {
                                if (videoTrack < 0) videoTrack = muxer.addTrack(fmt)
                            } else {
                                if (audioTrack < 0) audioTrack = muxer.addTrack(fmt)
                            }
                            maybeStartMuxer()
                        }
                        outIdx >= 0 -> {
                            eosRetries = 0
                            val outBuf = codec.getOutputBuffer(outIdx)
                            if (outBuf != null) {
                                writeOrQueue(isVideo, outBuf, bufferInfo)
                            }
                            val isEos = (bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0
                            codec.releaseOutputBuffer(outIdx, false)
                            if (isEos) return
                        }
                    }
                }
            }

            var audioEosSent = false
            val pcmStaging = ByteBuffer.allocate(8192)
            fun pumpAudioUpTo(targetPtsUs: Long, sendEos: Boolean) {
                val aEnc = audioEncoder ?: return
                val pcm = pcmReader ?: return
                while (!audioEosSent) {
                    drainEncoder(aEnc, isVideo = false, waitForEos = false)
                    val ptsUs = pcm.currentPtsUs
                    val reachedLimit = pcm.eof || ptsUs > targetPtsUs
                    if (reachedLimit && !sendEos) break

                    if (reachedLimit) {
                        val inIdx = aEnc.dequeueInputBuffer(5_000L)
                        if (inIdx < 0) continue
                        aEnc.queueInputBuffer(inIdx, 0, 0, ptsUs, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        audioEosSent = true
                        break
                    }

                    val bytesRead = pcm.readInto(pcmStaging)
                    if (bytesRead <= 0) {
                        if (!sendEos) break
                        val inIdx = aEnc.dequeueInputBuffer(5_000L)
                        if (inIdx < 0) continue
                        aEnc.queueInputBuffer(inIdx, 0, 0, ptsUs, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        audioEosSent = true
                        break
                    }

                    val inIdx = aEnc.dequeueInputBuffer(if (sendEos) 5_000L else 5_000L)
                    if (inIdx < 0) {
                        // Should not happen with 5 ms wait + drain, but retry after draining
                        drainEncoder(aEnc, isVideo = false, waitForEos = false)
                        val retryIdx = aEnc.dequeueInputBuffer(10_000L)
                        if (retryIdx < 0) break
                        val inBuf = aEnc.getInputBuffer(retryIdx) ?: break
                        inBuf.clear()
                        pcmStaging.flip()
                        val copyLen = min(inBuf.remaining(), pcmStaging.remaining())
                        pcmStaging.limit(copyLen)
                        inBuf.put(pcmStaging)
                        aEnc.queueInputBuffer(retryIdx, 0, copyLen, ptsUs, 0)
                    } else {
                        val inBuf = aEnc.getInputBuffer(inIdx) ?: break
                        inBuf.clear()
                        pcmStaging.flip()
                        val copyLen = min(inBuf.remaining(), pcmStaging.remaining())
                        pcmStaging.limit(copyLen)
                        inBuf.put(pcmStaging)
                        aEnc.queueInputBuffer(inIdx, 0, copyLen, ptsUs, 0)
                    }
                }
                drainEncoder(aEnc, isVideo = false, waitForEos = sendEos)
            }

            val raw16Buffer = ByteBuffer.allocateDirect(header.cropWidth * header.cropHeight * 2)
                .order(ByteOrder.nativeOrder())
            val rawFrames = RawPreviewFrames(poolSize = 1)
            val metaLongs = LongArray(3)
            val metaInts = IntArray(6)
            val metaFloats = FloatArray(10)

            val frame0TsNs = RawVideoNative.readerFrameTimestamp(readerHandle, 0)
            var lastVideoPtsNs = -1L
            var lastBoostEv = Float.NaN
            var currentShaderParams: ShaderParams? = null
            var framesEncoded = 0
            val denoise = VideoDenoise.strengthOf(options.denoise)

            for (i in 0 until frameCount) {
                if (isCancelled()) throw CancellationException("MP4 export cancelled")

                val shadingArr = RawVideoNative.readerReadFrame(
                    readerHandle, i, raw16Buffer, metaLongs, metaInts, metaFloats,
                ) ?: continue
                val sCols = metaInts[4]
                val sRows = metaInts[5]
                val meta = RbrawFrameMeta(
                    frameIndex = metaInts[0],
                    timestampNs = metaLongs[0],
                    exposureTimeNs = metaLongs[1],
                    frameDurationNs = metaLongs[2],
                    iso = metaInts[1],
                    postRawBoost = metaInts[2],
                    focusDistance = metaFloats[0],
                    blackLevel = floatArrayOf(metaFloats[1], metaFloats[2], metaFloats[3], metaFloats[4]),
                    asShotNeutral = floatArrayOf(metaFloats[5], metaFloats[6], metaFloats[7]),
                    noiseProfile = floatArrayOf(metaFloats[8], metaFloats[9]),
                    flags = metaInts[3],
                    shadingCols = sCols,
                    shadingRows = sRows,
                    shading = if (sCols > 0 && sRows > 0 && shadingArr.isNotEmpty()) shadingArr else null,
                )

                val boostEv = boostToEv(meta.postRawBoost)
                if (currentShaderParams == null || abs(boostEv - lastBoostEv) >= 0.08f) {
                    lastBoostEv = boostEv
                    currentShaderParams = buildShaderParams(fullW, fullH, filmData, options.exposureEv, options.warmth, boostEv)
                }

                val rawRelNs = if (frame0TsNs > 0L && meta.timestampNs >= frame0TsNs) {
                    meta.timestampNs - frame0TsNs
                } else {
                    i * frameStepNs
                }
                val ptsNs = if (lastVideoPtsNs < 0L) 0L else max(rawRelNs, lastVideoPtsNs + 1_000_000L)
                lastVideoPtsNs = ptsNs

                rawFrames.offer(
                    plane = raw16Buffer,
                    width = header.cropWidth,
                    height = header.cropHeight,
                    rowStride = header.cropWidth * 2,
                    cfa = header.cfaPattern,
                    black = meta.blackLevel,
                    white = header.whiteLevel.toFloat(),
                    neutral = meta.asShotNeutral,
                    colorRowMajor = header.cameraToSrgbDoubles,
                    extraBlack = header.extraBlack,
                    shading = meta.shading,
                    shadingCols = meta.shadingCols,
                    shadingRows = meta.shadingRows,
                    timestampNs = meta.timestampNs,
                )
                val rf = rawFrames.take() ?: continue
                try {
                    renderer.renderFrame(
                        frame = rf,
                        rotation = rotation,
                        params = currentShaderParams,
                        presentationTimeNs = ptsNs,
                        frameIndex = i,
                        denoise = denoise,
                        noiseProfile = meta.noiseProfile,
                        iso = meta.iso,
                    )
                } finally {
                    rawFrames.recycle(rf)
                }
                framesEncoded++

                drainEncoder(vEnc, isVideo = true, waitForEos = false)
                if (hasAudio) {
                    pumpAudioUpTo(ptsNs / 1_000L + 100_000L, sendEos = false)
                }
                onProgress(i + 1, frameCount)
            }

            // Finalize video stream
            vEnc.signalEndOfInputStream()
            drainEncoder(vEnc, isVideo = true, waitForEos = true)

            // Finalize audio stream clamped to video duration (+1 frame grace)
            if (hasAudio) {
                val totalVideoUs = ((lastVideoPtsNs.coerceAtLeast(0L) + frameStepNs) / 1_000L)
                pumpAudioUpTo(totalVideoUs, sendEos = true)
            }
            maybeStartMuxer(forceWithoutAudio = true)

            if (muxerStarted) {
                muxer.stop()
                muxerStarted = false
            }

            if (outFile == null) {
                values.clear()
                values.put(MediaStore.Video.Media.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
                mediaUri = null // keep saved file
            }

            Log.i(TAG, "Exported graded MP4 $displayName ($framesEncoded frames, ${outW}x$outH)")
            return Result(uri = uri, displayName = displayName, framesEncoded = framesEncoded, width = outW, height = outH)
        } catch (t: Throwable) {
            mediaUri?.let { runCatching { resolver.delete(it, null, null) } }
            outFile?.let { runCatching { it.delete() } }
            throw t
        } finally {
            runCatching { pcmReader?.close() }
            runCatching { renderer?.close() }
            runCatching { inputSurface?.release() }
            runCatching { videoEncoder?.stop() }
            runCatching { videoEncoder?.release() }
            runCatching { audioEncoder?.stop() }
            runCatching { audioEncoder?.release() }
            runCatching {
                if (muxerStarted) muxer?.stop()
                muxer?.release()
            }
            runCatching { pfd?.close() }
            RawVideoNative.readerClose(readerHandle)
        }
    }

    internal fun computeExportSize(uprightW: Int, uprightH: Int, maxLongEdge: Int): Pair<Int, Int> {
        val longEdge = max(uprightW, uprightH).coerceAtLeast(16)
        val scale = min(1.0, maxLongEdge.toDouble() / longEdge.toDouble())
        val w = ((uprightW * scale).roundToInt() and 7.inv()).coerceAtLeast(16)
        val h = ((uprightH * scale).roundToInt() and 7.inv()).coerceAtLeast(16)
        return w to h
    }

    internal fun createVideoEncoder(width: Int, height: Int, fps: Int, bitrateBps: Int): MediaCodec {
        val mime = MediaFormat.MIMETYPE_VIDEO_AVC
        fun configure(withProfile: Boolean): MediaCodec {
            val codec = MediaCodec.createEncoderByType(mime)
            try {
                val clampedBitrate = runCatching {
                    codec.codecInfo.getCapabilitiesForType(mime).videoCapabilities?.bitrateRange?.clamp(bitrateBps)
                }.getOrNull() ?: bitrateBps
                val format = MediaFormat.createVideoFormat(mime, width, height).apply {
                    setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
                    setInteger(MediaFormat.KEY_BIT_RATE, clampedBitrate)
                    setInteger(MediaFormat.KEY_FRAME_RATE, fps)
                    setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
                    setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
                    setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT709)
                    setInteger(MediaFormat.KEY_COLOR_TRANSFER, MediaFormat.COLOR_TRANSFER_SDR_VIDEO)
                    setInteger(MediaFormat.KEY_COLOR_RANGE, MediaFormat.COLOR_RANGE_LIMITED)
                    if (withProfile) {
                        setInteger(MediaFormat.KEY_PROFILE, MediaCodecInfo.CodecProfileLevel.AVCProfileHigh)
                    }
                }
                codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                return codec
            } catch (t: Throwable) {
                runCatching { codec.release() }
                throw t
            }
        }
        return runCatching { configure(withProfile = true) }.getOrElse { configure(withProfile = false) }
    }

    private fun createAudioEncoder(sampleRate: Int, channels: Int): MediaCodec {
        val mime = MediaFormat.MIMETYPE_AUDIO_AAC
        val codec = MediaCodec.createEncoderByType(mime)
        try {
            val format = MediaFormat.createAudioFormat(mime, sampleRate, channels).apply {
                setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
                setInteger(MediaFormat.KEY_BIT_RATE, if (channels >= 2) 256_000 else 128_000)
                setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16 * 1024)
            }
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            return codec
        } catch (t: Throwable) {
            runCatching { codec.release() }
            throw t
        }
    }

    internal fun buildShaderParams(
        fullW: Int,
        fullH: Int,
        filmData: FilmData?,
        exposureEv: Float,
        warmth: Float,
        boostEv: Float,
    ): ShaderParams {
        val baseTemp = 5500f
        val asShot = DevelopParams(temperature = baseTemp, tint = 0f)
        val p = DevelopParams(
            exposure = (exposureEv + boostEv).coerceIn(-5f, 5f),
            temperature = (baseTemp + warmth * 45f).coerceIn(2000f, 12000f),
            tint = 0f,
            contrast = if (filmData == null) 12f else 0f,
            saturation = if (filmData == null) 10f else 0f,
            film = filmData?.stock?.id,
            filmAmount = if (filmData != null) 100f else 0f,
            filmGrain = if (filmData != null) 45f else 0f,
            halation = if (filmData != null) 70f else 0f,
        )
        val lensTransform = LensTransform(LensInfo.none(fullW, fullH), p)
        return ShaderParams.from(
            p = p,
            asShot = asShot,
            lut = null,
            lens = lensTransform,
            base = null,
            bloomSources = null,
            skinMask = null,
            grainSizeScale = 1f,
            grainStrength = 1f,
            film = filmData,
        )
    }

    private fun boostToEv(postRawBoost: Int): Float {
        val ratio = (postRawBoost / 100f).coerceIn(1f, 8f)
        return (ln(ratio.toDouble()) / ln(2.0)).toFloat()
    }

    private class BufferedPacket(
        val isVideo: Boolean,
        val bytes: ByteArray,
        val ptsUs: Long,
        val flags: Int,
    )

    /** Streams 16-bit PCM from a WAV file shifted by [audioOffsetUs] so sample 0 aligns with video frame 0. */
    private class SyncedPcmReader(
        wavFile: File,
        audioOffsetUs: Long,
        private val sampleRate: Int,
        channels: Int,
    ) : AutoCloseable {
        private val frameBytes = channels * 2
        private val fis = FileInputStream(wavFile)
        private val scratch = ByteArray(8192)
        private var leadSilenceBytes: Long
        private var samplesEmitted = 0L
        var eof = false
            private set

        val currentPtsUs: Long
            get() = (samplesEmitted * 1_000_000L) / sampleRate.toLong()

        init {
            val shiftFrames = RbrawFormat.audioOffsetSamples(audioOffsetUs, sampleRate)
            leadSilenceBytes = if (shiftFrames > 0L) shiftFrames * frameBytes else 0L
            var skip = 44L + if (shiftFrames < 0L) (-shiftFrames) * frameBytes else 0L
            while (skip > 0L) {
                val n = fis.skip(skip)
                if (n <= 0L) {
                    eof = true
                    break
                }
                skip -= n
            }
        }

        fun readInto(dst: ByteBuffer): Int {
            dst.clear()
            val maxBytes = (dst.capacity() / frameBytes) * frameBytes
            if (maxBytes <= 0) return 0

            if (leadSilenceBytes > 0L) {
                val n = min(min(maxBytes.toLong(), scratch.size.toLong()), leadSilenceBytes).toInt()
                val aligned = (n / frameBytes) * frameBytes
                if (aligned > 0) {
                    scratch.fill(0, 0, aligned)
                    dst.put(scratch, 0, aligned)
                    leadSilenceBytes -= aligned
                    samplesEmitted += aligned / frameBytes
                    return aligned
                }
            }

            if (eof) return 0
            val want = min(maxBytes, scratch.size)
            val n = fis.read(scratch, 0, want)
            if (n <= 0) {
                eof = true
                return 0
            }
            val aligned = (n / frameBytes) * frameBytes
            if (aligned <= 0) {
                eof = true
                return 0
            }
            dst.put(scratch, 0, aligned)
            samplesEmitted += aligned / frameBytes
            return aligned
        }

        override fun close() {
            runCatching { fis.close() }
        }
    }
}
