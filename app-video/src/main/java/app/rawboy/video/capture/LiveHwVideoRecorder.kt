package app.rawboy.video.capture

import android.annotation.SuppressLint
import android.content.ContentValues
import android.content.Context
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.AudioTimestamp
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.media.MediaMuxer
import android.media.MediaRecorder
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.provider.MediaStore
import android.util.Log
import android.view.Surface
import app.rawboy.gl.RawPreviewFrames
import app.rawboy.gl.RawVideoFrameRenderer
import app.rawboy.video.raw.RbrawFormat
import app.rawboy.video.raw.RbrawWriterStats
import java.nio.ByteBuffer
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.max
import kotlin.math.min

/**
 * Live hardware-accelerated DirectLog recorder: streams sensor linear Bayer RAW straight through
 * `:engine`'s GPU demosaic + Apple Log (Rec.2020) pass ([RawVideoFrameRenderer.renderLogFrame])
 * into the device's hardware 10-bit HEVC or AV1 [MediaCodec] ASIC, muxed with live AAC audio into
 * a standard `.mp4` under `Movies/RawBoy Video/`.
 *
 * The file starts only once the pipeline runs smoothly: the first frames after [start] go through the whole path
 * (queue, GPU, encoder) as a warm-up whose output is thrown away, because the first second used to skip 5-10 frames
 * (the Log pass compiling, the frame pool being allocated, the encoder spinning up). When [WARM_SMOOTH_FRAMES] frames
 * in a row arrived with no drop and no backlog, the recorder asks the encoder for a key frame and the MP4 begins at it;
 * audio is cut to the same moment through `CLOCK_BOOTTIME` ([realtimeTimestamps]: the camera's timestamps are on it).
 */
class LiveHwVideoRecorder(
    private val context: Context,
    private val codec: RbrawFormat.RecordingCodec,
    private val bitratePreset: RbrawFormat.HwBitratePreset,
    private val crop: RbrawFormat.CropRect,
    private val sensorWidth: Int,
    private val sensorHeight: Int,
    private val rotation: Int,
    private val fps: Int,
    private val withAudio: Boolean,
    /** True when the camera's `SENSOR_TIMESTAMP` is `CLOCK_BOOTTIME` (`SENSOR_INFO_TIMESTAMP_SOURCE_REALTIME`). */
    private val realtimeTimestamps: Boolean = true,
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
    )

    private val rawQueue = RawPreviewFrames(poolSize = QUEUE_CAPACITY, fifo = true)
    private val running = AtomicBoolean(false)
    private val stopping = AtomicBoolean(false)
    private val ioError = AtomicBoolean(false)
    @Volatile
    private var errorMsg: String? = null

    private val framesWritten = AtomicInteger(0)
    private val droppedFrames = AtomicInteger(0)
    private val bytesWritten = AtomicLong(0L)
    @Volatile
    private var throughputMBps: Double = 0.0
    @Volatile
    private var firstTsNs: Long = 0L
    @Volatile
    private var lastTsNs: Long = 0L

    private var displayName: String = ""
    private var mediaUri: Uri? = null
    private var pfd: ParcelFileDescriptor? = null
    private var muxer: MediaMuxer? = null
    private val muxerLock = Any()
    @Volatile
    private var muxerStarted = false
    private var videoTrack = -1
    private var audioTrack = -1
    private var hasAudioTrack = false
    private var lastMuxVideoPtsUs = Long.MIN_VALUE
    private var lastMuxAudioPtsUs = Long.MIN_VALUE

    /** Encoder timestamp (µs) of the first frame meant for the file: earlier packets are the warm-up. */
    @Volatile
    private var keepFromPtsUs = Long.MAX_VALUE

    /** Encoder timestamp (µs) of the key frame the file starts at, under [muxerLock]; -1 while warming up. */
    private var muxBaseUs = -1L

    /** Sensor timestamp of the warm-up's first frame: encoder timestamps count from it. */
    @Volatile
    private var encoderZeroTsNs = 0L

    /** `CLOCK_BOOTTIME` minus the sensor clock (0 when the camera's timestamps are already on it). */
    @Volatile
    private var sensorToBootNs = 0L

    /** `CLOCK_BOOTTIME` of the file's first frame, 0 until the file has started: the audio is cut to it. */
    @Volatile
    private var fileStartBootNs = 0L
    private val pendingPackets = ArrayDeque<BufferedPacket>()

    private var videoEncoder: MediaCodec? = null
    private var inputSurface: Surface? = null
    private var audioEncoder: MediaCodec? = null
    private var audioRecord: AudioRecord? = null
    private var videoThread: Thread? = null
    private var audioThread: Thread? = null
    private var useTenBit = false
    private var outWidth = 0
    private var outHeight = 0

    /** Starts the hardware video (+ optional AAC audio) encoder threads. Returns true on success. */
    fun start(): Boolean {
        if (!running.compareAndSet(false, true)) return false
        try {
            val swap = rotation % 180 != 0
            val rawOutW = if (swap) crop.height else crop.width
            val rawOutH = if (swap) crop.width else crop.height
            outWidth = (rawOutW and 7.inv()).coerceAtLeast(16)
            outHeight = (rawOutH and 7.inv()).coerceAtLeast(16)

            val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
            val tag = if (codec == RbrawFormat.RecordingCodec.LOG_AV1) "Log_AV1" else "Log_HEVC"
            displayName = "VID_${stamp}_$tag.mp4"

            val values = ContentValues().apply {
                put(MediaStore.Video.Media.DISPLAY_NAME, displayName)
                put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
                put(MediaStore.Video.Media.RELATIVE_PATH, "${Environment.DIRECTORY_MOVIES}/RawBoy Video")
                put(MediaStore.Video.Media.IS_PENDING, 1)
            }
            val resolver = context.contentResolver
            val uri = resolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values)
                ?: error("MediaStore insert failed for $displayName")
            mediaUri = uri
            val fd = resolver.openFileDescriptor(uri, "rw")
                ?: error("Cannot open output descriptor for $displayName")
            pfd = fd
            muxer = MediaMuxer(fd.fileDescriptor, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)

            val bitrateBps = bitratePreset.bitrateFor(crop, fps)
            val (enc, tenBit) = createHardwareVideoEncoder(
                codec = codec,
                width = outWidth,
                height = outHeight,
                fps = fps,
                bitrateBps = bitrateBps,
                iFrameIntervalSec = bitratePreset.iFrameIntervalSec,
            )
            videoEncoder = enc
            useTenBit = tenBit
            inputSurface = enc.createInputSurface()
            enc.start()

            if (withAudio) {
                startAudioPipeline()
            }

            videoThread = Thread(::videoEncodeLoop, "RawBoyVideo-hwenc").apply { start() }
            Log.i(TAG, "Started live $tag ${outWidth}x$outHeight @ ${fps}fps, ${bitrateBps / 1_000_000} Mbps, 10bit=$tenBit")
            return true
        } catch (t: Throwable) {
            Log.e(TAG, "Failed to start LiveHwVideoRecorder", t)
            errorMsg = t.message ?: "Failed to start hardware encoder"
            ioError.set(true)
            cleanupOnFailure()
            return false
        }
    }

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
    ): Boolean {
        if (!running.get() || stopping.get() || ioError.get()) return false
        if (!realtimeTimestamps && sensorToBootNs == 0L) sensorToBootNs = SystemClock.elapsedRealtimeNanos() - timestampNs
        // The first offer allocates the pool (QUEUE_CAPACITY sensor-size direct buffers, ~25 MB each at 4080x3072),
        // which counts against the Java heap: end the take cleanly instead of crashing the camera thread.
        val queued = try {
            rawQueue.offer(
                plane = plane,
                width = width,
                height = height,
                rowStride = rowStride,
                cfa = cfa,
                black = black,
                white = white,
                neutral = neutral,
                colorRowMajor = colorRowMajor,
                extraBlack = extraBlack,
                shading = shading,
                shadingCols = shadingCols,
                shadingRows = shadingRows,
                timestampNs = timestampNs,
                postRawBoost = postRawBoost,
            )
        } catch (oom: OutOfMemoryError) {
            Log.e(TAG, "Out of memory for the frame queue", oom)
            errorMsg = errorMsg ?: "Out of memory: recording stopped"
            ioError.set(true)
            return false
        }
        if (!queued) {
            droppedFrames.incrementAndGet()
            return false
        }
        return true
    }

    fun stats(): RbrawWriterStats = RbrawWriterStats(
        framesWritten = framesWritten.get(),
        droppedFrames = droppedFrames.get(),
        queuedFrames = rawQueue.queuedCount,
        maxQueueDepth = QUEUE_CAPACITY,
        ringCapacity = QUEUE_CAPACITY,
        bytesWritten = bytesWritten.get(),
        throughputMBps = throughputMBps,
        lastPackMs = 0.0,
        ioError = ioError.get(),
    )

    /** Stops encoding, flushes EOS, finalizes the MP4 in MediaStore, and releases resources. */
    fun stop(): Result {
        stopping.set(true)
        running.set(false)

        runCatching { videoThread?.join(5_000L) }
        runCatching { audioThread?.join(3_000L) }
        videoThread = null
        audioThread = null
        rawQueue.clear()

        synchronized(muxerLock) {
            maybeStartMuxerLocked(forceWithoutAudio = true)
            if (muxerStarted) {
                runCatching { muxer?.stop() }.onFailure {
                    Log.w(TAG, "muxer.stop failed", it)
                    errorMsg = errorMsg ?: it.message
                }
                muxerStarted = false
            }
            runCatching { muxer?.release() }
            muxer = null
        }

        runCatching { pfd?.close() }
        pfd = null

        val uri = mediaUri
        val written = framesWritten.get()
        if (uri != null) {
            if (written > 0 && !ioError.get()) {
                val values = ContentValues().apply { put(MediaStore.Video.Media.IS_PENDING, 0) }
                runCatching { context.contentResolver.update(uri, values, null, null) }
            } else {
                runCatching { context.contentResolver.delete(uri, null, null) }
            }
        }

        val durationSec = if (firstTsNs > 0L && lastTsNs > firstTsNs) {
            (lastTsNs - firstTsNs) / 1_000_000_000.0
        } else {
            written / fps.coerceAtLeast(1).toDouble()
        }
        val actualFps = if (durationSec > 0.05 && written > 1) (written - 1) / durationSec else fps.toDouble()
        val totalB = bytesWritten.get()
        val avgMBps = if (durationSec > 0.05) (totalB / (1024.0 * 1024.0)) / durationSec else throughputMBps

        return Result(
            displayName = displayName,
            uri = if (written > 0 && !ioError.get()) uri else null,
            framesWritten = written,
            droppedFrames = droppedFrames.get(),
            bytesWritten = totalB,
            durationSec = durationSec,
            actualFps = actualFps,
            avgMBps = avgMBps,
            error = errorMsg ?: if (written == 0) "No frames were encoded: nothing saved" else null,
        )
    }

    private fun videoEncodeLoop() {
        val enc = videoEncoder ?: return
        val surf = inputSurface ?: return
        val bufInfo = MediaCodec.BufferInfo()
        // Crop fractions are applied in the upright (post-rotation) texture space, so swap axes on 90°/270°.
        val swap = rotation % 180 != 0
        val cropFracX = (if (swap) crop.height.toFloat() / sensorHeight.coerceAtLeast(1)
        else crop.width.toFloat() / sensorWidth.coerceAtLeast(1)).coerceIn(0.05f, 1f)
        val cropFracY = (if (swap) crop.width.toFloat() / sensorWidth.coerceAtLeast(1)
        else crop.height.toFloat() / sensorHeight.coerceAtLeast(1)).coerceIn(0.05f, 1f)
        var renderer: RawVideoFrameRenderer? = null
        var lastPtsNs = -1L
        var windowStartNs = System.nanoTime()
        var windowBytes = 0L
        val framePeriodNs = 1_000_000_000L / fps.coerceAtLeast(1)

        // Warm-up: frames are encoded but kept out of the file until the pipeline keeps pace.
        var warming = true
        var goLive = false
        var warmFrames = 0
        var smoothFrames = 0
        var warmStartNs = 0L
        var prevTs = 0L
        var prevDrops = 0

        try {
            renderer = RawVideoFrameRenderer(surf, outWidth, outHeight, tenBit = useTenBit)
            renderer.prepareLog()
            while (!stopping.get() || rawQueue.queuedCount > 0) {
                val rf = rawQueue.poll(30L)
                if (rf == null) {
                    windowBytes += drainEncoder(enc, isVideo = true, bufInfo = bufInfo, waitForEos = false)
                    continue
                }
                try {
                    val ts = rf.timestampNs
                    if (encoderZeroTsNs == 0L) {
                        encoderZeroTsNs = ts
                        warmStartNs = System.nanoTime()
                    }
                    val relNs = max(0L, ts - encoderZeroTsNs)
                    val ptsNs = if (lastPtsNs < 0L) 0L else max(relNs, lastPtsNs + 1_000_000L)
                    lastPtsNs = ptsNs

                    if (goLive) {
                        // This frame opens the file: a key frame here, drops counted from here.
                        goLive = false
                        warming = false
                        keepFromPtsUs = ptsNs / 1000L
                        droppedFrames.set(0)
                        firstTsNs = ts
                        runCatching {
                            enc.setParameters(Bundle().apply { putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0) })
                        }.onFailure { Log.w(TAG, "Key frame request failed", it) }
                        Log.i(TAG, "Warm-up done after $warmFrames frames, ${(System.nanoTime() - warmStartNs) / 1_000_000} ms")
                    }
                    if (!warming) lastTsNs = ts

                    val gain = (rf.postRawBoost / 100f).coerceIn(1f, 8f)
                    renderer.renderLogFrame(
                        frame = rf,
                        rotation = rotation,
                        exposureGain = gain,
                        presentationTimeNs = ptsNs,
                        cropX = cropFracX,
                        cropY = cropFracY,
                    )

                    if (warming) {
                        warmFrames++
                        val drops = droppedFrames.get()
                        val onTime = prevTs != 0L && ts - prevTs < framePeriodNs * 3 / 2 && drops == prevDrops &&
                            rawQueue.queuedCount == 0
                        smoothFrames = if (onTime) smoothFrames + 1 else 0
                        prevTs = ts
                        prevDrops = drops
                        val timedOut = System.nanoTime() - warmStartNs > WARM_MAX_NS
                        if ((smoothFrames >= WARM_SMOOTH_FRAMES && warmFrames >= WARM_MIN_FRAMES) || timedOut) {
                            if (timedOut) Log.w(TAG, "Warm-up never settled ($smoothFrames smooth of $warmFrames): starting anyway")
                            goLive = true
                        }
                    }
                } finally {
                    rawQueue.recycle(rf)
                }

                windowBytes += drainEncoder(enc, isVideo = true, bufInfo = bufInfo, waitForEos = false)
                val nowNs = System.nanoTime()
                val dtSec = (nowNs - windowStartNs) / 1e9
                if (dtSec >= 0.4) {
                    throughputMBps = (windowBytes / (1024.0 * 1024.0)) / dtSec
                    windowStartNs = nowNs
                    windowBytes = 0L
                }
            }

            enc.signalEndOfInputStream()
            drainEncoder(enc, isVideo = true, bufInfo = bufInfo, waitForEos = true)
        } catch (t: Throwable) {
            Log.e(TAG, "Hardware video encode loop error", t)
            errorMsg = t.message ?: "Hardware encoder error"
            ioError.set(true)
        } finally {
            runCatching { renderer?.close() }
            runCatching { surf.release() }
            runCatching { enc.stop() }
            runCatching { enc.release() }
            inputSurface = null
            videoEncoder = null
        }
    }

    @SuppressLint("MissingPermission")
    private fun startAudioPipeline() {
        val sampleRate = AudioWavRecorder.SAMPLE_RATE
        val channelMask = AudioFormat.CHANNEL_IN_STEREO
        val minBuf = AudioRecord.getMinBufferSize(sampleRate, channelMask, AudioFormat.ENCODING_PCM_16BIT)
        if (minBuf <= 0) return
        val sources = intArrayOf(
            MediaRecorder.AudioSource.UNPROCESSED,
            MediaRecorder.AudioSource.CAMCORDER,
            MediaRecorder.AudioSource.MIC,
        )
        var rec: AudioRecord? = null
        for (src in sources) {
            val cand = runCatching {
                AudioRecord(src, sampleRate, channelMask, AudioFormat.ENCODING_PCM_16BIT, max(minBuf * 4, 32768))
            }.getOrNull()
            if (cand != null && cand.state == AudioRecord.STATE_INITIALIZED) {
                rec = cand
                break
            }
            cand?.release()
        }
        val activeRec = rec ?: return

        val aEnc = runCatching {
            val mime = MediaFormat.MIMETYPE_AUDIO_AAC
            val c = MediaCodec.createEncoderByType(mime)
            val fmt = MediaFormat.createAudioFormat(mime, sampleRate, 2).apply {
                setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
                setInteger(MediaFormat.KEY_BIT_RATE, 256_000)
                setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16 * 1024)
            }
            c.configure(fmt, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            c.start()
            c
        }.getOrNull()
        if (aEnc == null) {
            activeRec.release()
            return
        }

        audioRecord = activeRec
        audioEncoder = aEnc
        hasAudioTrack = true
        activeRec.startRecording()
        audioThread = Thread({ audioEncodeLoop(activeRec, aEnc, sampleRate) }, "RawBoyVideo-hwaud").apply { start() }
    }

    private fun audioEncodeLoop(rec: AudioRecord, aEnc: MediaCodec, sampleRate: Int) {
        val frameBytes = 4 // 16-bit stereo
        val bufInfo = MediaCodec.BufferInfo()
        val stamp = AudioTimestamp()
        // CLOCK_BOOTTIME of audio frame 0: AudioRecord's own timestamp once it has one, else when recording started.
        var bootAtFrame0Ns = SystemClock.elapsedRealtimeNanos()
        var stamped = false
        var framesRead = 0L
        // Sound read while the video warms up, until the file's start is known (bounded: oldest dropped).
        val held = ArrayDeque<ByteArray>()
        var heldFrames = 0L
        var heldFrame0 = 0L
        val maxHeldFrames = sampleRate.toLong() * (WARM_MAX_NS / 1_000_000_000L + 2L)
        // Frame index → µs in the file, fixed when the file starts.
        var fileOffsetNs = Long.MIN_VALUE
        var lastPtsUs = -1L

        fun feed(chunk: ByteArray, firstFrame: Long) {
            var offset = 0
            // Sound from before the file's first frame is cut.
            val framePtsNs0 = fileOffsetNs + firstFrame * 1_000_000_000L / sampleRate
            if (framePtsNs0 < 0L) {
                val skip = ((-framePtsNs0) * sampleRate + 999_999_999L) / 1_000_000_000L
                offset = (skip * frameBytes).coerceAtMost(chunk.size.toLong()).toInt()
            }
            while (offset < chunk.size) {
                val inIdx = aEnc.dequeueInputBuffer(10_000L)
                if (inIdx < 0) {
                    drainEncoder(aEnc, isVideo = false, bufInfo = bufInfo, waitForEos = false)
                    if (stopping.get() || ioError.get()) return
                    continue
                }
                val inBuf = aEnc.getInputBuffer(inIdx) ?: return
                inBuf.clear()
                val len = (min(inBuf.remaining(), chunk.size - offset) / frameBytes) * frameBytes
                inBuf.put(chunk, offset, len)
                val frame = firstFrame + offset / frameBytes
                val ptsUs = max((fileOffsetNs + frame * 1_000_000_000L / sampleRate) / 1000L, lastPtsUs + 1L)
                lastPtsUs = ptsUs
                aEnc.queueInputBuffer(inIdx, 0, len, ptsUs, 0)
                offset += len
                if (len == 0) break
            }
            drainEncoder(aEnc, isVideo = false, bufInfo = bufInfo, waitForEos = false)
        }

        try {
            while (!stopping.get() && !ioError.get()) {
                val pcm = ByteArray(4096)
                val n = rec.read(pcm, 0, pcm.size)
                if (n <= 0) continue
                val chunk = if (n == pcm.size) pcm else pcm.copyOf(n)
                val chunkFrame0 = framesRead
                framesRead += n / frameBytes

                if (!stamped && framesRead >= sampleRate / 10 &&
                    rec.getTimestamp(stamp, AudioTimestamp.TIMEBASE_BOOTTIME) == AudioRecord.SUCCESS &&
                    stamp.framePosition > 0 && stamp.nanoTime > 0
                ) {
                    bootAtFrame0Ns = stamp.nanoTime - stamp.framePosition * 1_000_000_000L / sampleRate
                    stamped = true
                }

                if (fileOffsetNs == Long.MIN_VALUE) {
                    val start = fileStartBootNs
                    if (start == 0L) {
                        if (held.isEmpty()) heldFrame0 = chunkFrame0
                        held.addLast(chunk)
                        heldFrames += n / frameBytes
                        while (heldFrames > maxHeldFrames && held.isNotEmpty()) {
                            val old = held.removeFirst()
                            heldFrames -= old.size / frameBytes
                            heldFrame0 += old.size / frameBytes
                        }
                        continue
                    }
                    fileOffsetNs = bootAtFrame0Ns - start
                    Log.i(TAG, "Audio cut at file start: offset ${fileOffsetNs / 1_000_000} ms (stamped=$stamped)")
                    var f = heldFrame0
                    while (held.isNotEmpty()) {
                        val c = held.removeFirst()
                        feed(c, f)
                        f += c.size / frameBytes
                    }
                    heldFrames = 0L
                }
                feed(chunk, chunkFrame0)
            }
            if (fileOffsetNs != Long.MIN_VALUE) {
                val eosPtsUs = max((fileOffsetNs + framesRead * 1_000_000_000L / sampleRate) / 1000L, lastPtsUs + 1L)
                val inIdx = aEnc.dequeueInputBuffer(20_000L)
                if (inIdx >= 0) {
                    aEnc.queueInputBuffer(inIdx, 0, 0, eosPtsUs, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                }
                drainEncoder(aEnc, isVideo = false, bufInfo = bufInfo, waitForEos = true)
            }
        } catch (t: Throwable) {
            Log.w(TAG, "Hardware audio encode loop warning", t)
        } finally {
            runCatching { rec.stop() }
            runCatching { rec.release() }
            runCatching { aEnc.stop() }
            runCatching { aEnc.release() }
            audioRecord = null
            audioEncoder = null
        }
    }

    private fun drainEncoder(
        codec: MediaCodec,
        isVideo: Boolean,
        bufInfo: MediaCodec.BufferInfo,
        waitForEos: Boolean,
    ): Long {
        var drainedBytes = 0L
        val timeoutUs = if (waitForEos) 10_000L else 0L
        var eosRetries = 0
        while (true) {
            val outIdx = codec.dequeueOutputBuffer(bufInfo, timeoutUs)
            when {
                outIdx == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                    if (!waitForEos || ++eosRetries > 250) return drainedBytes
                }
                outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    val fmt = codec.outputFormat
                    synchronized(muxerLock) {
                        val m = muxer
                        if (m != null) {
                            if (isVideo) {
                                if (videoTrack < 0) videoTrack = m.addTrack(fmt)
                            } else {
                                if (audioTrack < 0) audioTrack = m.addTrack(fmt)
                            }
                            maybeStartMuxerLocked(forceWithoutAudio = false)
                        }
                    }
                }
                outIdx >= 0 -> {
                    eosRetries = 0
                    val outBuf = codec.getOutputBuffer(outIdx)
                    if (outBuf != null && bufInfo.size > 0 && (bufInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0) {
                        if (writeOrQueueSample(isVideo, outBuf, bufInfo)) {
                            drainedBytes += bufInfo.size.toLong()
                            bytesWritten.addAndGet(bufInfo.size.toLong())
                            if (isVideo) framesWritten.incrementAndGet()
                        }
                    }
                    val isEos = (bufInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0
                    codec.releaseOutputBuffer(outIdx, false)
                    if (isEos) return drainedBytes
                }
            }
        }
    }

    /** Muxes (or holds until the muxer starts) one encoded packet. False for a warm-up packet, which is dropped. */
    private fun writeOrQueueSample(isVideo: Boolean, data: ByteBuffer, info: MediaCodec.BufferInfo): Boolean {
        synchronized(muxerLock) {
            if (isVideo && muxBaseUs < 0L) {
                val key = (info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME) != 0
                if (!key || info.presentationTimeUs < keepFromPtsUs) return false
                // The file starts here; the audio is cut to the same instant.
                muxBaseUs = info.presentationTimeUs
                fileStartBootNs = encoderZeroTsNs + muxBaseUs * 1000L + sensorToBootNs
                Log.i(TAG, "File starts at encoder ${muxBaseUs / 1000} ms (key frame asked at ${keepFromPtsUs / 1000} ms)")
            }
            val ptsUs = if (isVideo) {
                val rel = info.presentationTimeUs - muxBaseUs
                val p = if (lastMuxVideoPtsUs == Long.MIN_VALUE) rel
                else max(rel, lastMuxVideoPtsUs + 1L)
                lastMuxVideoPtsUs = p
                p
            } else {
                val p = if (lastMuxAudioPtsUs == Long.MIN_VALUE) info.presentationTimeUs
                else max(info.presentationTimeUs, lastMuxAudioPtsUs + 1L)
                lastMuxAudioPtsUs = p
                p
            }
            val cleanFlags = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM.inv()
            if (muxerStarted) {
                val m = muxer ?: return false
                val track = if (isVideo) videoTrack else audioTrack
                if (track >= 0) {
                    data.position(info.offset)
                    data.limit(info.offset + info.size)
                    val outInfo = MediaCodec.BufferInfo().apply { set(0, info.size, ptsUs, cleanFlags) }
                    m.writeSampleData(track, data, outInfo)
                }
            } else {
                val copy = ByteArray(info.size)
                data.position(info.offset)
                data.get(copy)
                pendingPackets.addLast(BufferedPacket(isVideo, copy, ptsUs, cleanFlags))
            }
            return true
        }
    }

    private fun maybeStartMuxerLocked(forceWithoutAudio: Boolean) {
        if (muxerStarted) return
        val m = muxer ?: return
        if (videoTrack >= 0 && (!hasAudioTrack || audioTrack >= 0 || forceWithoutAudio)) {
            m.start()
            muxerStarted = true
            while (pendingPackets.isNotEmpty()) {
                val pkt = pendingPackets.removeFirst()
                val track = if (pkt.isVideo) videoTrack else audioTrack
                if (track >= 0) {
                    val outInfo = MediaCodec.BufferInfo().apply { set(0, pkt.bytes.size, pkt.ptsUs, pkt.flags) }
                    m.writeSampleData(track, ByteBuffer.wrap(pkt.bytes), outInfo)
                }
            }
        }
    }

    private fun cleanupOnFailure() {
        running.set(false)
        stopping.set(true)
        runCatching { inputSurface?.release() }
        runCatching { videoEncoder?.release() }
        runCatching { audioRecord?.release() }
        runCatching { audioEncoder?.release() }
        runCatching { muxer?.release() }
        runCatching { pfd?.close() }
        mediaUri?.let { runCatching { context.contentResolver.delete(it, null, null) } }
        inputSurface = null
        videoEncoder = null
        audioRecord = null
        audioEncoder = null
        muxer = null
        pfd = null
        mediaUri = null
    }

    private class BufferedPacket(
        val isVideo: Boolean,
        val bytes: ByteArray,
        val ptsUs: Long,
        val flags: Int,
    )

    companion object {
        private const val TAG = "LiveHwVideoRecorder"
        private const val QUEUE_CAPACITY = 4

        /** Frames in a row that must arrive on time, with no drop and no backlog, before the file starts. */
        private const val WARM_SMOOTH_FRAMES = 6

        /** At least this many warm-up frames, so the encoder has run a little. */
        private const val WARM_MIN_FRAMES = 8

        /** The file starts after this long even if the warm-up never settles. */
        private const val WARM_MAX_NS = 2_000_000_000L
        private const val MIME_AV1 = "video/av01"

        /** Probes available hardware HEVC and AV1 encoders on this device (Tensor G3/G4 exposes both). */
        fun queryHardwareEncoders(): HwEncoderCaps {
            val list = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos
            var hevcName: String? = null
            var hevc10 = false
            var av1Name: String? = null
            var av110 = false
            for (info in list) {
                if (!info.isEncoder) continue
                val isHw = if (Build.VERSION.SDK_INT >= 29) info.isHardwareAccelerated else !info.name.startsWith("OMX.google.")
                if (!isHw) continue
                for (type in info.supportedTypes) {
                    if (type.equals(MediaFormat.MIMETYPE_VIDEO_HEVC, ignoreCase = true) && hevcName == null) {
                        hevcName = info.name
                        val caps = runCatching { info.getCapabilitiesForType(type) }.getOrNull()
                        hevc10 = caps?.profileLevels?.any {
                            it.profile == MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10 ||
                                it.profile == MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10HDR10
                        } == true
                    } else if (type.equals(MIME_AV1, ignoreCase = true) && av1Name == null) {
                        av1Name = info.name
                        val caps = runCatching { info.getCapabilitiesForType(type) }.getOrNull()
                        av110 = caps?.profileLevels?.any {
                            it.profile == MediaCodecInfo.CodecProfileLevel.AV1ProfileMain10
                        } == true
                    }
                }
            }
            return HwEncoderCaps(hevcName = hevcName, hevc10Bit = hevc10, av1Name = av1Name, av110Bit = av110)
        }

        private fun createHardwareVideoEncoder(
            codec: RbrawFormat.RecordingCodec,
            width: Int,
            height: Int,
            fps: Int,
            bitrateBps: Int,
            iFrameIntervalSec: Int,
        ): Pair<MediaCodec, Boolean> {
            val caps = queryHardwareEncoders()
            val isAv1 = codec == RbrawFormat.RecordingCodec.LOG_AV1
            val mime = if (isAv1) MIME_AV1 else MediaFormat.MIMETYPE_VIDEO_HEVC
            val codecName = if (isAv1) {
                caps.av1Name ?: error("No hardware AV1 encoder on this device")
            } else {
                caps.hevcName
            }

            fun configure(tenBit: Boolean): MediaCodec {
                val enc = if (codecName != null) MediaCodec.createByCodecName(codecName) else MediaCodec.createEncoderByType(mime)
                try {
                    val clampedBitrate = runCatching {
                        enc.codecInfo.getCapabilitiesForType(mime).videoCapabilities?.bitrateRange?.clamp(bitrateBps)
                    }.getOrNull() ?: bitrateBps
                    val format = MediaFormat.createVideoFormat(mime, width, height).apply {
                        setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
                        setInteger(MediaFormat.KEY_BIT_RATE, clampedBitrate)
                        setInteger(MediaFormat.KEY_FRAME_RATE, fps)
                        setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, iFrameIntervalSec)
                        setInteger(MediaFormat.KEY_OPERATING_RATE, fps)
                        setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT2020)
                        setInteger(MediaFormat.KEY_COLOR_RANGE, MediaFormat.COLOR_RANGE_FULL)
                        if (tenBit) {
                            setInteger(
                                MediaFormat.KEY_PROFILE,
                                if (isAv1) MediaCodecInfo.CodecProfileLevel.AV1ProfileMain10
                                else MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10,
                            )
                        } else if (!isAv1) {
                            setInteger(MediaFormat.KEY_PROFILE, MediaCodecInfo.CodecProfileLevel.HEVCProfileMain)
                        }
                    }
                    enc.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                    return enc
                } catch (t: Throwable) {
                    runCatching { enc.release() }
                    throw t
                }
            }

            val wantTenBit = if (isAv1) caps.av110Bit else caps.hevc10Bit
            if (wantTenBit) {
                runCatching { return configure(tenBit = true) to true }
                    .onFailure { Log.w(TAG, "10-bit $mime configure failed, falling back to 8-bit", it) }
            }
            return configure(tenBit = false) to false
        }
    }
}
