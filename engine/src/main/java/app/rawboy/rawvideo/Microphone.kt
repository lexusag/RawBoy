package app.rawboy.rawvideo

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder

/**
 * The microphone of every video recorder (RawBoy Camera and RawBoy Video), so that all of them are equally loud.
 *
 * `CAMCORDER` comes first: it is what the phone tunes for video, at the level of its own camera app. `UNPROCESSED` is
 * the bare microphone and only the last resort: on the Pixel 9 Pro it recorded the same music 24 dB quieter, and
 * raising that afterwards raises its 16-bit rounding noise too (float samples held nothing finer).
 */
object Microphone {
    class Source(val name: String, val id: Int)

    class Opened(val record: AudioRecord, val source: Source)

    val SOURCES = listOf(
        Source("CAMCORDER", MediaRecorder.AudioSource.CAMCORDER),
        Source("MIC", MediaRecorder.AudioSource.MIC),
        Source("UNPROCESSED", MediaRecorder.AudioSource.UNPROCESSED),
    )

    /** The first source that opens with 16-bit samples, not started yet; null when none does. */
    @SuppressLint("MissingPermission") // callers ask for RECORD_AUDIO first; without it no source opens
    fun open(sampleRate: Int, channelMask: Int, bufferBytes: Int): Opened? {
        for (source in SOURCES) {
            val record = runCatching {
                AudioRecord(source.id, sampleRate, channelMask, AudioFormat.ENCODING_PCM_16BIT, bufferBytes)
            }.getOrNull() ?: continue
            if (record.state == AudioRecord.STATE_INITIALIZED) return Opened(record, source)
            record.release()
        }
        return null
    }
}
