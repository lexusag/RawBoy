package app.rawboy.camera.stab

import android.content.Context
import android.net.Uri
import android.os.PowerManager
import android.os.Process
import android.util.Log
import app.rawboy.camera.Edition
import app.rawboy.camera.i18n.tr
import app.rawboy.camera.platform.MotionGain
import app.rawboy.motion.MotionData
import app.rawboy.stab.Stabilizer
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import java.io.BufferedInputStream
import java.io.File
import java.io.FileInputStream
import java.util.concurrent.Executors

/**
 * Stabilize later, on the phone (video-stabilization plan, Phase 2): after a recording with motion data, renders a
 * stabilized copy ([StabPlan] + [StabRenderer]) and saves it beside the video as `<name>-stab.mp4`. With Saved files
 * at Stabilized only the video and its motion data are deleted once the copy is saved, never before: if anything
 * fails the original stays. Full-frame 4:3
 * recordings are cropped to sharp 16:9 (`1920x1080` / `1080x1920`) at [CROP_16_9] (88% horizontal sharpness + 34%
 * vertical stabilization margin). One video at a time, on a background thread of the app's own, so it carries on when
 * the camera screen goes; a partial wake lock keeps it going with the screen off.
 */
object VideoStabilizer {
    private const val TAG = "RawBoyStab"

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
     * user and the saved stabilized [Uri] (or null on failure), on the stabilizing thread. Without [keepOriginal],
     * [video] and [motion] go once the copy is saved.
     */
    fun enqueue(
        context: Context,
        video: Uri,
        name: String,
        motion: File,
        gain: Map<String, MotionGain>,
        keepOriginal: Boolean,
        done: (String, Uri?) -> Unit,
    ) {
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
                val (text, savedUri) = stabilize(app, video, name, motion, gain, keepOriginal)
                StabilizeService.report(app, text, failed = savedUri == null)
                done(text, savedUri)
            } catch (e: Throwable) {
                Log.w(TAG, "stabilizing $name failed", e)
                val text = tr("Couldn't stabilize the video: %s", e.message ?: e.javaClass.simpleName)
                StabilizeService.report(app, text, failed = true)
                done(text, null)
            } finally {
                if (lock.isHeld) lock.release()
                _pending.value--
            }
        }
    }

    private fun stabilize(
        context: Context,
        video: Uri,
        name: String,
        motion: File,
        gain: Map<String, MotionGain>,
        keepOriginal: Boolean,
    ): Pair<String, Uri?> {
        val data = BufferedInputStream(FileInputStream(motion), 1 shl 16).use { MotionData.read(it) }
        val label = Stabilizer.inputOf(data.headerJson).label
        val g = gain[label]
        return when (
            val outcome = Stabilizer.render(
                context, video, name, data, Edition.FOLDER,
                gain = floatArrayOf(g?.x ?: 1f, g?.y ?: 1f),
                onProgress = { waitWhileRecording() },
            )
        ) {
            // An empty copy (no frame rendered) never replaces the video.
            is Stabilizer.Outcome.Saved -> if (keepOriginal || outcome.seconds <= 0f) {
                tr("Stabilized copy saved to Movies/%s", Edition.FOLDER) to outcome.uri
            } else {
                dropOriginal(context, video, motion)
                tr("Stabilized video saved to Movies/%s", Edition.FOLDER) to outcome.uri
            }
            Stabilizer.Outcome.NoPlan -> tr("This video can't be stabilized (selfie camera or no motion data)") to null
        }
    }

    /**
     * Stabilized only: the video and its motion data go once the steadied copy is saved. The app made the video, so it
     * may delete it without asking; if it can't, both files stay.
     */
    private fun dropOriginal(context: Context, video: Uri, motion: File) {
        val deleted = runCatching { context.contentResolver.delete(video, null, null) }
            .onFailure { Log.w(TAG, "couldn't delete the original $video", it) }
            .getOrDefault(0)
        if (deleted > 0) motion.delete()
    }
}
