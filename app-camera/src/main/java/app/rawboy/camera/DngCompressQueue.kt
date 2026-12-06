package app.rawboy.camera

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.os.BatteryManager
import android.util.Log
import java.io.File
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Kept DNGs waiting for their lossy JPEG XL re-save until the phone charges (Settings › Lossy JPEG XL DNG › *Compress
 * while charging*). The re-save (a second full demosaic plus a libjxl encode) took the CPU for many seconds a shot and
 * kept the phone awake in the pocket after every stop of a sightseeing day; the DNG is complete, only larger, until then.
 *
 * One entry per DNG in `files/dng-compress/`: `<n>.uri` holds the MediaStore URI, `<n>.jpg` the embedded preview to
 * write again (the re-save writes the previews it is given, so the one embedded at the shutter would be lost).
 * [DngCompressJob] works through them, oldest first, on [ShotSaver]'s DNG thread.
 */
object DngCompressQueue {
    private const val TAG = "RawBoyCamera"
    private const val DIR = "dng-compress"
    private const val JOB_ID = 0x524244 // "RBD"

    /** One waiting DNG. */
    class Entry(val uri: Uri, val preview: ByteArray?, internal val name: String)

    private fun dir(context: Context) = File(context.filesDir, DIR)

    /** True while the phone is on a charger (sticky battery broadcast; no receiver is registered). */
    fun isCharging(context: Context): Boolean {
        val status = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            ?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: return false
        return status == BatteryManager.BATTERY_STATUS_CHARGING || status == BatteryManager.BATTERY_STATUS_FULL
    }

    /** Queues [uri] (with the [preview] it carries) and makes sure the charging job is scheduled. */
    @Synchronized
    fun add(context: Context, uri: Uri, preview: ByteArray?) {
        val d = dir(context).apply { mkdirs() }
        val name = String.format(Locale.ROOT, "%013d-%04d", System.currentTimeMillis(), (0..9999).random())
        preview?.let { File(d, "$name.jpg").writeBytes(it) }
        // The URI file last: an entry without it is never read, so a crash in between leaves no half entry behind.
        File(d, "$name.uri").writeText(uri.toString())
        schedule(context)
    }

    /** The oldest waiting DNG, or null. */
    @Synchronized
    fun next(context: Context): Entry? {
        val files = dir(context).listFiles { f -> f.name.endsWith(".uri") }?.sortedBy { it.name } ?: return null
        for (f in files) {
            val name = f.name.removeSuffix(".uri")
            val uri = runCatching { Uri.parse(f.readText().trim()) }.getOrNull()
            if (uri == null) {
                remove(context, name)
                continue
            }
            val jpg = File(f.parentFile, "$name.jpg")
            return Entry(uri, if (jpg.exists()) runCatching { jpg.readBytes() }.getOrNull() else null, name)
        }
        return null
    }

    @Synchronized
    fun remove(context: Context, entry: Entry) = remove(context, entry.name)

    private fun remove(context: Context, name: String) {
        File(dir(context), "$name.uri").delete()
        File(dir(context), "$name.jpg").delete()
    }

    /** How many DNGs are waiting. */
    @Synchronized
    fun size(context: Context): Int = dir(context).listFiles { f -> f.name.endsWith(".uri") }?.size ?: 0

    /** Schedules [DngCompressJob] (charging, battery not low; kept over a restart) if anything waits. Idempotent. */
    fun schedule(context: Context) {
        if (size(context) == 0) return
        val scheduler = context.getSystemService(JobScheduler::class.java) ?: return
        if (scheduler.getPendingJob(JOB_ID) != null) return
        val job = JobInfo.Builder(JOB_ID, ComponentName(context, DngCompressJob::class.java))
            .setRequiresCharging(true)
            .setRequiresBatteryNotLow(true)
            .setPersisted(true)
            .build()
        runCatching { scheduler.schedule(job) }.onFailure { Log.w(TAG, "DNG compress job", it) }
    }
}

/**
 * Re-saves the DNGs in [DngCompressQueue] as lossy JPEG XL while the phone charges. Stops between files when the
 * system stops the job (unplugged, time limit) and asks to be rescheduled for the rest.
 */
class DngCompressJob : JobService() {
    private val stop = AtomicBoolean(false)

    override fun onStartJob(params: JobParameters): Boolean {
        stop.set(false)
        ShotSaver.compressQueued(applicationContext, stop) { more ->
            jobFinished(params, more)
        }
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        stop.set(true)
        return true
    }
}
