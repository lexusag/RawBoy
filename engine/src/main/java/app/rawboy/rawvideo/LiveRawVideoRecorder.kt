package app.rawboy.rawvideo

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
import android.net.Uri
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.os.PowerManager
import android.os.Process
import android.os.SystemClock
import android.provider.MediaStore
import android.util.Log
import android.view.Surface
import app.rawboy.gl.RawPreviewFrame
import app.rawboy.gl.RawPreviewFrames
import app.rawboy.gl.RawUploads
import app.rawboy.gl.RawVideoFrameRenderer
import app.rawboy.gl.ShaderParams
import java.io.File
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Records video straight from the camera's RAW_SENSOR stream: each frame is demosaiced and developed on the GPU in an
 * EGL context of its own ([RawVideoFrameRenderer]) into a hardware [MediaCodec] encoder's surface, muxed with AAC sound
 * into an MP4. Shared by RawBoy Camera (RAW video mode) and RawBoy Video (live Log takes).
 *
 * Two pictures ([OutputMode]): [OutputMode.Graded] develops the look the viewfinder shows (film, LUT, B&W, grain that
 * moves frame to frame); [OutputMode.AppleLog] writes flat Apple Log on Rec.2020 for grading later.
 *
 * The file starts only once the pipeline runs smoothly: the first frames after [start] go through the whole path
 * (queue, GPU, encoder) as a warm-up whose output is thrown away ([RecorderRules.WarmUp]), because the first second used
 * to skip 5-10 frames (shaders compiling, the frame pool being allocated, the encoder spinning up). Then the recorder
 * asks the encoder for a key frame and the MP4 begins at it ([onRecordingLive] tells when); the sound is cut to the same
 * moment through `CLOCK_BOOTTIME` (the camera's timestamps are on it when [Config.realtimeTimestamps]).
 *
 * Frames come in on the camera thread through [submitFrame] (copied into a small FIFO pool, dropped rather than
 * blocking when it is full) and are drawn on the recorder's own thread, so a slow viewfinder never costs the file a
 * frame.
 */
class LiveRawVideoRecorder(
    private val context: Context,
    private val config: Config,
) {
    /** What the file shows. */
    sealed interface OutputMode {
        /**
         * The developed look: [params] is asked for every frame (the newest develop the viewfinder uses, so Exposure,
         * Warmth or a new look while recording go into the file); a frame is skipped while it returns null.
         */
        class Graded(val params: () -> ShaderParams?) : OutputMode

        /** Flat Apple Log on Rec.2020 primaries. */
        data object AppleLog : OutputMode
    }

    /** Where the file goes. */
    sealed interface Output {
        /** A MediaStore video under [relativePath] (e.g. `Movies/RawBoy Camera`), pending until a clean stop. */
        data class Media(val relativePath: String, val displayName: String) : Output

        /** A private file (e.g. a staging file the stabilizer reads before anything is published). */
        data class LocalFile(val file: File) : Output
    }

    /** How the picture's colours are tagged in the file. */
    enum class ColourTag {
        /** The developed look: ordinary BT.709 SDR video, limited range. */
        GRADED_BT709,

        /** Apple Log tagged BT.2020, full range (RawBoy Video's Log takes). */
        LOG_BT2020,

        /**
         * Apple Log tagged BT.709 without a transfer (RawBoy Camera's flat video): a browser that sees BT.2020
         * converts the codes to sRGB primaries, which wrecks a log picture.
         */
        LOG_UNTAGGED,
    }

    data class Config(
        val mode: OutputMode,
        val output: Output,
        /** The sensor area recorded, in sensor pixels; its share of the frame is cut from the centre. */
        val crop: RawVideoFormat.CropRect,
        val sensorWidth: Int,
        val sensorHeight: Int,
        /** Clockwise degrees that make a sensor frame upright as the phone was held. */
        val rotation: Int,
        /** The file's size (already turned with [rotation]); rounded down to multiples of 8. */
        val outputWidth: Int,
        val outputHeight: Int,
        val fps: Int,
        val bitrateBps: Int,
        /** Key frame interval in seconds (0 = every frame a key frame). */
        val iFrameIntervalSec: Int = 1,
        /** Encoders to try, best first ([RecorderRules.encoderOrder]). */
        val encoders: List<RecorderRules.EncoderChoice>,
        val colour: ColourTag,
        val withAudio: Boolean,
        /** True when the camera's `SENSOR_TIMESTAMP` is `CLOCK_BOOTTIME` (`SENSOR_INFO_TIMESTAMP_SOURCE_REALTIME`). */
        val realtimeTimestamps: Boolean = true,
        /** Latitude and longitude written into the MP4, or null. */
        val location: Pair<Double, Double>? = null,
        /** Frames that may wait for the GPU; each is a full sensor copy (~25 MB at 4080 × 3072). */
        val queueCapacity: Int = DEFAULT_QUEUE,
        /** The encoding thread's `Process` priority, or null to leave it as created. */
        val threadPriority: Int? = null,
        /** Exposure gain for a frame (raw units × gain before developing); by default its post-raw boost. */
        val gainOf: (RawPreviewFrame) -> Float = { f -> (f.postRawBoost / 100f).coerceIn(1f, 8f) },
        /** Digital zoom, asked for each frame: the file shows the centre 1 / zoom, as the viewfinder does ([RawVideoZoom]). */
        val zoomOf: () -> Float = { 1f },
        /** Thread name prefix (logs, profilers). */
        val threadName: String = "RawBoy-rawrec",
        /**
         * Demosaic by the 2x2 bin even when the file is larger than the binned frame (4K): softer noise (no 5x5
         * demosaic sharpening it, a 2x upscale) and a cheaper first pass, for ~1080p detail. Camera's experimental high-ISO 4K setting (docs/high-iso-denoise.md).
         */
        val binnedDemosaic: Boolean = false,
        /**
         * The viewfinder's frames: with them, what it shows while recording is this take's own upload and, for a graded one,
         * its developed picture ([app.rawboy.gl.ViewfinderShare]). Null keeps the two apart.
         */
        val viewfinder: RawPreviewFrames? = null,
    )

    data class Result(
        val displayName: String,
        /** The published video, or null (a [Output.LocalFile] recording, or nothing kept). */
        val uri: Uri?,
        /** The written file for an [Output.LocalFile] recording, or null. */
        val file: File?,
        val framesWritten: Int,
        val droppedFrames: Int,
        val bytesWritten: Long,
        val durationSec: Double,
        val actualFps: Double,
        val avgMBps: Double,
        /** The encoder used, e.g. `video/hevc` 10-bit; null when none started. */
        val encoder: RecorderRules.EncoderChoice?,
        /** Sensor timestamp of the file's first frame (0 if it never started). */
        val fileStartSensorNs: Long,
        /** `CLOCK_BOOTTIME` minus the camera's clock (0 on a realtime camera). */
        val sensorToBootNs: Long,
        val error: String?,
    ) {
        /** Something was saved. */
        val saved: Boolean get() = (uri != null || file != null) && framesWritten > 0
    }

    data class Stats(
        val framesWritten: Int,
        val droppedFrames: Int,
        val queuedFrames: Int,
        val queueCapacity: Int,
        val bytesWritten: Long,
        val throughputMBps: Double,
        val failed: Boolean,
        /** The file has started (the warm-up is over). */
        val live: Boolean,
    )

    /** Called once on the recorder's thread when the file's first frame is written: start the timer then. */
    @Volatile
    var onRecordingLive: (() -> Unit)? = null

    /**
     * Told each camera frame that went into the file: its sensor timestamp and its time in the file (ns from the
     * file's start), and its digital zoom, on the recorder's thread. For the motion data (`MotionRecording.onEncoded`).
     */
    @Volatile
    var onPresented: ((sensorNs: Long, filePtsNs: Long, zoom: Float) -> Unit)? = null

    private val rawQueue = RawPreviewFrames(poolSize = config.queueCapacity, fifo = true)

    /** Render time totals for the 5 s log line (video thread). */
    private var renderNs = 0L
    /** Waiting for an uploaded frame while others wait to be uploaded, and everything else around the drawing. */
    private var waitNs = 0L
    private var restNs = 0L
    private var uploadNs = 0L
    private var swapNs = 0L
    private var renderFrames = 0
    private var renderLogNs = System.nanoTime()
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

    /** Sensor timestamp of the newest frame taken into the queue. */
    @Volatile
    private var lastTakenTsNs = 0L

    /** `CLOCK_BOOTTIME` at which the picture ends, set by [stop] before [stopping]: the sound is read up to it. */
    @Volatile
    private var soundEndBootNs = 0L

    @Volatile
    private var live = false

    private var displayName: String = ""
    private var mediaUri: Uri? = null
    private var localFile: File? = null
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

    @Volatile
    private var fileStartSensorNs = 0L
    private val pendingPackets = ArrayDeque<BufferedPacket>()

    /** Encoder timestamp (µs) → sensor timestamp and zoom of frames sent to the encoder, until their packets come out. */
    private val sensorOfPts = LinkedHashMap<Long, Pair<Long, Float>>()

    private var videoEncoder: MediaCodec? = null
    private var inputSurface: Surface? = null
    private var audioEncoder: MediaCodec? = null
    private var audioRecord: AudioRecord? = null
    private var videoThread: Thread? = null
    private var audioThread: Thread? = null
    private var chosen: RecorderRules.EncoderChoice? = null
    private val outWidth = config.outputWidth and 7.inv()
    private val outHeight = config.outputHeight and 7.inv()

    /** The renderer the video thread made for the current try, handed over through [rendererReady]. */
    @Volatile
    private var rendererError: Throwable? = null

    /**
     * Opens the file and starts the encoder, the GPU thread and (with [Config.withAudio]) the sound. Tries the encoders
     * in [Config.encoders] in turn until one takes the format and its surface gets an EGL context. False when none
     * did (nothing is left behind): the caller can record another way.
     */
    fun start(): Boolean {
        if (!running.compareAndSet(false, true)) return false
        try {
            require(outWidth >= 16 && outHeight >= 16) { "Output too small: ${config.outputWidth}x${config.outputHeight}" }
            openOutput()
            for (choice in config.encoders) {
                val enc = configureEncoder(choice) ?: continue
                val surface = runCatching { enc.createInputSurface() }.getOrElse {
                    Log.w(TAG, "${choice.mime} input surface failed", it)
                    runCatching { enc.release() }
                    null
                } ?: continue
                runCatching { enc.start() }.onFailure {
                    Log.w(TAG, "${choice.mime} start failed", it)
                    runCatching { surface.release() }
                    runCatching { enc.release() }
                }.getOrNull() ?: continue
                videoEncoder = enc
                inputSurface = surface
                chosen = choice
                val ready = CountDownLatch(1)
                rendererError = null
                val thread = Thread({ videoEncodeLoop(enc, surface, choice.tenBit, ready) }, "${config.threadName}-gpu")
                videoThread = thread
                thread.start()
                val answered = ready.await(RENDERER_WAIT_MS, TimeUnit.MILLISECONDS)
                val err = rendererError
                if (answered && err == null) break
                // This encoder's surface took no EGL context (or never answered): end the thread, try the next.
                Log.w(TAG, "${choice.mime}${if (choice.tenBit) " 10-bit" else ""}: no EGL context on its surface", err)
                stopping.set(true)
                runCatching { thread.join(2_000L) }
                stopping.set(false)
                videoThread = null
                videoEncoder = null
                inputSurface = null
                chosen = null
            }
            val choice = chosen ?: error("No hardware video encoder took ${outWidth}x$outHeight at ${config.fps} fps")
            if (config.withAudio) startAudioPipeline()
            Log.i(
                TAG,
                "Started ${modeName()} ${outWidth}x$outHeight @ ${config.fps} fps, ${config.bitrateBps / 1_000_000} Mbps, " +
                    "${choice.mime}${if (choice.tenBit) " 10-bit" else ""}, audio=${hasAudioTrack}",
            )
            return true
        } catch (t: Throwable) {
            Log.e(TAG, "Recorder did not start", t)
            errorMsg = t.message ?: "Failed to start the video encoder"
            ioError.set(true)
            cleanupOnFailure()
            return false
        }
    }

    private fun modeName(): String = if (config.mode is OutputMode.Graded) "graded" else "Apple Log"

    private fun openOutput() {
        when (val out = config.output) {
            is Output.Media -> {
                displayName = out.displayName
                val values = ContentValues().apply {
                    put(MediaStore.Video.Media.DISPLAY_NAME, displayName)
                    put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
                    put(MediaStore.Video.Media.RELATIVE_PATH, out.relativePath)
                    put(MediaStore.Video.Media.IS_PENDING, 1)
                }
                val resolver = context.contentResolver
                // The volume the gallery and the camera's own lists use: under "external" the take's URI never matched
                // theirs, so the shutter button kept the previous photo.
                val uri = resolver.insert(MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), values)
                    ?: error("MediaStore insert failed for $displayName")
                mediaUri = uri
                val fd = resolver.openFileDescriptor(uri, "rw") ?: error("Cannot open $displayName")
                pfd = fd
                muxer = MediaMuxer(fd.fileDescriptor, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            }
            is Output.LocalFile -> {
                displayName = out.file.name
                out.file.parentFile?.mkdirs()
                localFile = out.file
                muxer = MediaMuxer(out.file.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            }
        }
        config.location?.let { (lat, lon) ->
            runCatching { muxer?.setLocation(lat.toFloat(), lon.toFloat()) }.onFailure { Log.w(TAG, "No location in the file", it) }
        }
    }

    /**
     * Hands one camera frame over from the camera thread (copied into the FIFO pool at once, so the camera's Image can
     * be closed). False when it was dropped: the pool was full, the recorder stopped or failed.
     */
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
        if (!config.realtimeTimestamps && sensorToBootNs == 0L) {
            sensorToBootNs = SystemClock.elapsedRealtimeNanos() - timestampNs
        }
        // The first offer allocates the pool (queueCapacity sensor-size buffers, in shared memory outside the Java heap
        // where the system allows): should that fail, end the take cleanly instead of crashing the camera thread.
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
                show = config.viewfinder?.let { uploads?.shows(it) } == true,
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
        lastTakenTsNs = timestampNs
        return true
    }

    /**
     * Shows the frame [submitFrame] has just taken (it returned true) in [viewfinder] too: once it is on the GPU where the two
     * share that ([Config.viewfinder]), else from this recorder's own copy (a second copy for the viewfinder was 25 MB a
     * frame at 4080 × 3072). Camera thread.
     */
    fun showLast(viewfinder: RawPreviewFrames) {
        if (!rawQueue.showsLast) viewfinder.offerLent(rawQueue)
    }

    /** Frames waiting for the GPU now (the viewfinder sheds work as this grows). */
    val queuedFrames: Int get() = rawQueue.queuedCount + (uploads?.waiting ?: 0)

    /** Uploads the queue's frames ahead of the drawing; set and used by the video thread. */
    @Volatile
    private var uploads: RawUploads? = null

    /** The recorder failed (encoder, GPU, out of memory): stop it; what was written is kept. */
    val failed: Boolean get() = ioError.get()

    fun stats(): Stats = Stats(
        framesWritten = framesWritten.get(),
        droppedFrames = droppedFrames.get(),
        queuedFrames = queuedFrames,
        queueCapacity = config.queueCapacity,
        bytesWritten = bytesWritten.get(),
        throughputMBps = throughputMBps,
        failed = ioError.get(),
        live = live,
    )

    /** Stops encoding, ends the streams, finishes the MP4 (published or kept as the local file) and releases all. */
    fun stop(): Result {
        running.set(false)
        if (lastTakenTsNs > 0L) {
            soundEndBootNs = lastTakenTsNs + sensorToBootNs + 1_000_000_000L / config.fps.coerceAtLeast(1)
        }
        stopping.set(true)

        runCatching { videoThread?.join(5_000L) }
        runCatching { audioThread?.join(3_000L) }
        videoThread = null
        audioThread = null
        rawQueue.clear()

        synchronized(muxerLock) {
            if (framesWritten.get() > 0) maybeStartMuxerLocked(forceWithoutAudio = true)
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

        val written = framesWritten.get()
        // A failure after frames were written still keeps them: the file was finished cleanly above.
        val keep = written > 0 && muxBaseUs >= 0L
        val uri = mediaUri
        if (uri != null) {
            if (keep) {
                val values = ContentValues().apply { put(MediaStore.Video.Media.IS_PENDING, 0) }
                runCatching { context.contentResolver.update(uri, values, null, null) }
            } else {
                runCatching { context.contentResolver.delete(uri, null, null) }
            }
        }
        val file = localFile
        if (file != null && !keep) runCatching { file.delete() }

        val durationSec = if (firstTsNs > 0L && lastTsNs > firstTsNs) {
            (lastTsNs - firstTsNs) / 1_000_000_000.0
        } else {
            written / config.fps.coerceAtLeast(1).toDouble()
        }
        val actualFps = if (durationSec > 0.05 && written > 1) (written - 1) / durationSec else config.fps.toDouble()
        val totalB = bytesWritten.get()
        val avgMBps = if (durationSec > 0.05) (totalB / (1024.0 * 1024.0)) / durationSec else throughputMBps
        return Result(
            displayName = displayName,
            uri = if (keep) uri else null,
            file = if (keep) file else null,
            framesWritten = written,
            droppedFrames = droppedFrames.get(),
            bytesWritten = totalB,
            durationSec = durationSec,
            actualFps = actualFps,
            avgMBps = avgMBps,
            encoder = chosen,
            fileStartSensorNs = fileStartSensorNs,
            sensorToBootNs = sensorToBootNs,
            error = errorMsg ?: if (!keep) "No frames were encoded: nothing saved" else null,
        )
    }

    private fun videoEncodeLoop(enc: MediaCodec, surf: Surface, tenBit: Boolean, ready: CountDownLatch) {
        config.threadPriority?.let { runCatching { Process.setThreadPriority(it) } }
        val (cropX, cropY) = RawVideoFormat.cropFractions(config.crop, config.sensorWidth, config.sensorHeight, config.rotation)
        var renderer: RawVideoFrameRenderer? = null
        var lastPtsNs = -1L
        val warm = RecorderRules.WarmUp(1_000_000_000L / config.fps.coerceAtLeast(1))
        // The engine's minSdk is the release that brought currentThermalStatus.
        val thermal = runCatching { context.getSystemService(PowerManager::class.java).currentThermalStatus }.getOrDefault(0)
        val startLevel = RecorderRules.startLevel(thermal, graded = config.mode is OutputMode.Graded)
        // Level 0 demosaics in full where the file has more pixels than the 2x2 bin (Log 4K, 1080p from a selfie sensor);
        // the levels below bin.
        val swap = config.rotation % 180 != 0
        val fullDemosaic = !config.binnedDemosaic && RawVideoFormat.needsFullResDemosaic(
            outWidth, outHeight,
            ((if (swap) config.sensorHeight else config.sensorWidth) * cropX).roundToInt(),
            ((if (swap) config.sensorWidth else config.sensorHeight) * cropY).roundToInt(),
        )
        val ladder = RecorderRules.DetailLadder(1_000_000_000L / config.fps.coerceAtLeast(1), config.queueCapacity, start = startLevel,
            // The full demosaic costs several times the binned one: trying it again on a hot phone filled the queue within
            // half a second.
            finestReturn = if (fullDemosaic) 1 else 0)
        var goLive = false
        var frameIndex = 0
        val graded = config.mode as? OutputMode.Graded
        var answered = false
        /** What handing back the last frame took, part of a frame's cost too. */
        var lastRestNs = 0L
        val drain = VideoDrain(enc)

        try {
            renderer = try {
                RawVideoFrameRenderer(surf, outWidth, outHeight, tenBit = tenBit, viewfinder = config.viewfinder)
            } catch (t: Throwable) {
                rendererError = t
                answered = true
                ready.countDown()
                return
            }
            answered = true
            ready.countDown()
            // Shader compiling happens here, before the first frame is taken: the warm-up only starts after it.
            if (graded != null) renderer.prepareGraded(graded.params()) else renderer.prepareLog()
            uploads = renderer.startUploads(rawQueue, config.threadPriority)
            drain.start()
            while (!stopping.get() || (live && queuedFrames > 0)) {
                val pollStart = System.nanoTime()
                val behind = rawQueue.queuedCount > 0
                val uploaded = uploads?.poll(30L)
                if (behind) waitNs += System.nanoTime() - pollStart
                val rf = if (uploads != null) uploaded?.frame else rawQueue.poll(30L)
                drain.failure?.let { t ->
                    if (rf != null) { if (uploaded != null) uploads?.release(uploaded) else rawQueue.recycle(rf) }
                    throw t
                }
                if (rf == null) continue
                var restStart: Long
                try {
                    // The warm-up's frames go nowhere: those that waited are passed over, so the file starts with an empty queue.
                    if (!warm.done && warm.count > 0 && queuedFrames > 1) continue
                    val ts = rf.timestampNs
                    val params = graded?.params?.invoke()?.let(renderer::drawable)
                    if (graded != null && params == null) continue // no look yet: nothing to draw with
                    if (encoderZeroTsNs == 0L) encoderZeroTsNs = ts
                    val ptsNs = RecorderRules.videoPtsNs(ts, encoderZeroTsNs, lastPtsNs)
                    lastPtsNs = ptsNs

                    if (goLive) {
                        // This frame opens the file: a key frame here, drops counted from here.
                        goLive = false
                        keepFromPtsUs = ptsNs / 1000L
                        droppedFrames.set(0)
                        firstTsNs = ts
                        runCatching {
                            enc.setParameters(Bundle().apply { putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0) })
                        }.onFailure { Log.w(TAG, "Key frame request failed", it) }
                        Log.i(TAG, "Warm-up done after ${warm.count} frames${if (warm.timedOut) " (timed out)" else ""}")
                    }
                    val zoom = config.zoomOf().coerceAtLeast(1f)
                    if (warm.done) {
                        lastTsNs = ts
                        synchronized(muxerLock) {
                            sensorOfPts[ptsNs / 1000L] = ts to zoom
                            while (sensorOfPts.size > PTS_MAP_LIMIT) sensorOfPts.remove(sensorOfPts.keys.first())
                        }
                    }

                    val gain = config.gainOf(rf)
                    val renderStart = System.nanoTime()
                    renderer.developScale = RecorderRules.DEVELOP_SCALES[ladder.level]
                    if (params != null) {
                        renderer.renderFrame(
                            frame = rf,
                            rotation = config.rotation,
                            params = params,
                            presentationTimeNs = ptsNs,
                            frameIndex = frameIndex++,
                            cropX = cropX,
                            cropY = cropY,
                            exposureGain = gain,
                            binned = config.binnedDemosaic || ladder.level > 0,
                            uploaded = uploaded,
                            zoom = zoom,
                        )
                    } else {
                        renderer.renderLogFrame(
                            frame = rf,
                            rotation = config.rotation,
                            exposureGain = gain,
                            presentationTimeNs = ptsNs,
                            cropX = cropX,
                            cropY = cropY,
                            binned = config.binnedDemosaic || ladder.level > 0,
                            uploaded = uploaded,
                            zoom = zoom,
                        )
                    }
                    val renderEnd = System.nanoTime()
                    renderNs += renderEnd - renderStart
                    uploadNs += renderer.uploadNs
                    swapNs += renderer.swapNs
                    renderFrames++
                    val before = ladder.level
                    // The upload overlaps the drawing: the slower of the two sets the pace.
                    val drawn = renderEnd - renderStart + lastRestNs
                    val took = if (uploaded != null) max(drawn, renderer.uploadNs) else drawn
                    if (warm.done) ladder.frame(took, queuedFrames, renderEnd) else ladder.warmUp(took)
                    if (ladder.level != before) {
                        Log.i(TAG, "detail level $before -> ${ladder.level} (queued $queuedFrames)")
                    }
                    if (System.nanoTime() - renderLogNs >= 5_000_000_000L) {
                        // CPU time per frame for the GPU passes and the swap (the swap waits while the encoder is behind).
                        Log.d(TAG, "render %.1f ms/frame (upload %.1f, swap %.1f, waited %.1f, rest %.1f) over $renderFrames frames, detail level ${ladder.level}, queued $queuedFrames, dropped ${droppedFrames.get()}".format(
                            renderNs / 1e6 / renderFrames, uploadNs / 1e6 / renderFrames, swapNs / 1e6 / renderFrames,
                            waitNs / 1e6 / renderFrames, restNs / 1e6 / renderFrames))
                        waitNs = 0L
                        restNs = 0L
                        uploadNs = 0L
                        swapNs = 0L
                        renderNs = 0L
                        renderFrames = 0
                        renderLogNs = System.nanoTime()
                    }
                    if (!warm.done && warm.frame(ts, droppedFrames.get(), queuedFrames, System.nanoTime())) goLive = true
                } finally {
                    restStart = System.nanoTime()
                    if (uploaded != null) uploads?.release(uploaded) else rawQueue.recycle(rf)
                }

                lastRestNs = System.nanoTime() - restStart
                restNs += lastRestNs
            }
            enc.signalEndOfInputStream()
            drain.finish()
            drain.failure?.let { throw it }
        } catch (t: Throwable) {
            Log.e(TAG, "Video encode loop error", t)
            errorMsg = errorMsg ?: (t.message ?: "Video encoder error")
            ioError.set(true)
        } finally {
            if (!answered) ready.countDown()
            uploads = null
            drain.finish()
            runCatching { renderer?.close() }
            runCatching { surf.release() }
            runCatching { enc.stop() }
            runCatching { enc.release() }
        }
    }

    /**
     * Takes the encoded video packets to the file on a thread of its own: on the drawing thread this took up to 10 ms a
     * frame on a hot phone (binder calls and the muxer's lock), time the next frame needed.
     */
    private inner class VideoDrain(private val enc: MediaCodec) {
        /** What went wrong; the drawing thread rethrows it. Packets are thrown away from then on, so the encoder never stalls. */
        @Volatile
        var failure: Throwable? = null
            private set

        @Volatile
        private var ending = false
        private var thread: Thread? = null

        fun start() {
            thread = Thread({ run() }, "RawBoy-video-mux").apply { start() }
        }

        private fun run() {
            config.threadPriority?.let { runCatching { Process.setThreadPriority(it) } }
            val info = MediaCodec.BufferInfo()
            var windowStartNs = System.nanoTime()
            var windowBytes = 0L
            try {
                while (true) {
                    val last = ending
                    windowBytes += drainEncoder(enc, isVideo = true, bufInfo = info, waitForEos = last, idleUs = 10_000L)
                    if (last) return
                    val nowNs = System.nanoTime()
                    val dtSec = (nowNs - windowStartNs) / 1e9
                    if (dtSec >= 0.4) {
                        throughputMBps = (windowBytes / (1024.0 * 1024.0)) / dtSec
                        windowStartNs = nowNs
                        windowBytes = 0L
                    }
                }
            } catch (t: Throwable) {
                failure = t
                runCatching {
                    while (!ending) {
                        val i = enc.dequeueOutputBuffer(info, 10_000L)
                        if (i >= 0) enc.releaseOutputBuffer(i, false)
                    }
                }
            }
        }

        /** Everything encoded so far is written (up to the end of the stream, when it was signalled) and the thread ends. */
        fun finish() {
            ending = true
            thread?.join(5_000L)
            thread = null
        }
    }

    private fun configureEncoder(choice: RecorderRules.EncoderChoice): MediaCodec? {
        val name = hardwareEncoderName(choice.mime)
        var enc: MediaCodec? = null
        return try {
            enc = if (name != null) MediaCodec.createByCodecName(name) else MediaCodec.createEncoderByType(choice.mime)
            val bitrate = runCatching {
                enc.codecInfo.getCapabilitiesForType(choice.mime).videoCapabilities?.bitrateRange?.clamp(config.bitrateBps)
            }.getOrNull() ?: config.bitrateBps
            val format = MediaFormat.createVideoFormat(choice.mime, outWidth, outHeight).apply {
                setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
                setInteger(MediaFormat.KEY_BIT_RATE, bitrate)
                setInteger(MediaFormat.KEY_FRAME_RATE, config.fps)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, config.iFrameIntervalSec)
                setInteger(MediaFormat.KEY_BITRATE_MODE, MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_VBR)
                setInteger(MediaFormat.KEY_PRIORITY, 0)
                setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
                setInteger(MediaFormat.KEY_OPERATING_RATE, config.fps)
                when (config.colour) {
                    ColourTag.GRADED_BT709 -> {
                        setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT709)
                        setInteger(MediaFormat.KEY_COLOR_TRANSFER, MediaFormat.COLOR_TRANSFER_SDR_VIDEO)
                        setInteger(MediaFormat.KEY_COLOR_RANGE, MediaFormat.COLOR_RANGE_LIMITED)
                    }
                    ColourTag.LOG_BT2020 -> {
                        setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT2020)
                        setInteger(MediaFormat.KEY_COLOR_RANGE, MediaFormat.COLOR_RANGE_FULL)
                    }
                    ColourTag.LOG_UNTAGGED -> {
                        setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT709)
                        setInteger(MediaFormat.KEY_COLOR_RANGE, MediaFormat.COLOR_RANGE_LIMITED)
                    }
                }
                profileOf(choice)?.let { setInteger(MediaFormat.KEY_PROFILE, it) }
            }
            enc.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            Log.i(TAG, "encoder ${enc.name} (${choice.mime}${if (choice.tenBit) " 10-bit" else ""}, ${outWidth}x$outHeight@${config.fps}, ${bitrate / 1_000_000} Mbps)")
            enc
        } catch (t: Throwable) {
            Log.w(TAG, "No ${choice.mime}${if (choice.tenBit) " 10-bit" else ""} encoder for ${outWidth}x$outHeight", t)
            runCatching { enc?.release() }
            null
        }
    }

    @SuppressLint("MissingPermission")
    private fun startAudioPipeline() {
        val sampleRate = SAMPLE_RATE
        val channelMask = AudioFormat.CHANNEL_IN_STEREO
        val minBuf = AudioRecord.getMinBufferSize(sampleRate, channelMask, AudioFormat.ENCODING_PCM_16BIT)
        if (minBuf <= 0) return
        val microphone = Microphone.open(sampleRate, channelMask, max(minBuf * 4, 32768)) ?: return
        val activeRec = microphone.record
        Log.i(TAG, "microphone ${microphone.source.name}")

        val aEnc = runCatching {
            val mime = MediaFormat.MIMETYPE_AUDIO_AAC
            val c = MediaCodec.createEncoderByType(mime)
            val fmt = MediaFormat.createAudioFormat(mime, sampleRate, 2).apply {
                setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
                setInteger(MediaFormat.KEY_BIT_RATE, AUDIO_BITRATE)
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
        audioThread = Thread({ audioEncodeLoop(activeRec, aEnc, sampleRate) }, "${config.threadName}-audio").apply { start() }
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
        val maxHeldFrames = sampleRate.toLong() * (RecorderRules.WARM_MAX_NS / 1_000_000_000L + 2L)
        // Frame index → µs in the file, fixed when the file starts.
        var fileOffsetNs = Long.MIN_VALUE
        var lastPtsUs = -1L
        // Once stopped, the sound still on its way is read, but not for longer than this.
        var giveUpNs = Long.MAX_VALUE
        fun gaveUp(): Boolean {
            if (stopping.get() && giveUpNs == Long.MAX_VALUE) giveUpNs = System.nanoTime() + RecorderRules.AUDIO_TAIL_MAX_NS
            return ioError.get() || System.nanoTime() >= giveUpNs
        }

        fun feed(chunk: ByteArray, firstFrame: Long) {
            // Sound from before the file's first frame is cut.
            val skip = RecorderRules.audioSkipFrames(fileOffsetNs + firstFrame * 1_000_000_000L / sampleRate, sampleRate)
            var offset = (skip * frameBytes).coerceAtMost(chunk.size.toLong()).toInt()
            while (offset < chunk.size) {
                val inIdx = aEnc.dequeueInputBuffer(10_000L)
                if (inIdx < 0) {
                    drainEncoder(aEnc, isVideo = false, bufInfo = bufInfo, waitForEos = false)
                    if (gaveUp()) return
                    continue
                }
                val inBuf = aEnc.getInputBuffer(inIdx) ?: return
                inBuf.clear()
                val len = (min(inBuf.remaining(), chunk.size - offset) / frameBytes) * frameBytes
                inBuf.put(chunk, offset, len)
                val frame = firstFrame + offset / frameBytes
                val ptsUs = RecorderRules.audioPtsUs(fileOffsetNs, frame, sampleRate, lastPtsUs)
                lastPtsUs = ptsUs
                aEnc.queueInputBuffer(inIdx, 0, len, ptsUs, 0)
                offset += len
                if (len == 0) break
            }
            drainEncoder(aEnc, isVideo = false, bufInfo = bufInfo, waitForEos = false)
        }

        try {
            var ended = false
            while (!ended && !gaveUp()) {
                val pcm = ByteArray(4096)
                var n = rec.read(pcm, 0, pcm.size)
                if (n <= 0) continue
                if (stopping.get()) {
                    val chunkBootNs = bootAtFrame0Ns + framesRead * 1_000_000_000L / sampleRate
                    val keep = RecorderRules.audioKeepFrames(chunkBootNs, n / frameBytes, sampleRate, soundEndBootNs)
                    ended = keep < n / frameBytes
                    n = keep * frameBytes
                    if (n == 0) break
                }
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
                val eosPtsUs = RecorderRules.audioPtsUs(fileOffsetNs, framesRead, sampleRate, lastPtsUs)
                val inIdx = aEnc.dequeueInputBuffer(20_000L)
                if (inIdx >= 0) aEnc.queueInputBuffer(inIdx, 0, 0, eosPtsUs, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                drainEncoder(aEnc, isVideo = false, bufInfo = bufInfo, waitForEos = true)
            }
        } catch (t: Throwable) {
            Log.w(TAG, "Audio encode loop warning", t)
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
        idleUs: Long = 0L,
    ): Long {
        var drainedBytes = 0L
        val timeoutUs = if (waitForEos) 10_000L else idleUs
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
        var startedNow = false
        var presented: Triple<Long, Long, Float>? = null
        synchronized(muxerLock) {
            if (isVideo && muxBaseUs < 0L) {
                val key = (info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME) != 0
                if (!key || info.presentationTimeUs < keepFromPtsUs) return false
                // The file starts here; the audio is cut to the same instant.
                muxBaseUs = info.presentationTimeUs
                fileStartSensorNs = encoderZeroTsNs + muxBaseUs * 1000L
                fileStartBootNs = fileStartSensorNs + sensorToBootNs
                startedNow = true
                Log.i(TAG, "File starts at encoder ${muxBaseUs / 1000} ms (key frame asked at ${keepFromPtsUs / 1000} ms)")
            }
            val ptsUs = if (isVideo) {
                val rel = info.presentationTimeUs - muxBaseUs
                val p = if (lastMuxVideoPtsUs == Long.MIN_VALUE) rel else max(rel, lastMuxVideoPtsUs + 1L)
                lastMuxVideoPtsUs = p
                sensorOfPts.remove(info.presentationTimeUs)?.let { (sensorNs, zoom) -> presented = Triple(sensorNs, p * 1000L, zoom) }
                // Older entries never came out as packets (none should): forget them.
                while (sensorOfPts.isNotEmpty() && sensorOfPts.keys.first() < info.presentationTimeUs) {
                    sensorOfPts.remove(sensorOfPts.keys.first())
                }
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
        }
        presented?.let { (sensorNs, filePtsNs, zoom) -> onPresented?.invoke(sensorNs, filePtsNs, zoom) }
        if (startedNow) {
            live = true
            onRecordingLive?.invoke()
        }
        return true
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
        runCatching { videoThread?.join(2_000L) }
        runCatching { inputSurface?.release() }
        runCatching { videoEncoder?.release() }
        runCatching { audioRecord?.release() }
        runCatching { audioEncoder?.release() }
        runCatching { muxer?.release() }
        runCatching { pfd?.close() }
        mediaUri?.let { runCatching { context.contentResolver.delete(it, null, null) } }
        localFile?.let { runCatching { it.delete() } }
        videoThread = null
        inputSurface = null
        videoEncoder = null
        audioRecord = null
        audioEncoder = null
        muxer = null
        pfd = null
        mediaUri = null
        localFile = null
    }

    private class BufferedPacket(val isVideo: Boolean, val bytes: ByteArray, val ptsUs: Long, val flags: Int)

    /** Hardware video encoders on this phone. */
    data class EncoderCaps(
        val hevcName: String?,
        val hevc10Bit: Boolean,
        val av1Name: String?,
        val av110Bit: Boolean,
        val avcName: String?,
    ) {
        /** MIME types with a hardware encoder. */
        val available: Set<String>
            get() = setOfNotNull(
                hevcName?.let { RecorderRules.MIME_HEVC },
                av1Name?.let { RecorderRules.MIME_AV1 },
                avcName?.let { RecorderRules.MIME_AVC },
            )

        fun tenBit(mime: String): Boolean = when (mime) {
            RecorderRules.MIME_HEVC -> hevc10Bit
            RecorderRules.MIME_AV1 -> av110Bit
            else -> false
        }

        /** Whether this phone has a hardware encoder at all. */
        val any: Boolean get() = available.isNotEmpty()
    }

    companion object {
        private const val TAG = "RawBoyRawRec"

        /** Frames waiting for the GPU by default: each is a full sensor copy. */
        const val DEFAULT_QUEUE = 4

        const val SAMPLE_RATE = 48_000
        private const val AUDIO_BITRATE = 256_000

        /** How long [start] waits for the encoder surface's EGL context before trying the next encoder. */
        private const val RENDERER_WAIT_MS = 3_000L
        private const val PTS_MAP_LIMIT = 64

        @Volatile
        private var cachedCaps: EncoderCaps? = null

        /** The phone's hardware HEVC, AV1 and H.264 encoders (looked up once per process). */
        fun queryHardwareEncoders(): EncoderCaps = cachedCaps ?: run {
            val list = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos
            var hevcName: String? = null
            var hevc10 = false
            var av1Name: String? = null
            var av110 = false
            var avcName: String? = null
            for (info in list) {
                if (!info.isEncoder || !info.isHardwareAccelerated) continue
                for (type in info.supportedTypes) {
                    val caps by lazy { runCatching { info.getCapabilitiesForType(type) }.getOrNull() }
                    when {
                        type.equals(RecorderRules.MIME_HEVC, ignoreCase = true) && hevcName == null -> {
                            hevcName = info.name
                            hevc10 = caps?.profileLevels?.any {
                                it.profile == MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10 ||
                                    it.profile == MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10HDR10
                            } == true
                        }
                        type.equals(RecorderRules.MIME_AV1, ignoreCase = true) && av1Name == null -> {
                            av1Name = info.name
                            av110 = caps?.profileLevels?.any { it.profile == MediaCodecInfo.CodecProfileLevel.AV1ProfileMain10 } == true
                        }
                        type.equals(RecorderRules.MIME_AVC, ignoreCase = true) && avcName == null -> avcName = info.name
                    }
                }
            }
            EncoderCaps(hevcName, hevc10, av1Name, av110, avcName).also { cachedCaps = it }
        }

        private fun hardwareEncoderName(mime: String): String? {
            val caps = queryHardwareEncoders()
            return when (mime) {
                RecorderRules.MIME_HEVC -> caps.hevcName
                RecorderRules.MIME_AV1 -> caps.av1Name
                RecorderRules.MIME_AVC -> caps.avcName
                else -> null
            }
        }

        private fun profileOf(choice: RecorderRules.EncoderChoice): Int? = when (choice.mime) {
            RecorderRules.MIME_HEVC ->
                if (choice.tenBit) MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10 else MediaCodecInfo.CodecProfileLevel.HEVCProfileMain
            RecorderRules.MIME_AV1 -> if (choice.tenBit) MediaCodecInfo.CodecProfileLevel.AV1ProfileMain10 else null
            RecorderRules.MIME_AVC -> MediaCodecInfo.CodecProfileLevel.AVCProfileHigh
            else -> null
        }
    }
}
