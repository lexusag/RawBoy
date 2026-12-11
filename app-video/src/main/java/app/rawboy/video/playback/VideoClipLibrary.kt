package app.rawboy.video.playback

import android.content.ContentUris
import android.content.Context
import android.media.MediaCodecList
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.Log

/** Finds and reads the MP4s the player can grade (MediaStore, no storage permission: the app's own files). */
object VideoClipLibrary {
    private const val TAG = "VideoClipLibrary"
    private val FOLDER = "${Environment.DIRECTORY_MOVIES}/RawBoy Video"

    /**
     * The videos in `Movies/RawBoy Video` this app saved (Log HEVC/AV1 recordings and graded exports), newest first.
     * Android 10+ shows an app its own MediaStore files without a permission; others' files there are left out.
     */
    fun list(context: Context): List<VideoClip> {
        val out = ArrayList<VideoClip>()
        val projection = arrayOf(
            MediaStore.Video.Media._ID,
            MediaStore.Video.Media.DISPLAY_NAME,
            MediaStore.Video.Media.WIDTH,
            MediaStore.Video.Media.HEIGHT,
            MediaStore.Video.Media.DURATION,
            MediaStore.Video.Media.SIZE,
            MediaStore.Video.Media.DATE_ADDED,
            MediaStore.Video.Media.ORIENTATION,
        )
        runCatching {
            context.contentResolver.query(
                MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
                projection,
                "${MediaStore.Video.Media.RELATIVE_PATH} LIKE ? AND ${MediaStore.Video.Media.IS_PENDING} = 0",
                arrayOf("$FOLDER%"),
                "${MediaStore.Video.Media.DATE_ADDED} DESC",
            )?.use { c ->
                while (c.moveToNext()) {
                    val id = c.getLong(0)
                    val name = c.getString(1) ?: continue
                    val uri = ContentUris.withAppendedId(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, id)
                    out += VideoClip(
                        uri = uri.toString(),
                        displayName = name,
                        width = c.getInt(2),
                        height = c.getInt(3),
                        rotation = c.getInt(7),
                        durationMs = c.getLong(4),
                        fps = 0f, // read on open ([probe])
                        sizeBytes = c.getLong(5),
                        dateMs = c.getLong(6) * 1000L,
                        transfer = VideoClipRules.guessTransfer(name, null),
                    )
                }
            }
        }.onFailure { Log.w(TAG, "MediaStore query failed", it) }
        return out
    }

    /**
     * Reads a clip's video track (size, rotation, rate, transfer tag). Null when it has no video track;
     * [VideoClip.decodable] false when the phone has no decoder for it (AV1 above 3840×2160 on a Pixel 9 Pro).
     */
    fun probe(context: Context, uri: Uri, knownName: String? = null): VideoClip? {
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(context, uri, null)
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true
            } ?: return null
            val f = extractor.getTrackFormat(track)
            val name = knownName ?: displayName(context, uri) ?: "video.mp4"
            val transferTag = if (f.containsKey(MediaFormat.KEY_COLOR_TRANSFER)) f.getInteger(MediaFormat.KEY_COLOR_TRANSFER) else null
            val durationUs = if (f.containsKey(MediaFormat.KEY_DURATION)) f.getLong(MediaFormat.KEY_DURATION) else 0L
            val fps = frameRateOf(f, extractor, track)
            return VideoClip(
                uri = uri.toString(),
                displayName = name,
                width = f.getInteger(MediaFormat.KEY_WIDTH),
                height = f.getInteger(MediaFormat.KEY_HEIGHT),
                rotation = if (f.containsKey(MediaFormat.KEY_ROTATION)) ((f.getInteger(MediaFormat.KEY_ROTATION) % 360) + 360) % 360 else 0,
                durationMs = durationUs / 1000L,
                fps = fps,
                sizeBytes = sizeOf(context, uri),
                dateMs = System.currentTimeMillis(),
                transfer = VideoClipRules.guessTransfer(name, transferTag),
                decodable = hasDecoder(f),
            )
        } catch (t: Throwable) {
            Log.w(TAG, "Cannot read $uri", t)
            return null
        } finally {
            extractor.release()
        }
    }

    /** True when some decoder on the phone takes [format] (codec, profile and size). Unknown counts as yes. */
    private fun hasDecoder(format: MediaFormat): Boolean = runCatching {
        val f = MediaFormat(format)
        // findDecoderForFormat must not be given a frame rate on some releases; the size and profile are what matter.
        f.removeKey(MediaFormat.KEY_FRAME_RATE)
        MediaCodecList(MediaCodecList.REGULAR_CODECS).findDecoderForFormat(f) != null
    }.getOrDefault(true)

    private fun frameRateOf(f: MediaFormat, extractor: MediaExtractor, track: Int): Float {
        val declared = runCatching {
            if (f.containsKey(MediaFormat.KEY_FRAME_RATE)) f.getNumber(MediaFormat.KEY_FRAME_RATE)?.toFloat() else null
        }.getOrNull()
        if (declared != null && declared in 1f..240f) return declared
        // No rate in the header: time the first frames.
        return runCatching {
            extractor.selectTrack(track)
            val stamps = ArrayList<Long>()
            while (stamps.size < 12 && extractor.sampleTime >= 0) {
                stamps += extractor.sampleTime
                extractor.advance()
            }
            stamps.sort()
            if (stamps.size >= 2) ((stamps.size - 1) * 1_000_000f / (stamps.last() - stamps.first()).coerceAtLeast(1L)) else 30f
        }.getOrDefault(30f).coerceIn(1f, 240f)
    }

    private fun displayName(context: Context, uri: Uri): String? = runCatching {
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0) else null
        }
    }.getOrNull()

    private fun sizeOf(context: Context, uri: Uri): Long = runCatching {
        context.contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use { c ->
            if (c.moveToFirst() && !c.isNull(0)) c.getLong(0) else 0L
        } ?: 0L
    }.getOrDefault(0L)
}
