package app.rawboy.camera.timelapse

import android.app.ActivityManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.IBinder
import android.os.PowerManager
import android.os.SystemClock
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import app.rawboy.camera.Edition
import app.rawboy.camera.R
import app.rawboy.camera.i18n.tr
import app.rawboy.device.DeviceMemory
import app.rawboy.export.FrameClip
import app.rawboy.export.GifWriter
import app.rawboy.gl.PreviewImage
import app.rawboy.gl.ShaderParams
import app.rawboy.gl.ThumbnailRenderer
import app.rawboy.session.PhotoSession
import java.io.File
import java.io.IOException
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job as Work
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Makes the finished files of series, one at a time: a video from the originals, or a GIF. Belongs to no screen: the editor can be
 * closed meanwhile, and the app too ([SeriesExportService]); the series' tile shows how far it is. The file stays with the series,
 * so asked for again with the same edits nothing is rendered, and the originals can go later and leave the video. All calls on the
 * main thread. Port of iOS `SeriesExports.swift`.
 */
internal object SeriesExports {
    data class Job(
        val id: String,
        /** Null while the originals are copied out ([copyOriginals]). */
        val kind: SeriesExportKind?,
        val total: Int,
        val done: Int = 0,
        /** Seconds the rest takes at the pace so far; null in the first frames. */
        val left: Int? = null,
        /** The phone is too hot to develop: the export stands still. */
        val hot: Boolean = false,
    ) {
        val fraction: Float get() = done.toFloat() / max(1, total)
    }

    /** A finished file of [series] to be saved or shared, under the [name] other apps show. */
    data class Ready(val series: String, val file: File, val name: String, val kind: SeriesExportKind, val saved: Boolean = false)

    private val _job = MutableStateFlow<Job?>(null)
    val job: StateFlow<Job?> = _job.asStateFlow()

    private val _ready = MutableStateFlow<Ready?>(null)
    val ready: StateFlow<Ready?> = _ready.asStateFlow()

    /** The [ready] file's sheet is open; else only a message says that it is there. */
    val offered = MutableStateFlow(false)

    /** Something to say about the export of [series]. */
    data class Notice(val series: String, val text: String)

    /** What went wrong, for whichever screen is open. */
    private val _notices = MutableStateFlow<List<Notice>>(emptyList())
    val notices: StateFlow<List<Notice>> = _notices.asStateFlow()

    /** Counts the packages changed here, so that the gallery's list is read again. */
    private val _changes = MutableStateFlow(0)
    val changes: StateFlow<Int> = _changes.asStateFlow()

    /** The progress sheet is up: the finished file's sheet opens in its place. */
    var watched = false

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var work: Work? = null

    /** What is being done, for the progress sheet and the notification. */
    fun title(job: Job?): String = when {
        job == null || job.kind == SeriesExportKind.FAST || job.kind == SeriesExportKind.FINAL -> tr("Making the video")
        job.kind == SeriesExportKind.GIF -> tr("Making the GIF")
        else -> tr("Copying the originals")
    }

    fun closeNotice(notice: Notice) = _notices.update { it - notice }

    fun closeReady() {
        offered.value = false
        _ready.value = null
    }

    fun cancel() {
        work?.cancel()
    }

    /** What a finished file was made of: with the same again it needn't be made. */
    internal fun edits(series: TimelapseManifest.Series, state: String, frames: Int): String {
        val text = "1|$state|${series.fps}|${series.every}|${series.trimStart}|${series.trimEnd}|$frames"
        return MessageDigest.getInstance("SHA-256").digest(text.toByteArray()).joinToString("") { "%02x".format(it) }
    }

    /** The finished file of [kind] with these very edits is there already. Reads the disk. */
    fun isMade(store: TimelapseStore, kind: SeriesExportKind, manifest: TimelapseManifest, state: String, frames: Int): Boolean {
        val series = manifest.series ?: return false
        val made = store.load(manifest.id)?.series?.made?.get(kind.id) ?: return false
        return made == edits(series, state, frames) && store.madeFile(manifest.id, kind).exists()
    }

    /** "RawBoy timelapse 2026-12-26 1913 4K.mp4". */
    internal fun shareName(created: Long, kind: SeriesExportKind?): String =
        "RawBoy timelapse " + SimpleDateFormat("yyyy-MM-dd HHmm", Locale.ROOT).format(Date(created)) + when (kind) {
            SeriesExportKind.FAST -> " 1080p.mp4"
            SeriesExportKind.FINAL -> " 4K.mp4"
            SeriesExportKind.GIF -> ".gif"
            null -> ".mp4"
        }

    /** [state]: the develop of every frame. A file that is there already is only offered. */
    fun start(context: Context, kind: SeriesExportKind, manifest: TimelapseManifest, state: String) {
        val app = context.applicationContext
        val series = manifest.series ?: return
        if (_job.value != null) {
            notice(tr("Another series is being exported. Start this one when it ends."), manifest.id)
            return
        }
        closeReady()
        val store = IntervalRecorder.storeOf(app)
        // Held from here on, so that a second tap starts nothing.
        _job.value = Job(manifest.id, kind, max(1, series.picked(manifest.frameCount).size))
        SeriesExportService.start(app)
        work = scope.launch {
            val file = store.madeFile(manifest.id, kind)
            val part = File(file.path + ".part")
            var source: SeriesSource? = null
            try {
                val opened = withContext(Dispatchers.IO) { SeriesSource.of(app, store, manifest) } ?: throw IOException(tr("The frames can't be opened."))
                source = opened
                if (!withContext(Dispatchers.IO) { isMade(store, kind, manifest, state, opened.count) }) {
                    val clip = series.picked(opened.count)
                    val picked = if (kind == SeriesExportKind.GIF) SeriesGif.pick(clip, series.fps) else clip
                    _job.value = Job(manifest.id, kind, picked.size)
                    val pace = Pace(app)
                    val missing = if (kind == SeriesExportKind.GIF) gif(opened, picked, state, part, pace) else video(opened, picked, state, series.fps, kind, part, pace)
                    IntervalRecorder.paceOf(app).learn(series.format, kind, picked.size, pace.seconds())
                    withContext(Dispatchers.IO) {
                        if (!part.renameTo(file)) throw IOException("Could not name ${file.name}")
                        store.update(manifest.id) { m -> m.copy(series = m.series?.let { it.copy(made = it.made + (kind.id to edits(series, state, opened.count))) }) }
                    }
                    if (missing > 0) notice(tr("Frames that couldn't be read: %s. A neighbouring frame stands in for each.", missing), manifest.id)
                }
                _ready.value = Ready(manifest.id, file, shareName(manifest.created, kind), kind)
                offered.value = watched
                SeriesExportService.done(app, tr(if (kind == SeriesExportKind.GIF) "The GIF is ready" else "The video is ready"))
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                Log.e(TAG, "series export", e)
                val text = tr("Export failed: %s", e.message ?: e.javaClass.simpleName)
                notice(text, manifest.id)
                SeriesExportService.done(app, text)
            } finally {
                part.delete()
                source?.close()
                work = null
                _job.value = null
                _changes.update { it + 1 }
            }
        }
    }

    /** Copies the frames as they are into a folder of their own under [tree], which the person picked. */
    fun copyOriginals(context: Context, manifest: TimelapseManifest, tree: Uri) {
        val app = context.applicationContext
        val series = manifest.series ?: return
        if (_job.value != null) {
            notice(tr("Another series is being exported. Start this one when it ends."), manifest.id)
            return
        }
        _job.value = Job(manifest.id, null, max(1, manifest.frameCount))
        SeriesExportService.start(app)
        work = scope.launch {
            try {
                val files = withContext(Dispatchers.IO) { IntervalRecorder.storeOf(app).frames(manifest.id) }
                _job.value = Job(manifest.id, null, files.size)
                val pace = Pace(app)
                withContext(Dispatchers.IO) {
                    val resolver = app.contentResolver
                    val root = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
                    val folder = DocumentsContract.createDocument(resolver, root, DocumentsContract.Document.MIME_TYPE_DIR, shareName(manifest.created, null).removeSuffix(".mp4"))
                        ?: throw IOException("Cannot write there")
                    val mime = if (series.format.isRaw) "image/x-adobe-dng" else "image/jpeg"
                    files.forEachIndexed { i, file ->
                        ensureActive()
                        val to = DocumentsContract.createDocument(resolver, folder, mime, file.name) ?: throw IOException("Cannot write ${file.name}")
                        val out = resolver.openOutputStream(to) ?: throw IOException("Cannot write ${file.name}")
                        out.use { file.inputStream().use { from -> from.copyTo(it) } }
                        pace.report(i + 1)
                    }
                }
                val text = tr("The originals are copied: %s", IntervalText.frames(files.size))
                notice(text, manifest.id)
                SeriesExportService.done(app, text)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                Log.e(TAG, "originals", e)
                notice(tr("Export failed: %s", e.message ?: e.javaClass.simpleName), manifest.id)
            } finally {
                work = null
                _job.value = null
            }
        }
    }

    /** A video that is all that is left of its series ([TimelapseManifest.Kind.VIDEO]). */
    fun offer(store: TimelapseStore, manifest: TimelapseManifest) {
        _ready.value = Ready(manifest.id, store.videoFile(manifest.id), shareName(manifest.created, null), SeriesExportKind.FINAL)
        offered.value = true
    }

    private fun notice(text: String, series: String) = Notice(series, text).let { n -> _notices.update { if (n in it) it else it + n } }

    fun uriOf(context: Context, ready: Ready): Uri = FileProvider.getUriForFile(context, "${context.packageName}.reports", ready.file, ready.name)

    /** Puts a copy of the finished file in the phone's gallery; false when that didn't work. */
    suspend fun save(context: Context, ready: Ready): Boolean {
        val app = context.applicationContext
        val saved = withContext(Dispatchers.IO) { runCatching { copyToGallery(app, ready) }.onFailure { Log.e(TAG, "save", it) } }
        saved.onSuccess { _ready.update { r -> if (r?.file == ready.file) r.copy(saved = true) else r } }
        saved.onFailure { notice(tr("Couldn't save: %s", it.message ?: it.javaClass.simpleName), ready.series) }
        return saved.isSuccess
    }

    private fun copyToGallery(app: Context, ready: Ready) {
        val video = ready.kind != SeriesExportKind.GIF
        val collection = if (video) MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY) else MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, ready.name)
            put(MediaStore.MediaColumns.MIME_TYPE, ready.kind.mime)
            put(MediaStore.MediaColumns.RELATIVE_PATH, (if (video) Environment.DIRECTORY_MOVIES else Environment.DIRECTORY_PICTURES) + "/" + Edition.FOLDER)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val uri = app.contentResolver.insert(collection, values) ?: throw IOException("No place in the gallery")
        try {
            val out = app.contentResolver.openOutputStream(uri) ?: throw IOException("Could not write")
            out.use { ready.file.inputStream().use { from -> from.copyTo(it) } }
            app.contentResolver.update(uri, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null)
        } catch (e: Throwable) {
            app.contentResolver.delete(uri, null, null)
            throw e
        }
    }

    // ---- Making ----

    /** Time spent in an export; waits for a cooler phone say nothing about its pace. */
    private class Pace(app: Context) {
        private val power = app.getSystemService(PowerManager::class.java)
        private val start = SystemClock.elapsedRealtime()
        private var waited = 0L

        fun seconds(): Double = (SystemClock.elapsedRealtime() - start - waited) / 1000.0

        private fun isHot() = power.currentThermalStatus >= PowerManager.THERMAL_STATUS_SEVERE

        /** Waits while the phone is too hot. */
        suspend fun cool() {
            if (!isHot()) return
            val from = SystemClock.elapsedRealtime()
            _job.update { it?.copy(hot = true) }
            while (isHot()) delay(2_000)
            _job.update { it?.copy(hot = false) }
            waited += SystemClock.elapsedRealtime() - from
        }

        fun report(done: Int) = _job.update { j ->
            j?.copy(done = done, left = if (done >= 3 && done < j.total) max(1, (seconds() / done * (j.total - done)).toInt()) else null)
        }
    }

    /** A frame decoded and ready to be developed, with the size its crop has in the photo. */
    private class Frame(val params: ShaderParams, val preview: PreviewImage)

    private fun limit(kind: SeriesExportKind): Pair<Int, Int> = if (kind == SeriesExportKind.FINAL) 2160 to 3840 else 1080 to 1920

    /** The clip's size for a photo developed with [p]. */
    private fun sizeOf(p: ShaderParams, kind: SeriesExportKind): Pair<Int, Int> {
        val (short, long) = limit(kind)
        return clipSize(p.lens.outputWidth, p.lens.outputHeight, short, long)
    }

    private suspend fun decode(source: SeriesSource, index: Int, state: String, kind: SeriesExportKind): Frame {
        source.open(index, draft = kind != SeriesExportKind.FINAL).use { img ->
            val defaults = PhotoSession.asShotDefaults(img)
            val (base, bloom) = PhotoSession.copiesOf(img)
            val params = source.shaderParams(source.params(state, index, defaults), defaults, img.lens, base, bloom)
            // As many pixels as the clip shows, the crop's share of the photo taken into account.
            val (w, _) = sizeOf(params, kind)
            val side = ceil(max(img.width, img.height) * (w.toDouble() / params.lens.outputWidth)).toInt()
            return Frame(params, img.createPreview(side))
        }
    }

    /** A frame that didn't open is tried once more: memory may have been short for a moment. */
    private suspend fun tried(source: SeriesSource, index: Int, state: String, kind: SeriesExportKind): Result<Frame> {
        var failure: Throwable? = null
        repeat(2) {
            try {
                return Result.success(decode(source, index, state, kind))
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                failure = e
            }
        }
        return Result.failure(failure!!)
    }

    /**
     * Goes through the [picked] frames in order: each is decoded ahead of its turn on another thread while [use] works on the one
     * before. A decoded frame holds up to 50 MB, so phones with little memory get one at a time.
     */
    private suspend fun each(source: SeriesSource, picked: List<Int>, state: String, kind: SeriesExportKind, pace: Pace, use: suspend (Result<Frame>) -> Unit) = coroutineScope {
        val lanes = if (DeviceMemory.heavyFeatures) 2 else 1
        val ahead = ArrayDeque<Deferred<Result<Frame>>>()
        var next = 0
        for (n in picked.indices) {
            pace.cool()
            while (next < picked.size && ahead.size < lanes) {
                val index = picked[next++]
                ahead += async(Dispatchers.Default) { tried(source, index, state, kind) }
            }
            val frame = ahead.removeFirst().await()
            ensureActive()
            use(frame)
            pace.report(n + 1)
        }
    }

    /** The video in [file]; returns how many frames couldn't be read. */
    private suspend fun video(source: SeriesSource, picked: List<Int>, state: String, fps: Int, kind: SeriesExportKind, file: File, pace: Pace): Int {
        // The GPU context and the encoder belong to one thread.
        val thread = Executors.newSingleThreadExecutor { Thread(it, "RawBoy-series-export") }.asCoroutineDispatcher()
        val gaps = SeriesGaps<Unit>(picked.size)
        var clip: FrameClip? = null
        try {
            each(source, picked, state, kind, pace) { frame ->
                withContext(thread) {
                    gaps.next(frame.map { }).forEachIndexed { i, _ ->
                        val picture = frame.getOrNull()
                        if (picture != null && i == 0) {
                            val to = clip ?: sizeOf(picture.params, kind).let { (w, h) -> FrameClip(file, w, h, fps) }.also { clip = it }
                            to.add(picture.params, picture.preview)
                        } else {
                            clip!!.repeat()
                        }
                    }
                }
            }
            gaps.end()
            withContext(thread) { clip!!.finish() }
        } finally {
            // Also when it was stopped: the encoder has to be let go of.
            withContext(NonCancellable + thread) { clip?.close() }
            thread.close()
        }
        Log.i(TAG, "series video: ${picked.size} frames, ${gaps.missing} unreadable, ${pace.seconds()} s")
        return gaps.missing
    }

    private suspend fun gif(source: SeriesSource, picked: List<Int>, state: String, file: File, pace: Pace): Int {
        val gaps = SeriesGaps<IntArray>(picked.size)
        val renderer = ThumbnailRenderer()
        try {
            file.outputStream().buffered().use { out ->
                var gif: GifWriter? = null
                var size = 0 to 0
                each(source, picked, state, SeriesExportKind.GIF, pace) { frame ->
                    val picture = frame.getOrNull()?.let { f ->
                        // The width is what counts, whichever way it was shot. Developed as the 1080p video's and scaled down.
                        val large = renderer.render(f.params, f.preview, 1920)
                        val small = Bitmap.createScaledBitmap(large, SeriesGif.WIDTH, max(1, large.height * SeriesGif.WIDTH / large.width), true)
                        if (size.first == 0) size = small.width to small.height
                        IntArray(size.first * size.second).also { small.getPixels(it, 0, size.first, 0, 0, size.first, min(size.second, small.height)) }
                    }
                    withContext(Dispatchers.Default) {
                        for (p in gaps.next(if (picture != null) Result.success(picture) else Result.failure(frame.exceptionOrNull()!!))) {
                            val to = gif ?: GifWriter(out, size.first, size.second, SeriesGif.FPS).also { gif = it }
                            to.add(p)
                        }
                    }
                }
                gaps.end()
                gif?.finish()
            }
        } finally {
            renderer.close()
        }
        return gaps.missing
    }

    private const val TAG = "RawBoySeriesExport"
}

/** Keeps the app alive while [SeriesExports] is at work, with the frames done in its notification. */
class SeriesExportService : Service() {
    private var following: Work? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var lastStartId = 0

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        lastStartId = startId
        channel(this)
        val first = notification(SeriesExports.job.value)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) startForeground(NOTIFICATION, first, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        else startForeground(NOTIFICATION, first)
        if (wakeLock == null) {
            wakeLock = getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "RawBoyCamera:series").apply {
                setReferenceCounted(false)
                acquire(LONGEST_MS)
            }
        }
        if (following == null) {
            following = CoroutineScope(Dispatchers.Main).launch {
                var shown = -1
                SeriesExports.job.collect { job ->
                    if (job == null) {
                        stopSelf(lastStartId)
                    } else if ((job.fraction * 100).toInt() != shown) {
                        shown = (job.fraction * 100).toInt()
                        getSystemService(NotificationManager::class.java).notify(NOTIFICATION, notification(job))
                    }
                }
            }
        } else if (SeriesExports.job.value == null) {
            // An export that was over before this call came: the flow has nothing new to tell the collector.
            stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    private fun notification(job: SeriesExports.Job?): Notification = NotificationCompat.Builder(this, CHANNEL)
        .setSmallIcon(R.drawable.ic_launcher_monochrome)
        .setContentTitle(SeriesExports.title(job))
        .setContentText(job?.let { tr("%s of %s frames", it.done, it.total) })
        .setProgress(100, ((job?.fraction ?: 0f) * 100).toInt(), job == null)
        .setOngoing(true)
        .setSilent(true)
        .build()

    /** Android 15 limits these services to some hours a day; the export goes on as long as the app is left alone. */
    override fun onTimeout(startId: Int, fgsType: Int) = stopSelf()

    override fun onDestroy() {
        following?.cancel()
        wakeLock?.release()
        super.onDestroy()
    }

    internal companion object {
        private const val CHANNEL = "series"
        private const val NOTIFICATION = 4
        private const val RESULT = 5
        private const val LONGEST_MS = 6 * 3600_000L

        fun start(context: Context) {
            runCatching { ContextCompat.startForegroundService(context, Intent(context, SeriesExportService::class.java)) }
                .onFailure { Log.w("RawBoySeriesExport", "service", it) }
        }

        private fun channel(context: Context) = context.getSystemService(NotificationManager::class.java)
            .createNotificationChannel(NotificationChannel(CHANNEL, tr("Timelapse export"), NotificationManager.IMPORTANCE_LOW))

        /** The outcome, for whoever has left the app meanwhile (needs the permission for notifications). */
        fun done(context: Context, text: String) {
            val state = ActivityManager.RunningAppProcessInfo().also(ActivityManager::getMyMemoryState)
            if (state.importance <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND) return
            runCatching {
                channel(context)
                val open = context.packageManager.getLaunchIntentForPackage(context.packageName)
                val n = NotificationCompat.Builder(context, CHANNEL).setSmallIcon(R.drawable.ic_launcher_monochrome).setContentTitle(text).setAutoCancel(true)
                    .setContentIntent(open?.let { PendingIntent.getActivity(context, 0, it, PendingIntent.FLAG_IMMUTABLE) }).build()
                context.getSystemService(NotificationManager::class.java).notify(RESULT, n)
            }
        }
    }
}
