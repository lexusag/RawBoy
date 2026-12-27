package app.rawboy.video.capture

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.AudioTimestamp
import android.os.Process
import android.os.SystemClock
import android.util.Log
import app.rawboy.rawvideo.Microphone
import app.rawboy.rawvideo.RecorderRules
import app.rawboy.video.raw.RbrawFormat
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.sqrt

/**
 * High-priority 48 kHz 16-bit stereo (fallback mono) PCM WAV recorder anchored to `CLOCK_BOOTTIME`
 * via [AudioRecord.getTimestamp] so recorded audio aligns sample-accurately with Camera2's
 * `SENSOR_TIMESTAMP` (`SENSOR_INFO_TIMESTAMP_SOURCE_REALTIME`).
 */
class AudioWavRecorder(
    private val outFile: File,
    private val onLevel: (leftDb: Float, rightDb: Float) -> Unit = { _, _ -> },
) {
    data class Result(
        val sampleRate: Int,
        val channels: Int,
        val bitsPerSample: Int,
        val totalFrames: Long,
        val dataBytes: Long,
        val startBoottimeNs: Long,
        val timestampAnchored: Boolean,
        val sourceName: String,
    )

    private val running = AtomicBoolean(false)

    /** `CLOCK_BOOTTIME` at which the picture ends, set by [stop]: the sound is read up to it. */
    @Volatile
    private var endBootNs = 0L
    private var thread: Thread? = null
    @Volatile
    private var record: AudioRecord? = null

    var sampleRate = SAMPLE_RATE
        private set
    var channels = 2
        private set
    var sourceName = "NONE"
        private set

    @Volatile
    private var lastResult: Result? = null

    @SuppressLint("MissingPermission")
    fun start(): Boolean {
        val (rec, ch, srcName, bufBytes) = openBestRecord() ?: return false
        record = rec
        channels = ch
        sourceName = srcName
        running.set(true)

        thread = Thread({ runCapture(rec, ch, bufBytes, srcName) }, "RawBoyVideo-audio").also {
            it.priority = Thread.MAX_PRIORITY
            it.start()
        }
        return true
    }

    /** Ends the recording once it holds the sound up to [untilBootNs] (`CLOCK_BOOTTIME`), at most a second later. */
    fun stop(untilBootNs: Long = SystemClock.elapsedRealtimeNanos()): Result? {
        endBootNs = untilBootNs
        if (!running.getAndSet(false)) return lastResult
        thread?.join(3_000)
        thread = null
        runCatching { record?.stop() }
        runCatching { record?.release() }
        record = null
        return lastResult
    }

    private fun runCapture(rec: AudioRecord, ch: Int, bufBytes: Int, srcName: String) {
        Process.setThreadPriority(Process.THREAD_PRIORITY_AUDIO)
        val frameBytes = ch * 2 // 16-bit PCM
        val readChunk = max(frameBytes * 480, minOf(bufBytes / 2, 16 * 1024)) // ~10 ms chunks
        val buf = ByteArray(readChunk)
        val ts = AudioTimestamp()
        val startEstimatesNs = ArrayList<Long>(32)
        var fallbackStartNs = 0L
        var totalBytes = 0L
        var totalFrames = 0L
        var lastTsQueryFrames = -SAMPLE_RATE.toLong()
        var lastVuFrames = 0L

        try {
            FileOutputStream(outFile).use { fos ->
                BufferedOutputStream(fos, 64 * 1024).use { bos ->
                    bos.write(RbrawFormat.buildWavHeader(0L, SAMPLE_RATE, ch, 16))
                    rec.startRecording()
                    fallbackStartNs = SystemClock.elapsedRealtimeNanos()

                    var giveUpNs = Long.MAX_VALUE
                    var ended = false
                    while (!ended && System.nanoTime() < giveUpNs) {
                        val stopped = !running.get()
                        if (stopped && giveUpNs == Long.MAX_VALUE) giveUpNs = System.nanoTime() + RecorderRules.AUDIO_TAIL_MAX_NS
                        var n = rec.read(buf, 0, buf.size, AudioRecord.READ_BLOCKING)
                        if (n <= 0) {
                            if (n < 0) Log.w(TAG, "AudioRecord.read error: $n")
                            continue
                        }
                        if (stopped) {
                            val startNs = startEstimatesNs.lastOrNull() ?: fallbackStartNs
                            val chunkNs = startNs + totalFrames * 1_000_000_000L / SAMPLE_RATE
                            val keep = RecorderRules.audioKeepFrames(chunkNs, n / frameBytes, SAMPLE_RATE, endBootNs)
                            ended = keep < n / frameBytes
                            n = keep * frameBytes
                            if (n == 0) break
                        }
                        bos.write(buf, 0, n)
                        totalBytes += n
                        totalFrames += n / frameBytes

                        // Sample CLOCK_BOOTTIME audio timestamps once pipeline stabilizes (every ~0.5 s).
                        if (totalFrames >= SAMPLE_RATE / 4 && totalFrames - lastTsQueryFrames >= SAMPLE_RATE / 2) {
                            lastTsQueryFrames = totalFrames
                            if (rec.getTimestamp(ts, AudioTimestamp.TIMEBASE_BOOTTIME) == AudioRecord.SUCCESS &&
                                ts.framePosition > 0 && ts.nanoTime > 0
                            ) {
                                val elapsedNs = (ts.framePosition.toDouble() * 1_000_000_000.0 / SAMPLE_RATE.toDouble()).toLong()
                                startEstimatesNs.add(ts.nanoTime - elapsedNs)
                            }
                        }

                        // Update stereo VU meter ~20 Hz without allocations.
                        if (totalFrames - lastVuFrames >= SAMPLE_RATE / 20) {
                            lastVuFrames = totalFrames
                            computeVu(buf, n, ch, onLevel)
                        }
                    }
                    bos.flush()
                }
            }

            // Patch final WAV header sizes.
            RandomAccessFile(outFile, "rw").use { raf ->
                raf.seek(0)
                raf.write(RbrawFormat.buildWavHeader(totalBytes, SAMPLE_RATE, ch, 16))
            }
        } catch (t: Throwable) {
            Log.e(TAG, "Audio capture error", t)
        } finally {
            onLevel(-60f, -60f)
        }

        val anchored = startEstimatesNs.isNotEmpty()
        val startNs = if (anchored) {
            startEstimatesNs.sort()
            startEstimatesNs[startEstimatesNs.size / 2]
        } else {
            fallbackStartNs
        }

        lastResult = Result(
            sampleRate = SAMPLE_RATE,
            channels = ch,
            bitsPerSample = 16,
            totalFrames = totalFrames,
            dataBytes = totalBytes,
            startBoottimeNs = startNs,
            timestampAnchored = anchored,
            sourceName = srcName,
        )
    }

    private data class OpenAudio(val record: AudioRecord, val channels: Int, val sourceName: String, val bufferBytes: Int)

    @SuppressLint("MissingPermission")
    private fun openBestRecord(): OpenAudio? {
        val configs = listOf(
            AudioFormat.CHANNEL_IN_STEREO to 2,
            AudioFormat.CHANNEL_IN_MONO to 1,
        )
        for ((chMask, chCount) in configs) {
            val minBuf = AudioRecord.getMinBufferSize(SAMPLE_RATE, chMask, AudioFormat.ENCODING_PCM_16BIT)
            if (minBuf <= 0) continue
            val bufBytes = max(minBuf * 4, SAMPLE_RATE * chCount * 2 / 4) // >= 250 ms ring
            val mic = Microphone.open(SAMPLE_RATE, chMask, bufBytes) ?: continue
            Log.i(TAG, "Opened AudioRecord: ${mic.source.name}, ${SAMPLE_RATE}Hz, ${chCount}ch, buf=$bufBytes")
            return OpenAudio(mic.record, chCount, mic.source.name, bufBytes)
        }
        Log.w(TAG, "Failed to initialize any AudioRecord configuration")
        return null
    }

    private fun computeVu(buf: ByteArray, len: Int, channels: Int, cb: (Float, Float) -> Unit) {
        val bb = ByteBuffer.wrap(buf, 0, len).order(ByteOrder.LITTLE_ENDIAN)
        var sumL = 0.0
        var sumR = 0.0
        val frames = len / (channels * 2)
        if (frames <= 0) return
        val stride = max(1, frames / 256)
        var count = 0
        var i = 0
        while (i < frames) {
            val byteIdx = i * channels * 2
            val l = bb.getShort(byteIdx).toDouble() / 32768.0
            val r = if (channels >= 2) bb.getShort(byteIdx + 2).toDouble() / 32768.0 else l
            sumL += l * l
            sumR += r * r
            count++
            i += stride
        }
        val dbL = rmsToDb(sqrt(sumL / count.coerceAtLeast(1)))
        val dbR = rmsToDb(sqrt(sumR / count.coerceAtLeast(1)))
        cb(dbL, dbR)
    }

    private fun rmsToDb(rms: Double): Float {
        if (rms <= 1e-4) return -60f
        return (20.0 * log10(abs(rms))).toFloat().coerceIn(-60f, 0f)
    }

    companion object {
        private const val TAG = "RawBoyVideoAudio"
        const val SAMPLE_RATE = 48_000
    }
}
