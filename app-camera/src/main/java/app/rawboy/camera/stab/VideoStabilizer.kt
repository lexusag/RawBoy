package app.rawboy.camera.stab

import android.content.ContentValues
import android.content.Context
import android.media.MediaMuxer
import android.net.Uri
import android.os.Environment
import android.os.PowerManager
import android.os.Process
import android.system.Os
import android.system.OsConstants
import android.os.SystemClock
import android.provider.MediaStore
import android.util.Log
import app.rawboy.camera.Edition
import app.rawboy.camera.capture.MotionData
import app.rawboy.camera.i18n.tr
import app.rawboy.camera.platform.MotionGain
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.File
import java.io.FileDescriptor
import java.io.FileInputStream
import java.nio.ByteBuffer
import java.io.IOException
import java.util.concurrent.Executors

/**
 * Stabilize later, on the phone (video-stabilization plan, Phase 2): after a recording with motion data, renders a
 * stabilized copy ([StabPlan] + [StabRenderer]) and saves it beside the video as `<name>-stab.mp4`. Full-frame 4:3
 * recordings are cropped to sharp 16:9 (`1920x1080` / `1080x1920`) at [CROP_16_9] (88% horizontal sharpness + 34%
 * vertical stabilization margin). One video at a time, on a background thread of the app's own, so it carries on when
 * the camera screen goes; a partial wake lock keeps it going with the screen off.
 */
object VideoStabilizer {
    private const val TAG = "RawBoyStab"

    /** Fallback crop when output aspect matches source aspect. */
    const val CROP = 0.7

    /** Horizontal crop for 4:3 -> 16:9 output (keeps 88% horizontal detail and ~34% vertical stabilization margin). */
    const val CROP_16_9 = 0.88

    /** Longest a render may hold the wake lock (covers 10+ minute takes). */
    private const val WAKE_MS = 30 * 60 * 1000L

    private val executor = Executors.newSingleThreadExecutor { r ->
        Thread({
            Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
            r.run()
        }, "RawBoy-stabilize")
    }

    private val _pending = MutableStateFlow(0)

    /**
     * True while the camera records: rendering pauses between frames (and a queued video waits), so the recording keeps
     * the GPU and the video encoder to itself and drops no frames.
     */
    @Volatile
    var recording = false

    private fun waitWhileRecording() {
        while (recording) Thread.sleep(100)
    }

    /** Videos queued or being stabilized. */
    val pending: StateFlow<Int> = _pending

    /**
     * Queues [video] (named [name], without extension) with its [motion] file; [done] gets a one-line message for the
     * user (on the stabilizing thread).
     */
    fun enqueue(context: Context, video: Uri, name: String, motion: File, gain: Map<String, MotionGain>, done: (String) -> Unit) {
        val app = context.applicationContext
        _pending.value++
        // A foreground service keeps the process alive after the camera screen goes: a render of a long take is
        // otherwise frozen or killed in the background and the stabilized copy never appears.
        StabilizeService.start(app)
        executor.execute {
            val lock = app.getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "RawBoyCamera:stabilize")
            lock.acquire(WAKE_MS)
            try {
                waitWhileRecording()
                val (text, saved) = stabilize(app, video, name, motion, gain)
                StabilizeService.report(app, text, failed = !saved)
                done(text)
            } catch (e: Throwable) {
                Log.w(TAG, "stabilizing $name failed", e)
                val text = tr("Couldn't stabilize the video: %s", e.message ?: e.javaClass.simpleName)
                StabilizeService.report(app, text, failed = true)
                done(text)
            } finally {
                if (lock.isHeld) lock.release()
                _pending.value--
            }
        }
    }

    private fun stabilize(context: Context, video: Uri, name: String, motion: File, gain: Map<String, MotionGain>): Pair<String, Boolean> {
        val started = SystemClock.elapsedRealtime()
        val data = BufferedInputStream(FileInputStream(motion), 1 shl 16).use { MotionData.read(it) }
        val input = inputOf(data.headerJson)
        if (StabPlan.unreadOis(data)) return tr("Not stabilized: %s keeps its optical stabilization", input.label) to false
        val g = gain[input.label]
        val crop = if (input.outWidth != input.width || input.outHeight != input.height) CROP_16_9 else CROP
        val plan = StabPlan.make(input, data, crop, floatArrayOf(g?.x ?: 1f, g?.y ?: 1f))
            ?: return tr("This video can't be stabilized (selfie camera or no motion data)") to false
        val h = JSONObject(data.headerJson)
        val rec = h.getJSONObject("recording")
        val bitrate = rec.optInt("bitrate", 0)
        val fps = rec.optInt("fps", 30).coerceIn(24, 60)
        val flat = rec.optBoolean("flat", false)
        Log.i(
            TAG,
            "$name: plan in ${SystemClock.elapsedRealtime() - started} ms, ${input.width}x${input.height} -> " +
                "${input.outWidth}x${input.outHeight}, ${plan.outputs.size} frames, crop $crop, horizonLock=${input.horizonLock}, eased ${"%.2f".format(plan.eased)}",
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
            put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_MOVIES + "/" + Edition.FOLDER + "/")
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
                        .run { waitWhileRecording() }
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
        return tr("Stabilized copy saved to Movies/%s", Edition.FOLDER) to true
    }

    /** [Mp4Times.Io] on a descriptor ([FileDescriptor] streams can only read or only write). */
    private fun fdIo(fd: FileDescriptor) = object : Mp4Times.Io {
        override val size: Long get() = Os.lseek(fd, 0, OsConstants.SEEK_END)
        override fun read(buffer: ByteBuffer, position: Long) = Os.pread(fd, buffer, position)
        override fun write(buffer: ByteBuffer, position: Long) = Os.pwrite(fd, buffer, position)
    }

    /** The geometry and lens [StabPlan] needs, from a `.motion` header. */
    fun inputOf(headerJson: String): StabInput {
        val h = JSONObject(headerJson)
        val rec = h.getJSONObject("recording")
        val lens = h.getJSONObject("lens")
        val width = rec.getInt("width")
        val height = rec.getInt("height")
        val active = lens.optJSONArray("activeArray")
        val activeWidth = active?.let { it.getInt(2) - it.getInt(0) } ?: 0
        val distArr = lens.optJSONArray("distortion")
        val distortion = if (distArr != null && distArr.length() >= 5) {
            FloatArray(distArr.length()) { distArr.optDouble(it, 0.0).toFloat() }
        } else FloatArray(0)
        // Full-frame 4:3 recordings (1920x1440 or 1440x1920) crop to 16:9 (1920x1080 / 1080x1920) for higher sharpness.
        val fullFrame43 = width * 3 == height * 4 || height * 3 == width * 4
        val outWidth = if (fullFrame43) if (width > height) width else (height * 9 / 16) else width
        val outHeight = if (fullFrame43) if (width > height) (width * 9 / 16) else height else height
        return StabInput(
            width = width,
            height = height,
            turns = rec.getInt("turns"),
            sensorOrientation = lens.optInt("sensorOrientation", 90),
            front = lens.optString("facing") == "front",
            activeWidth = activeWidth,
            label = lens.optString("label"),
            outWidth = outWidth,
            outHeight = outHeight,
            distortion = distortion,
            horizonLock = rec.optBoolean("horizonLock", false),
        )
    }
}
