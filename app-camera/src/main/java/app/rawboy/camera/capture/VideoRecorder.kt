package app.rawboy.camera.capture

import android.annotation.SuppressLint
import android.content.ContentResolver
import android.content.ContentValues
import android.content.Context
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.media.MediaMuxer
import android.media.MediaRecorder
import android.net.Uri
import android.os.Environment
import android.os.ParcelFileDescriptor
import android.os.Process
import android.os.SystemClock
import android.provider.MediaStore
import android.util.Log
import android.os.storage.StorageManager
import app.rawboy.camera.Edition
import app.rawboy.camera.VideoQuality
import app.rawboy.gl.EncoderConfig
import app.rawboy.gl.VideoSink
import java.io.IOException
import java.nio.ByteBuffer
import java.text.SimpleDateFormat
import java.util.ArrayDeque
import java.util.Date
import java.util.Locale
import java.util.concurrent.LinkedBlockingQueue
import kotlin.math.abs

/**
 * One video file: HEVC Main10 / Main (H.264 fallback) 1080p or 4K at 24/30 fps from the viewfinder's encoder surface
 * ([sink], drawn by the renderer) plus stereo AAC from the microphone, muxed to MP4 in Movies/RawBoy Camera. The
 * picture already carries the look; nothing here knows about colour.
 *
 * Use: [create] (on a worker thread), hand [sink] to the viewfinder, [stop] (on a worker thread) when done.
 * Timestamps: video frames carry the camera's own clock (the sensor timestamps are CLOCK_BOOTTIME on the Pixel, as
 * [SystemClock.elapsedRealtimeNanos]; if a phone reports another clock the first frame sets the offset), audio is
 * stamped from the same clock, both relative to [startNs].
 */
class VideoRecorder private constructor(
    private val resolver: ContentResolver,
    private val uri: Uri,
    private val displayName: String,
    private val descriptor: ParcelFileDescriptor,
    private val muxer: MediaMuxer,
    private val videoCodec: MediaCodec,
    private val audio: Audio?,
    val sink: VideoSink,
    /** The way this recording was made (see [VideoProbe]). */
    val variant: VideoVariant,
    /** Target frame rate (24 or 30 fps). */
    val fps: Int,
    /** True when encoding 10-bit HEVC Main10. */
    val isTenBit: Boolean,
    /** Configured video encoder bitrate in bit/s (recorded in `.motion` so post-stab keeps the same quality). */
    val videoBitrate: Int,
    private val fault: VideoDebug.Fault?,
) {
    /** The microphone and its AAC encoder. */
    private class Audio(val record: AudioRecord, val codec: MediaCodec, val bufferBytes: Int)

    /**
     * Bounded pool of reusable sample buffers shared between encoder drain threads and [runMuxer]. Avoids allocating
     * 1-4 GB of short-lived heap arrays over a 10-minute recording (and the GC pauses that follow under thermal throttling).
     */
    private class SamplePool {
        private val lock = Any()
        private val buffers = ArrayDeque<ByteBuffer>(MAX_POOLED)

        fun acquire(minSize: Int): ByteBuffer {
            synchronized(lock) {
                val it = buffers.iterator()
                while (it.hasNext()) {
                    val b = it.next()
                    if (b.capacity() >= minSize) {
                        it.remove()
                        b.clear()
                        return b
                    }
                }
            }
            // Round up to 4 KB steps so similar-sized frames reuse the same buffers cleanly.
            val cap = ((minSize + 4095) / 4096) * 4096
            return ByteBuffer.allocate(cap)
        }

        fun release(buffer: ByteBuffer) {
            if (buffer.capacity() > MAX_BUFFER_BYTES) return
            synchronized(lock) {
                if (buffers.size < MAX_POOLED) buffers.addLast(buffer)
            }
        }

        private companion object {
            const val MAX_POOLED = 64
            const val MAX_BUFFER_BYTES = 4 * 1024 * 1024
        }
    }

    /** The video's time 0 on the camera clock (plus [clockOffsetNs]); for the motion data. */
    val startNs = SystemClock.elapsedRealtimeNanos()

    /** Camera clock -> elapsedRealtimeNanos, set by the first frame (0 on a REALTIME camera); MIN_VALUE before. */
    @Volatile
    var clockOffsetNs = Long.MIN_VALUE
        private set

    /** The file's name without extension (`VID_<date>_<time>-camera`). */
    val name: String get() = displayName.substringBeforeLast('.')

    /** Told each camera frame that goes into the file and its presentation time (GL thread): the motion data. */
    @Volatile
    var onPresented: ((cameraNs: Long, ptsNs: Long) -> Unit)? = null
    private var lastVideoPtsNs = -1L

    private sealed interface MuxEvent {
        class Track(val format: MediaFormat, val isVideo: Boolean) : MuxEvent
        class Sample(val isVideo: Boolean, val data: ByteBuffer, val info: MediaCodec.BufferInfo) : MuxEvent
        data object Stop : MuxEvent
    }

    private val samplePool = SamplePool()
    // Unbounded on purpose: an encoded sample can't be dropped (a lost HEVC frame breaks the picture until the next
    // keyframe) and [MuxEvent.Stop] must always get in, or the writer never ends and the file isn't finalised.
    private val muxerQueue = LinkedBlockingQueue<MuxEvent>()

    @Volatile
    private var muxerStarted = false

    @Volatile
    private var muxerFailed = false

    @Volatile
    private var discardMuxer = false

    @Volatile
    private var stopAudio = false
    private var videoThread: Thread? = null
    private var audioThread: Thread? = null
    private var muxerThread: Thread? = null

    /** Encoded frames written so far (the video thread's count, read by [progress]). */
    @Volatile
    var videoFrames = 0
        private set

    /** Encoded video bytes so far ([RecordingVitals]' bitrate). */
    @Volatile
    var videoBytes = 0L
        private set

    /** Set when the video encoder threw: before the first frame the attempt failed, after it the recording broke. */
    @Volatile
    private var codecFailed = false

    /** Elapsed recording time for the timer. */
    val elapsedMs: Long get() = (SystemClock.elapsedRealtimeNanos() - startNs) / 1_000_000

    val hasAudio: Boolean get() = audio != null

    /** How the recording is doing, for the probe and the watch while recording (see [progressOf]). */
    fun progress(nowMs: Long = SystemClock.uptimeMillis()): VideoProgress {
        fault?.let { f ->
            // As the renderer does when the device refuses or loses the surface.
            if (f.kind == VideoDebug.Kind.EGL && sink.framesSent > 0 && nowMs - sink.firstSentAtMs >= f.afterMs) {
                sink.failed = true
                sink.closing = true
            }
        }
        // The time, not the count: the renderer sets it before counting the first frame.
        return progressOf(sink.failed, codecFailed, videoFrames, sink.firstSentAtMs.takeIf { it > 0 }, startMs, nowMs)
    }

    private val startMs = SystemClock.uptimeMillis()

    private fun begin() {
        muxerThread = Thread({ runMuxer() }, "RawBoy-muxer").also { it.start() }
        videoCodec.start()
        videoThread = Thread({ drainVideo() }, "RawBoy-video").also { it.start() }
        audio?.let { a ->
            a.codec.start()
            a.record.startRecording()
            audioThread = Thread({ runAudio(a) }, "RawBoy-audio").also { it.start() }
        }
    }

    /** Camera frame time -> presentation time in the file, or -1 for a frame before the start or out of order. */
    private fun presentationNs(cameraNs: Long): Long {
        if (clockOffsetNs == Long.MIN_VALUE) {
            val now = SystemClock.elapsedRealtimeNanos()
            clockOffsetNs = if (abs(now - cameraNs) < CLOCK_AGREES_NS) 0L else now - cameraNs
        }
        val pts = cameraNs + clockOffsetNs - startNs
        if (pts < 0 || pts <= lastVideoPtsNs) return -1
        lastVideoPtsNs = pts
        onPresented?.invoke(cameraNs, pts)
        return pts
    }

    // ---- Muxing: dedicated writer thread so encoder output buffers are released immediately ----

    private fun copySample(isVideo: Boolean, data: ByteBuffer, info: MediaCodec.BufferInfo): MuxEvent.Sample? {
        if (muxerFailed) return null // the writer thread is gone: don't queue samples nobody will take
        data.position(info.offset)
        data.limit(info.offset + info.size)
        val copy = samplePool.acquire(info.size)
        copy.put(data)
        copy.flip()
        val copyInfo = MediaCodec.BufferInfo().also { it.set(0, info.size, info.presentationTimeUs, info.flags) }
        return MuxEvent.Sample(isVideo, copy, copyInfo)
    }

    private fun enqueueSample(sample: MuxEvent.Sample) {
        muxerQueue.put(sample)
    }

    private fun runMuxer() {
        var videoTrack = -1
        var audioTrack = -1
        val waiting = ArrayList<MuxEvent.Sample>()
        try {
            while (!discardMuxer) {
                when (val event = muxerQueue.take()) {
                    is MuxEvent.Track -> if (!muxerStarted) {
                        val index = muxer.addTrack(event.format)
                        if (event.isVideo) videoTrack = index else audioTrack = index
                        if (videoTrack >= 0 && (audio == null || audioTrack >= 0)) {
                            muxer.start()
                            muxerStarted = true
                            for (s in waiting) {
                                val track = if (s.isVideo) videoTrack else audioTrack
                                muxer.writeSampleData(track, s.data, s.info)
                                samplePool.release(s.data)
                            }
                            waiting.clear()
                        }
                    }
                    is MuxEvent.Sample -> {
                        if (muxerStarted) {
                            val track = if (event.isVideo) videoTrack else audioTrack
                            muxer.writeSampleData(track, event.data, event.info)
                            samplePool.release(event.data)
                        } else {
                            waiting.add(event)
                        }
                    }
                    MuxEvent.Stop -> break
                }
            }
        } catch (e: Exception) {
            muxerFailed = true
            Log.w(TAG, "muxer write failed", e)
        } finally {
            for (s in waiting) samplePool.release(s.data)
            waiting.clear()
        }
    }

    private fun drainVideo() {
        Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_DISPLAY)
        val info = MediaCodec.BufferInfo()
        try {
            while (true) {
                injectFault()
                val index = videoCodec.dequeueOutputBuffer(info, TIMEOUT_US)
                when {
                    index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED ->
                        muxerQueue.put(MuxEvent.Track(videoCodec.outputFormat, isVideo = true))
                    index >= 0 -> {
                        val buffer = videoCodec.getOutputBuffer(index)
                        val config = info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0
                        // Debug faults: an injected EGL refusal or silent encoder writes nothing.
                        val silent = fault?.kind == VideoDebug.Kind.SILENT || (fault?.kind == VideoDebug.Kind.EGL && fault.afterMs == 0L)
                        val sample = if (buffer != null && info.size > 0 && !config && !silent) {
                            copySample(isVideo = true, buffer, info)
                        } else null
                        videoCodec.releaseOutputBuffer(index, false)
                        if (sample != null) {
                            enqueueSample(sample)
                            if (videoFrames == 0) Log.i(TAG, "${variant.name}: first encoded frame ${elapsedMs} ms after the start")
                            videoFrames++
                            videoBytes += sample.info.size
                        }
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
                    }
                }
            }
        } catch (e: Exception) {
            codecFailed = true
            Log.w(TAG, "${variant.name}: video encoder stopped after $videoFrames frames", e)
        }
    }

    /** Debug builds: the failure [fault] asks for, once its time has come. */
    private fun injectFault() {
        val f = fault ?: return
        if (f.kind != VideoDebug.Kind.CODEC || sink.framesSent == 0) return
        if (SystemClock.uptimeMillis() - sink.firstSentAtMs >= f.afterMs) throw IllegalStateException("injected encoder failure (debug)")
    }

    @SuppressLint("MissingPermission") // RECORD_AUDIO was granted before create() built the AudioRecord
    private fun runAudio(a: Audio) {
        Process.setThreadPriority(Process.THREAD_PRIORITY_AUDIO)
        val pcm = ByteArray(a.bufferBytes)
        val info = MediaCodec.BufferInfo()
        var frames = 0L
        var firstPtsUs = -1L
        var inputDone = false
        try {
            while (true) {
                if (!inputDone) {
                    val read = a.record.read(pcm, 0, pcm.size)
                    if (read > 0) {
                        if (firstPtsUs < 0) {
                            // The first buffer ended now: it began one buffer's duration earlier.
                            val endUs = (SystemClock.elapsedRealtimeNanos() - startNs) / 1000
                            firstPtsUs = (endUs - read / BYTES_PER_FRAME * 1_000_000L / AUDIO_RATE).coerceAtLeast(0)
                        }
                        feedAudio(a.codec, pcm, read, firstPtsUs + frames * 1_000_000L / AUDIO_RATE)
                        frames += read / BYTES_PER_FRAME
                    }
                    if (stopAudio) {
                        val i = a.codec.dequeueInputBuffer(TIMEOUT_US * 10)
                        if (i >= 0) {
                            val pts = (if (firstPtsUs < 0) 0 else firstPtsUs) + frames * 1_000_000L / AUDIO_RATE
                            a.codec.queueInputBuffer(i, 0, 0, pts, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        }
                    }
                }
                // Every finished AAC frame, not one per microphone read: a read holds several frames' worth of
                // samples, so taking one output per read left the encoder's input full and feedAudio dropped most
                // of the sound (a 7 s clip held 1.7 s of audio with 1.3-1.5 s holes; Photos stalled and ran the
                // picture fast against that audio clock, VLC ignored it).
                while (true) {
                    val index = a.codec.dequeueOutputBuffer(info, if (inputDone) TIMEOUT_US else 0)
                    when {
                        index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED ->
                            muxerQueue.put(MuxEvent.Track(a.codec.outputFormat, isVideo = false))
                        index >= 0 -> {
                            val buffer = a.codec.getOutputBuffer(index)
                            val config = info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0
                            val sample = if (buffer != null && info.size > 0 && !config) {
                                copySample(isVideo = false, buffer, info)
                            } else null
                            a.codec.releaseOutputBuffer(index, false)
                            if (sample != null) enqueueSample(sample)
                            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
                        }
                        else -> break
                    }
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "audio stopped", e)
        }
    }

    private fun feedAudio(codec: MediaCodec, pcm: ByteArray, size: Int, ptsUs: Long) {
        var offset = 0
        while (offset < size) {
            val i = codec.dequeueInputBuffer(TIMEOUT_US * 10)
            if (i < 0) return // the encoder is behind: drop the rest of this buffer rather than stall the microphone
            val input = codec.getInputBuffer(i) ?: return
            val n = minOf(input.capacity(), size - offset)
            input.clear()
            input.put(pcm, offset, n)
            codec.queueInputBuffer(i, 0, n, ptsUs + offset / BYTES_PER_FRAME * 1_000_000L / AUDIO_RATE, 0)
            offset += n
        }
    }

    /**
     * Ends an attempt that recorded nothing and removes its file; blocking, so off the main thread. The encoder goes
     * first: the renderer may be stuck handing frames to an encoder that took none (the viewfinder froze for seconds
     * on the OnePlus 11), and only then can it let go of the EGL surface.
     */
    fun discard() {
        sink.closing = true
        stopAudio = true
        runCatching { videoCodec.stop() }
        runCatching { videoCodec.release() }
        sink.requestRender()
        val deadline = SystemClock.uptimeMillis() + 800
        while (!sink.released && SystemClock.uptimeMillis() < deadline) Thread.sleep(10)
        videoThread?.join(2000)
        audioThread?.join(2000)
        discardMuxer = true
        muxerQueue.clear()
        muxerQueue.offer(MuxEvent.Stop)
        muxerThread?.join(2000)
        runCatching { audio?.record?.stop() }
        runCatching { muxer.release() }
        sink.surface.release()
        audio?.let {
            runCatching { it.codec.stop() }
            runCatching { it.codec.release() }
            runCatching { it.record.release() }
        }
        runCatching { descriptor.close() }
        runCatching { resolver.delete(uri, null, null) }
    }

    /**
     * Ends the recording and finalises the file; blocking (up to a few seconds), so off the main thread. Returns the
     * file's Uri, or null when nothing was recorded (the empty entry is removed).
     */
    fun stop(): Uri? {
        // The renderer draws no more frames and lets go of the encoder's surface on its own thread; only then may the
        // encoder end its input. Not answered in time (camera stalled, view gone): end it anyway.
        sink.closing = true
        // The sound stops with the picture: it used to run on while the renderer let go (0.7-1.6 s of extra audio).
        stopAudio = true
        sink.requestRender()
        val deadline = SystemClock.uptimeMillis() + 800
        while (!sink.released && SystemClock.uptimeMillis() < deadline) Thread.sleep(10)
        runCatching { videoCodec.signalEndOfInputStream() }
        stopAudio = true
        videoThread?.join(5000)
        audioThread?.join(5000)
        muxerQueue.offer(MuxEvent.Stop)
        // The queue may hold a few seconds of samples behind a slow disk: stopping the muxer while the writer thread
        // is still inside it would corrupt the file, so wait for it properly.
        muxerThread?.join(30_000)
        runCatching { audio?.record?.stop() }
        var ok = videoFrames > 0 && !muxerFailed
        if (muxerStarted) {
            try {
                muxer.stop()
            } catch (e: Exception) {
                Log.w(TAG, "muxer stop", e)
                ok = false
            }
        } else {
            ok = false
        }
        runCatching { muxer.release() }
        runCatching { videoCodec.stop() }
        runCatching { videoCodec.release() }
        sink.surface.release()
        audio?.let {
            runCatching { it.codec.stop() }
            runCatching { it.codec.release() }
            runCatching { it.record.release() }
        }
        runCatching { descriptor.close() }
        return if (ok) {
            resolver.update(uri, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null)
            uri
        } else {
            runCatching { resolver.delete(uri, null, null) }
            null
        }
    }

    companion object {
        private const val TAG = "RawBoyVideo"
        private const val TIMEOUT_US = 10_000L
        private const val CLOCK_AGREES_NS = 1_000_000_000L
        private const val AUDIO_RATE = 48_000
        private const val BYTES_PER_FRAME = 4 // 16-bit stereo

        /**
         * 8-bit Flat video is exposed this many EV higher than the look would be, to keep the shadows off the 8-bit
         * floor: the camera's AE compensation takes it (real light), and the file keeps the lift in linear light before
         * the Apple Log encode. The converter undoes it with exposure of minus this (`-flat+1.0ev`). 10-bit Flat video
         * has real 10-bit shadow latitude and records at 0 EV (`-flat`).
         */
        const val FLAT_RAISE_EV = 1.0f
        private const val AUDIO_BITRATE = 192_000

        @Volatile
        private var main10Support: Boolean? = null

        /** True when the phone has a hardware HEVC Main10 encoder with surface input. Checked once. */
        fun hardwareHevcMain10Supported(): Boolean = main10Support ?: runCatching {
            MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.any { info ->
                info.isEncoder && info.isHardwareAccelerated && MediaFormat.MIMETYPE_VIDEO_HEVC in info.supportedTypes && runCatching {
                    val caps = info.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_HEVC)
                    MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface in caps.colorFormats &&
                        caps.profileLevels.any { it.profile == MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10 }
                }.getOrDefault(false)
            }
        }.getOrDefault(false).also { main10Support = it; Log.i(TAG, "hardware HEVC Main10 supported: $it") }

        /** Free allocatable bytes on primary external storage, or null when unavailable. */
        fun availableStorageBytes(context: Context): Long? = runCatching {
            val sm = context.getSystemService(StorageManager::class.java)
            sm.getAllocatableBytes(StorageManager.UUID_DEFAULT)
        }.getOrNull()

        /**
         * A configured encoder of [mime] (surface input; the codec called [name], else the platform's choice for the
         * type), or null when the device has none or refuses the format.
         */
        private fun videoCodecOf(
            width: Int, height: Int, mime: String, flat: Boolean, bitrate: Int, name: String? = null,
            fps: Int = 30, tenBit: Boolean = false,
        ): MediaCodec? {
            var codec: MediaCodec? = null
            try {
                codec = if (name != null) MediaCodec.createByCodecName(name) else MediaCodec.createEncoderByType(mime)
                val effectiveBitrate = runCatching {
                    codec.codecInfo.getCapabilitiesForType(mime).videoCapabilities?.bitrateRange?.clamp(bitrate)
                }.getOrNull() ?: bitrate
                val profile = when {
                    mime == MediaFormat.MIMETYPE_VIDEO_HEVC && tenBit -> MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10
                    mime == MediaFormat.MIMETYPE_VIDEO_HEVC -> MediaCodecInfo.CodecProfileLevel.HEVCProfileMain
                    else -> MediaCodecInfo.CodecProfileLevel.AVCProfileHigh
                }
                val format = MediaFormat.createVideoFormat(mime, width, height).apply {
                    setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
                    setInteger(MediaFormat.KEY_BIT_RATE, effectiveBitrate)
                    setInteger(MediaFormat.KEY_FRAME_RATE, fps)
                    setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
                    setInteger(MediaFormat.KEY_BITRATE_MODE, MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_VBR)
                    setInteger(MediaFormat.KEY_PRIORITY, 0)
                    setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
                    // Ask the hardware encoder for the sustained real-time clock rate at both 1080p and 4K.
                    setInteger(MediaFormat.KEY_OPERATING_RATE, fps)
                    setInteger(MediaFormat.KEY_PROFILE, profile)
                    if (flat) {
                        // Apple Log codes (Rec.2020 primaries). Tagged BT.709 and no transfer on purpose: a browser
                        // that sees BT.2020 converts the codes to sRGB primaries, which wrecks a log picture.
                        setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT709)
                    } else {
                        // The picture is the display-referred look: tag it as ordinary BT.709 video (8-bit or 10-bit).
                        setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT709)
                        setInteger(MediaFormat.KEY_COLOR_TRANSFER, MediaFormat.COLOR_TRANSFER_SDR_VIDEO)
                    }
                    setInteger(MediaFormat.KEY_COLOR_RANGE, MediaFormat.COLOR_RANGE_LIMITED)
                }
                codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                val mbps = String.format(Locale.US, "%.1f", effectiveBitrate / 1_000_000f)
                val clamped = if (effectiveBitrate != bitrate) " (clamped from ${bitrate / 1_000_000} Mbps)" else ""
                Log.i(TAG, "video encoder ${codec.name} ($mime${if (tenBit) " 10-bit" else ""}, ${width}x$height@${fps}fps, $mbps Mbps$clamped)")
                return codec
            } catch (e: Exception) {
                Log.w(TAG, "no $mime${if (tenBit) " 10-bit" else ""} encoder", e)
                runCatching { codec?.release() }
                return null
            }
        }

        /** 1080p long side and short side; the file is landscape or portrait with the phone ([create]'s `turns`). */
        const val LONG_SIDE = 1920
        const val SHORT_SIDE = 1080

        /** Short side of a full-frame (4:3) recording. */
        const val FULL_FRAME_SHORT_SIDE = 1440

        /** 4K long and short side. See docs/video-4k30.md. */
        const val UHD_LONG_SIDE = 3840
        const val UHD_SHORT_SIDE = 2160

        /** 4K bitrates tuned for baked film grain and 10-bit HEVC. */
        fun uhdBitrate(quality: VideoQuality, flat: Boolean): Int = when (quality) {
            VideoQuality.LOW -> if (flat) 45_000_000 else 30_000_000
            VideoQuality.OPTIMAL -> if (flat) 75_000_000 else 50_000_000
            VideoQuality.HIGH -> if (flat) 110_000_000 else 80_000_000
        }

        /**
         * Sets up a recording of the viewfinder turned [turns] quarter turns (odd: the phone is sideways, a landscape
         * file). [withAudio]: stereo microphone, if RECORD_AUDIO is granted (the caller checks). Throws [IOException]
         * when storage is full or the file/encoder can't be made.
         */
        fun create(
            context: Context,
            turns: Int,
            withAudio: Boolean,
            flat: Boolean,
            variant: VideoVariant = VideoVariant.STANDARD,
            debug: VideoDebug? = null,
            quality: VideoQuality = VideoQuality.OPTIMAL,
            requestRender: () -> Unit = {},
            fullFrame: Boolean = false,
            uhd: Boolean = false,
            fps: Int = 30,
            tenBit: Boolean = false,
        ): VideoRecorder {
            val minFree = if (uhd) ThermalLadder.START_FREE_BYTES_4K else ThermalLadder.START_FREE_BYTES_1080P
            availableStorageBytes(context)?.let { free ->
                if (free < minFree) throw IOException("Not enough storage space to record video")
            }

            val landscape = turns % 2 != 0
            // Full frame: the whole 4:3 viewfinder (1920 x 1440), for stabilizing afterwards with the motion data.
            val long = if (uhd) UHD_LONG_SIDE else LONG_SIDE
            val short = if (uhd) UHD_SHORT_SIDE else if (fullFrame) FULL_FRAME_SHORT_SIDE else SHORT_SIDE
            var width = if (landscape) long else short
            var height = if (landscape) short else long
            var sinkTurns = turns
            var orientationHint = 0
            val bitrate = if (uhd) uhdBitrate(quality, flat) else quality.bitrate(flat)

            var actualTenBit = tenBit && !variant.softwareAvc && debug?.forceAvc != true && hardwareHevcMain10Supported()
            // Configure the video encoder before creating the MediaStore entry so we know actualTenBit (flat naming)
            // and never leave empty entries when an encoder refuses.
            val video: MediaCodec = try {
                // HEVC first: the Pixel's player stalled for seconds on this app's grainy H.264 High files, while HEVC
                // plays smoothly. H.264 stays as the fallback for a device without an HEVC encoder.
                (if (uhd) {
                    if (variant.softwareAvc) throw NoEncoderException("No 4K with the software encoder")
                    val tries = buildList {
                        if (actualTenBit) add(MediaFormat.MIMETYPE_VIDEO_HEVC to true)
                        if (debug?.forceAvc != true) add(MediaFormat.MIMETYPE_VIDEO_HEVC to false)
                        add(MediaFormat.MIMETYPE_VIDEO_AVC to false)
                    }
                    var chosen: MediaCodec? = null
                    for ((mime, tb) in tries) {
                        chosen = videoCodecOf(width, height, mime, flat, bitrate, fps = fps, tenBit = tb)
                        if (chosen == null && !landscape) {
                            chosen = videoCodecOf(height, width, mime, flat, bitrate, fps = fps, tenBit = tb)
                            if (chosen != null) {
                                Log.i(TAG, "4K: portrait ${width}x$height refused by the $mime encoder; landscape + rotation 90")
                                val w = width
                                width = height
                                height = w
                                sinkTurns = (turns + 3) % 4
                                orientationHint = 90
                            }
                        }
                        if (chosen != null) {
                            actualTenBit = tb
                            break
                        }
                    }
                    chosen
                } else when {
                    variant.softwareAvc -> {
                        actualTenBit = false
                        softwareAvcName(width, height)?.let { videoCodecOf(width, height, MediaFormat.MIMETYPE_VIDEO_AVC, flat, bitrate, it, fps = fps) }
                    }
                    debug?.forceAvc == true -> {
                        actualTenBit = false
                        videoCodecOf(width, height, MediaFormat.MIMETYPE_VIDEO_AVC, flat, bitrate, fps = fps)
                    }
                    else -> {
                        val hevc10 = if (actualTenBit) videoCodecOf(width, height, MediaFormat.MIMETYPE_VIDEO_HEVC, flat, bitrate, fps = fps, tenBit = true) else null
                        if (hevc10 != null) {
                            actualTenBit = true
                            hevc10
                        } else {
                            actualTenBit = false
                            videoCodecOf(width, height, MediaFormat.MIMETYPE_VIDEO_HEVC, flat, bitrate, fps = fps, tenBit = false)
                                ?: videoCodecOf(width, height, MediaFormat.MIMETYPE_VIDEO_AVC, flat, bitrate, fps = fps, tenBit = false)
                        }
                    }
                }) ?: throw NoEncoderException(
                    if (uhd) "No 4K encoder" else if (variant.softwareAvc) "No software H.264 encoder" else "No video encoder",
                )
            } catch (e: Exception) {
                throw if (e is IOException) e else NoEncoderException(e.message ?: "Could not start the recording", e)
            }

            val raiseEv = if (flat && !actualTenBit) FLAT_RAISE_EV else 0f
            val resolver = context.contentResolver
            val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
            val flatTag = if (raiseEv > 0f) String.format(Locale.US, "flat%+.1fev", raiseEv) else "flat"
            val displayName = "VID_$stamp-${if (flat) flatTag else Edition.JPEG_SUFFIX}.mp4"
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, displayName)
                put(MediaStore.MediaColumns.MIME_TYPE, "video/mp4")
                put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_MOVIES + "/" + Edition.FOLDER + "/")
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val uri = resolver.insert(MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), values)
                ?: run {
                    runCatching { video.release() }
                    throw IOException("Could not create the video file")
                }
            var descriptor: ParcelFileDescriptor? = null
            var muxer: MediaMuxer? = null
            var surface: android.view.Surface? = null
            var microphone: Audio? = null
            try {
                descriptor = resolver.openFileDescriptor(uri, "w") ?: throw IOException("Could not open the video file")
                muxer = MediaMuxer(descriptor.fileDescriptor, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
                if (orientationHint != 0) muxer.setOrientationHint(orientationHint)
                surface = video.createInputSurface()

                if (withAudio) microphone = runCatching { audioOf() }.onFailure { Log.w(TAG, "no microphone", it) }.getOrNull()

                // Built last: the sink's callbacks need the recorder.
                lateinit var recorder: VideoRecorder
                val sink = VideoSink(
                    surface = surface,
                    width = width,
                    height = height,
                    turns = sinkTurns,
                    flat = flat,
                    raiseEv = raiseEv,
                    encoderConfigs = if (actualTenBit) EncoderConfig.TEN_BIT_ORDER else variant.encoderConfigs,
                    tenBit = actualTenBit,
                    fps = fps,
                    presentationNs = { recorder.presentationNs(it) },
                    requestRender = requestRender,
                )
                val fault = debug?.fault?.takeIf { it.variant == null || it.variant == variant }
                recorder = VideoRecorder(
                    resolver, uri, displayName, descriptor, muxer, video, microphone, sink, variant,
                    fps = fps, isTenBit = actualTenBit, videoBitrate = bitrate, fault = fault,
                )
                recorder.begin()
                return recorder
            } catch (e: Exception) {
                runCatching { microphone?.record?.release() }
                runCatching { microphone?.codec?.release() }
                runCatching { video.release() }
                runCatching { surface?.release() }
                runCatching { muxer?.release() }
                runCatching { descriptor?.close() }
                runCatching { resolver.delete(uri, null, null) }
                throw if (e is IOException) e else NoEncoderException(e.message ?: "Could not start the recording", e)
            }
        }

        /** The first software-only H.264 encoder that takes [width] x [height] at 30 fps (`c2.android.avc.encoder` on AOSP). */
        private fun softwareAvcName(width: Int, height: Int): String? =
            MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.firstOrNull { info ->
                info.isEncoder && info.isSoftwareOnly && MediaFormat.MIMETYPE_VIDEO_AVC in info.supportedTypes &&
                    runCatching {
                        info.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_AVC).videoCapabilities
                            ?.areSizeAndRateSupported(width, height, 30.0) == true
                    }.getOrDefault(false)
            }?.name

        /**
         * What [progress] makes of a recording's counters. [firstSentMs]: when the renderer handed the encoder its
         * first frame (null: none yet). The probe waits [NO_OUTPUT_MS] for a first encoded frame after that, and
         * [NO_CAMERA_MS] for the first frame at all.
         */
        fun progressOf(
            eglFailed: Boolean,
            codecFailed: Boolean,
            encodedFrames: Int,
            firstSentMs: Long?,
            startMs: Long,
            nowMs: Long,
        ): VideoProgress = when {
            encodedFrames > 0 && codecFailed -> VideoProgress.Broken(VideoFailure.CODEC_ERROR)
            encodedFrames > 0 && eglFailed -> VideoProgress.Broken(VideoFailure.EGL_SURFACE)
            encodedFrames > 0 -> VideoProgress.Encoding
            eglFailed -> VideoProgress.Failed(VideoFailure.EGL_SURFACE)
            codecFailed -> VideoProgress.Failed(VideoFailure.CODEC_ERROR)
            firstSentMs != null && nowMs - firstSentMs > NO_OUTPUT_MS -> VideoProgress.Failed(VideoFailure.NO_OUTPUT)
            firstSentMs == null && nowMs - startMs > NO_CAMERA_MS -> VideoProgress.NoCamera
            else -> VideoProgress.Waiting
        }

        /**
         * Generous: the OnePlus 11's encoder put out its first frame 0.2-0.3 s after the first frame went in; a slow
         * one must not be taken for a broken one (that would only cost this recording, see [VideoProbe]).
         */
        const val NO_OUTPUT_MS = 3000L

        /** No frame drawn into the encoder at all: the camera stalled, which says nothing about the encoder. */
        const val NO_CAMERA_MS = 4000L

        @SuppressLint("MissingPermission")
        private fun audioOf(): Audio {
            val channels = AudioFormat.CHANNEL_IN_STEREO
            val encoding = AudioFormat.ENCODING_PCM_16BIT
            val minimum = AudioRecord.getMinBufferSize(AUDIO_RATE, channels, encoding)
            if (minimum <= 0) throw IOException("No stereo microphone")
            val bytes = (minimum * 2).coerceAtLeast(AUDIO_RATE / 10 * BYTES_PER_FRAME)
            // CAMCORDER tunes the microphones for video (direction follows the camera); plain MIC as the fallback.
            var record: AudioRecord? = null
            for (source in intArrayOf(MediaRecorder.AudioSource.CAMCORDER, MediaRecorder.AudioSource.MIC)) {
                val candidate = AudioRecord(source, AUDIO_RATE, channels, encoding, bytes)
                if (candidate.state == AudioRecord.STATE_INITIALIZED) {
                    record = candidate
                    break
                }
                candidate.release()
            }
            val microphone = record ?: throw IOException("Microphone unavailable")
            val format = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, AUDIO_RATE, 2).apply {
                setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
                setInteger(MediaFormat.KEY_BIT_RATE, AUDIO_BITRATE)
                setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, bytes)
            }
            val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            return Audio(microphone, codec, bytes)
        }
    }
}

/** How a recording is doing ([VideoRecorder.progress]). */
sealed interface VideoProgress {
    /** No encoded frame yet, still within the time allowed. */
    data object Waiting : VideoProgress

    /** Frames come out of the encoder. */
    data object Encoding : VideoProgress

    /** The encoder or its surface failed after frames had come out: the recording stops, keeping what it has. */
    data class Broken(val failure: VideoFailure) : VideoProgress

    /** Nothing recorded, for [failure]. */
    data class Failed(val failure: VideoFailure) : VideoProgress

    /** The camera sent no frame to record. */
    data object NoCamera : VideoProgress
}

/** The video encoder (or the chosen one) could not be made or configured. */
class NoEncoderException(message: String, cause: Throwable? = null) : IOException(message, cause)

/**
 * Debug builds only (read by [app.rawboy.camera.debug.DebugProbe.videoDebug]): a forced variant list for the probe, a
 * forced hardware H.264 encoder, and an injected failure, to try every path on one phone.
 */
data class VideoDebug(
    /** Replaces [VideoVariant.ORDER] for the probe. */
    val order: List<VideoVariant>? = null,
    /** Hardware H.264 instead of HEVC (the variants that use the hardware encoder). */
    val forceAvc: Boolean = false,
    /** Quarter turns of the file in place of the phone's rotation (landscape files with the phone on a stand). */
    val turns: Int? = null,
    val fault: Fault? = null,
    /** 4K spike (`video4k=1`, docs/video-4k30.md): video mode streams 3840 x 2160 without RAW and records 4K. */
    val video4k: Boolean = false,
    /** `engine=raw|isp`: records through that [VideoCaptureEngine] wherever the lens allows it ([VideoCaptureEngines.choose]). */
    val engine: VideoCaptureEngine? = null,
) {
    enum class Kind { CODEC, EGL, SILENT }

    /** [kind] on [variant] (any if null); [afterMs] after the first frame went in ([Kind.CODEC], [Kind.EGL]). */
    data class Fault(val kind: Kind, val variant: VideoVariant? = null, val afterMs: Long = 0)
}
