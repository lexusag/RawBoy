package app.rawboy.stab

import android.content.ContentValues
import android.content.Context
import android.media.MediaMuxer
import android.net.Uri
import android.os.Environment
import android.os.SystemClock
import android.provider.MediaStore
import android.system.Os
import android.system.OsConstants
import android.util.Log
import app.rawboy.motion.MotionData
import org.json.JSONObject
import java.io.FileDescriptor
import java.io.IOException
import java.nio.ByteBuffer

/**
 * Renders a stabilized copy of a finished video from its motion data ([StabPlan] + [StabRenderer]) and saves it as
 * `<name>-stab.mp4` in `Movies/<folder>`. The shared core of RawBoy Camera's "stabilize after recording" and RawBoy
 * Video's stabilized MP4 export; each app does its own queueing, wake locks and messages around it.
 */
object Stabilizer {
    private const val TAG = "RawBoyStab"

    sealed interface Outcome {
        /** The stabilized copy was saved at [uri] after [seconds]. */
        class Saved(val uri: Uri, val seconds: Float) : Outcome

        /** No plan could be made (selfie camera, no gyro or no frames in the motion data). */
        data object NoPlan : Outcome
    }

    /**
     * Stabilizes [video] (named [name], without extension) from [data]. [headerJson] describes the video as it is now
     * (size, fps, bitrate; it defaults to the motion file's own header, right for a video recorded as is); [gain] is the
     * lens's picture-per-gyro scale (x, y). [onProgress] gets the share done (0..1) between frames: it may block to
     * hold the render while a camera records meanwhile, or throw to cancel it.
     */
    fun render(
        context: Context,
        video: Uri,
        name: String,
        data: MotionData,
        folder: String,
        gain: FloatArray = floatArrayOf(1f, 1f),
        headerJson: String = data.headerJson,
        onProgress: (Float) -> Unit = {},
    ): Outcome {
        val started = SystemClock.elapsedRealtime()
        val input = inputOf(headerJson)
        val plan = StabCrop.plan(input, data, gain) ?: return Outcome.NoPlan
        val crop = plan.crop
        val rec = JSONObject(headerJson).getJSONObject("recording")
        val bitrate = rec.optInt("bitrate", 0)
        val fps = rec.optInt("fps", 30).coerceIn(24, 60)
        val flat = rec.optBoolean("flat", false)
        Log.i(
            TAG,
            "$name: plan in ${SystemClock.elapsedRealtime() - started} ms, ${input.width}x${input.height} -> " +
                "${input.outWidth}x${input.outHeight}, ${plan.outputs.size} frames, crop $crop, horizonLock=${input.horizonLock}, opticalModel=${StabPlan.unreadOis(data)}, eased ${"%.2f".format(plan.eased)}",
        )

        val resolver = context.contentResolver
        // The original's dates, so galleries show the copy right after it instead of at the time it was rendered.
        val taken = runCatching {
            resolver.query(video, arrayOf(MediaStore.MediaColumns.DATE_TAKEN), null, null, null)?.use { c ->
                if (c.moveToFirst() && !c.isNull(0)) c.getLong(0) else null
            }
        }.getOrNull()
        val fileTimes = runCatching {
            resolver.openFileDescriptor(video, "r")?.use { fd -> Mp4Times.read(fdIo(fd.fileDescriptor)) }
        }.getOrNull()
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, "$name-stab.mp4")
            taken?.let { put(MediaStore.MediaColumns.DATE_TAKEN, it + 1) }
            put(MediaStore.MediaColumns.MIME_TYPE, "video/mp4")
            put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_MOVIES + "/" + folder + "/")
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val uri = resolver.insert(MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), values)
            ?: throw IOException("Could not create the stabilized file")
        var ok = false
        try {
            resolver.openFileDescriptor(uri, "w").use { fd ->
                fd ?: throw IOException("Could not open the stabilized file")
                val muxer = MediaMuxer(fd.fileDescriptor, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
                try {
                    StabRenderer(plan, { it.setDataSource(context, video, null) }, muxer, bitrate = bitrate, fps = fps, flat = flat)
                        .run(onProgress)
                    muxer.stop()
                } finally {
                    muxer.release()
                }
            }
            fileTimes?.let { t ->
                runCatching {
                    resolver.openFileDescriptor(uri, "rw")?.use { fd -> Mp4Times.write(fdIo(fd.fileDescriptor), t) }
                }.onFailure { Log.w(TAG, "$name: couldn't copy the capture time", it) }
            }
            resolver.update(uri, ContentValues().apply {
                put(MediaStore.MediaColumns.IS_PENDING, 0)
                // Publishing rescans the file, which can reset the date from its own header (same second as the original).
                taken?.let { put(MediaStore.MediaColumns.DATE_TAKEN, it + 1) }
            }, null, null)
            ok = true
        } finally {
            if (!ok) runCatching { resolver.delete(uri, null, null) }
        }
        val seconds = (SystemClock.elapsedRealtime() - started) / 1000f
        Log.i(TAG, "$name: stabilized in ${"%.1f".format(seconds)} s")
        return Outcome.Saved(uri, seconds)
    }

    /**
     * Why [data] can't be stabilized (null if it can), without rendering: the same checks [render] makes first, so an
     * export can fall back before it spends minutes on a video the stabilizer would refuse.
     */
    fun refusal(data: MotionData, gain: FloatArray = floatArrayOf(1f, 1f), headerJson: String = data.headerJson): Outcome? {
        val input = inputOf(headerJson)
        // Whether a plan can be made doesn't depend on the crop: one try is enough.
        return if (StabPlan.make(input, data, StabCrop.cropsFor(input).last(), gain) == null) Outcome.NoPlan else null
    }

    /** [Mp4Times.Io] on a descriptor ([FileDescriptor] streams can only read or only write). */
    private fun fdIo(fd: FileDescriptor) = object : Mp4Times.Io {
        override val size: Long get() = Os.lseek(fd, 0, OsConstants.SEEK_END)
        override fun read(buffer: ByteBuffer, position: Long) = Os.pread(fd, buffer, position)
        override fun write(buffer: ByteBuffer, position: Long) = Os.pwrite(fd, buffer, position)
    }

    /** The geometry and lens [StabPlan] needs, from a `.motion` header ([StabInput.of]). */
    fun inputOf(headerJson: String): StabInput = StabInput.of(headerJson)
}
