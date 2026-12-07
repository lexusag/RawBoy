package app.rawboy.video.playback

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.net.Uri
import android.os.SystemClock
import android.util.Log
import app.rawboy.gl.RawPreviewFrames
import app.rawboy.gl.ViewfinderRenderer
import app.rawboy.video.capture.TakeSummary
import app.rawboy.video.raw.DngFrameExporter
import app.rawboy.video.raw.RawVideoNative
import app.rawboy.video.raw.RbrawFormat
import app.rawboy.video.raw.RbrawFrameMeta
import app.rawboy.video.raw.RbrawHeader
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * On-phone 24 fps `.rbraw` + synced `.wav` player.
 * Unpacks recorded 10-bit RAW frames on demand and pushes them into [RawPreviewFrames] so the
 * clip renders live through RawBoy's GPU Film/AgX shader while playing sample-aligned PCM audio.
 */
class RawClipPlayer(
    val take: TakeSummary,
    val rawFrames: RawPreviewFrames,
    private val onProgress: (frameIndex: Int, meta: RbrawFrameMeta?) -> Unit,
    private val onPlayingChanged: (Boolean) -> Unit,
    /** For a take on the external drive: opens a detached read-only descriptor on its `.rbraw` (else the file). */
    private val openReaderFd: (() -> Int)? = null,
    /** For a take on the external drive: opens its WAV (else [TakeSummary.wavFile]). */
    private val openWav: (() -> InputStream?)? = null,
) {
    val header: RbrawHeader
    val frameCount: Int
    val viewfinderFrame: ViewfinderRenderer.Frame

    private var readerHandle: Long = 0L
    private val lock = Any()
    private val raw16Buffer: ByteBuffer
    private val metaLongs = LongArray(3)
    private val metaInts = IntArray(6)
    private val metaFloats = FloatArray(10)
    private val frame0TsNs: Long

    private val playing = AtomicBoolean(false)
    private val currentIndex = AtomicInteger(0)
    @Volatile
    private var currentMeta: RbrawFrameMeta? = null

    private var videoThread: Thread? = null
    private var audioThread: Thread? = null
    @Volatile
    private var audioTrack: AudioTrack? = null

    init {
        val ints = IntArray(20)
        val floats = FloatArray(66)
        val longs = LongArray(2)
        val strings = Array(2) { "" }
        readerHandle = if (openReaderFd != null) {
            val fd = openReaderFd.invoke()
            if (fd >= 0) RawVideoNative.readerOpenFd(fd, ints, floats, longs, strings) else 0L
        } else {
            RawVideoNative.readerOpen(take.rbrawFile.absolutePath, ints, floats, longs, strings)
        }
        require(readerHandle != 0L) { "Cannot open ${take.rbrawFile.name}" }
        header = RbrawHeader.fromNative(ints, floats, longs, strings)
        frameCount = header.frameCount
        frame0TsNs = if (frameCount > 0) RawVideoNative.readerFrameTimestamp(readerHandle, 0) else 0L

        raw16Buffer = ByteBuffer.allocateDirect(header.cropWidth * header.cropHeight * 2)
            .order(ByteOrder.nativeOrder())

        val swap = header.sensorOrientation % 180 != 0
        viewfinderFrame = ViewfinderRenderer.Frame(
            bufferWidth = header.cropWidth / 2,
            bufferHeight = header.cropHeight / 2,
            rotation = header.sensorOrientation,
            fullWidth = if (swap) header.cropHeight else header.cropWidth,
            fullHeight = if (swap) header.cropWidth else header.cropHeight,
            scale = 1f,
            raw = true,
            rawCropX = 1f,
            rawCropY = 1f,
        )
    }

    val isPlaying: Boolean get() = playing.get()
    val currentFrameIndex: Int get() = currentIndex.get()

    /** Loads and displays [index] immediately (pausing playback if active). */
    fun seekTo(index: Int) {
        pause()
        if (frameCount <= 0) return
        val clamped = index.coerceIn(0, frameCount - 1)
        currentIndex.set(clamped)
        decodeAndDisplay(clamped)
    }

    fun step(delta: Int) {
        seekTo(currentIndex.get() + delta)
    }

    fun play() {
        if (frameCount <= 0 || playing.getAndSet(true)) return
        if (currentIndex.get() >= frameCount - 1) currentIndex.set(0)
        onPlayingChanged(true)

        val startFrame = currentIndex.get()
        val startFrameTs = RawVideoNative.readerFrameTimestamp(readerHandle, startFrame)
        val startVideoOffsetUs = if (frame0TsNs > 0L && startFrameTs >= frame0TsNs) {
            (startFrameTs - frame0TsNs) / 1_000L
        } else {
            (startFrame * 1_000_000L) / header.targetFpsNum.coerceAtLeast(1)
        }

        val wav: (() -> InputStream?)? = openWav
            ?: take.wavFile?.takeIf { it.exists() && it.length() > 44 }?.let { f -> { FileInputStream(f) } }
        val wallStartNs = SystemClock.elapsedRealtimeNanos()

        if (wav != null && take.hasAudio) {
            audioThread = Thread({
                playSyncedAudio(wav, startVideoOffsetUs)
            }, "RawBoyVideo-playAudio").also { it.start() }
        }

        videoThread = Thread({
            try {
                var idx = startFrame
                while (playing.get() && idx < frameCount) {
                    val frameTs = synchronized(lock) {
                        if (readerHandle == 0L) 0L else RawVideoNative.readerFrameTimestamp(readerHandle, idx)
                    }
                    val targetRelNs = if (frame0TsNs > 0L && frameTs >= frame0TsNs) {
                        (frameTs - frame0TsNs) - startVideoOffsetUs * 1_000L
                    } else {
                        ((idx - startFrame) * 1_000_000_000L) / header.targetFpsNum.coerceAtLeast(1)
                    }
                    val nowRelNs = SystemClock.elapsedRealtimeNanos() - wallStartNs
                    val sleepMs = (targetRelNs - nowRelNs) / 1_000_000L
                    if (sleepMs > 2L) {
                        try {
                            Thread.sleep(sleepMs.coerceAtMost(200L))
                        } catch (_: InterruptedException) {
                            break
                        }
                    } else if (sleepMs < -60L && idx + 1 < frameCount) {
                        // Drop a playback frame if we fell >1.5 frames behind wall/audio clock.
                        idx++
                        continue
                    }
                    if (!playing.get()) break
                    currentIndex.set(idx)
                    decodeAndDisplay(idx)
                    idx++
                }
            } finally {
                val reachedEnd = playing.getAndSet(false)
                stopAudioOnly()
                if (reachedEnd) onPlayingChanged(false)
            }
        }, "RawBoyVideo-playVideo").also { it.start() }
    }

    fun pause() {
        if (!playing.getAndSet(false)) return
        stopAudioOnly()
        videoThread?.interrupt()
        videoThread?.join(1_000)
        videoThread = null
        audioThread?.join(1_000)
        audioThread = null
        onPlayingChanged(false)
    }

    /** Saves the currently displayed frame as a standard 16-bit DNG in `Pictures/RawBoy Video/`. */
    fun saveCurrentFrameAsDng(context: Context): Uri? {
        pause()
        synchronized(lock) {
            if (readerHandle == 0L || frameCount <= 0) return null
            val idx = currentIndex.get().coerceIn(0, frameCount - 1)
            val meta = readFrameLocked(idx) ?: return null
            val name = String.format(Locale.US, "%s_f%05d.dng", take.id, idx)
            return DngFrameExporter.saveFrameToPictures(context, name, header, meta, raw16Buffer)
        }
    }

    /** Exports the entire take as a CinemaDNG folder + synced WAV inside [destDir]. */
    fun exportCinemaDng(destDir: File, onExportProgress: (done: Int, total: Int) -> Unit): Int {
        pause()
        destDir.mkdirs()
        var written = 0
        synchronized(lock) {
            if (readerHandle == 0L) return 0
            for (i in 0 until frameCount) {
                val meta = readFrameLocked(i) ?: continue
                val dngFile = File(destDir, String.format(Locale.US, "frame_%06d.dng", i))
                BufferedOutputStream(FileOutputStream(dngFile), 256 * 1024).use { bos ->
                    DngFrameExporter.writeDng(bos, header, meta, raw16Buffer)
                }
                written++
                onExportProgress(written, frameCount)
            }
        }
        take.wavFile?.takeIf { it.exists() && it.length() > 44 }?.let { srcWav ->
            DngFrameExporter.writeSyncedWav(
                srcWav = srcWav,
                dstWav = File(destDir, "audio_synced.wav"),
                audioOffsetUs = header.audioOffsetUs,
                sampleRate = header.audioSampleRate,
                channels = header.audioChannels,
                bits = header.audioBitsPerSample,
            )
        }
        return written
    }

    fun close() {
        pause()
        synchronized(lock) {
            if (readerHandle != 0L) {
                RawVideoNative.readerClose(readerHandle)
                readerHandle = 0L
            }
        }
    }

    private fun decodeAndDisplay(index: Int) {
        val meta = synchronized(lock) {
            val m = readFrameLocked(index) ?: return
            rawFrames.offer(
                plane = raw16Buffer,
                width = header.cropWidth,
                height = header.cropHeight,
                rowStride = header.cropWidth * 2,
                cfa = header.cfaPattern,
                black = m.blackLevel,
                white = header.whiteLevel.toFloat(),
                neutral = m.asShotNeutral,
                colorRowMajor = header.cameraToSrgbDoubles,
                extraBlack = header.extraBlack,
                shading = m.shading,
                shadingCols = m.shadingCols,
                shadingRows = m.shadingRows,
                timestampNs = m.timestampNs,
            )
            m
        }
        currentMeta = meta
        onProgress(index, meta)
    }

    private fun readFrameLocked(index: Int): RbrawFrameMeta? {
        if (readerHandle == 0L) return null
        val shadingArr = RawVideoNative.readerReadFrame(
            readerHandle, index, raw16Buffer, metaLongs, metaInts, metaFloats,
        ) ?: return null
        val sCols = metaInts[4]
        val sRows = metaInts[5]
        return RbrawFrameMeta(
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
    }

    private fun playSyncedAudio(openStream: () -> InputStream?, startVideoOffsetUs: Long) {
        val sr = header.audioSampleRate.coerceAtLeast(8000)
        val ch = header.audioChannels.coerceIn(1, 2)
        val chMask = if (ch == 2) AudioFormat.CHANNEL_OUT_STEREO else AudioFormat.CHANNEL_OUT_MONO
        val frameBytes = ch * 2
        val minBuf = AudioTrack.getMinBufferSize(sr, chMask, AudioFormat.ENCODING_PCM_16BIT).coerceAtLeast(4096)

        val track = runCatching {
            AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                        .build(),
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setSampleRate(sr)
                        .setChannelMask(chMask)
                        .build(),
                )
                .setBufferSizeInBytes(minBuf * 2)
                .setTransferMode(AudioTrack.MODE_STREAM)
                .build()
        }.getOrNull() ?: return

        audioTrack = track
        try {
            // Audio sample position for `startVideoOffsetUs`:
            // audioTime = videoTime - audioOffsetUs (if audioOffsetUs < 0, audio started earlier -> skip forward).
            val audioPosUs = startVideoOffsetUs - header.audioOffsetUs
            val audioStartSamples = RbrawFormat.audioOffsetSamples(audioPosUs, sr)

            track.play()
            if (audioStartSamples < 0L) {
                // Lead-in silence before audio starts
                val silenceBytes = (-audioStartSamples) * frameBytes
                val zeros = ByteArray(4096)
                var rem = silenceBytes
                while (playing.get() && rem > 0L) {
                    val n = minOf(zeros.size.toLong(), rem).toInt()
                    track.write(zeros, 0, n)
                    rem -= n
                }
            }

            (openStream() ?: return).use { fis ->
                var skipBytes = 44L + if (audioStartSamples > 0L) audioStartSamples * frameBytes else 0L
                while (skipBytes > 0L) {
                    val s = fis.skip(skipBytes)
                    if (s <= 0L) break
                    skipBytes -= s
                }
                val chunk = ByteArray(8192)
                while (playing.get()) {
                    val n = fis.read(chunk)
                    if (n <= 0) break
                    track.write(chunk, 0, n)
                }
            }
        } catch (t: Throwable) {
            Log.w(TAG, "Audio playback stopped", t)
        } finally {
            runCatching { track.stop() }
            runCatching { track.release() }
            if (audioTrack === track) audioTrack = null
        }
    }

    private fun stopAudioOnly() {
        runCatching { audioTrack?.pause() }
        runCatching { audioTrack?.flush() }
        runCatching { audioTrack?.stop() }
    }

    companion object {
        private const val TAG = "RawClipPlayer"
    }
}
