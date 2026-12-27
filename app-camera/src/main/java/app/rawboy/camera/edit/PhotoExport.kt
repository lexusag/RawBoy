package app.rawboy.camera.edit

import android.content.Context
import android.graphics.BitmapFactory
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.util.Log
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.FileProvider
import androidx.exifinterface.media.ExifInterface
import app.rawboy.camera.CameraSettings
import app.rawboy.camera.gallery.GalleryItemGroup
import app.rawboy.camera.gallery.GalleryRawEntry
import app.rawboy.camera.gallery.PrivatePhotos
import java.io.File
import java.io.IOException
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * The work behind the Export sheet, for the editor's photo ([open], with its [state]) or for photos of the gallery, which are
 * opened one at a time. Copies that are finished stay when it is stopped. Main thread; [close] when the sheet is gone.
 */
internal class PhotoExport(
    private val app: Context,
    private val scope: CoroutineScope,
    val items: List<GalleryItemGroup>,
    private val settings: CameraSettings,
    private val open: OpenPhoto?,
    private val state: () -> EditState?,
    private val onSaved: (Uri) -> Unit,
    private val onShare: (List<Uri>, String) -> Unit,
) {
    /** Where finished files go. */
    sealed interface To {
        /** The phone's gallery. */
        data object Photos : To

        /** Another app. */
        data object Share : To

        /** A folder the user picked, for a RAW with its edits. */
        data class Folder(val tree: Uri) : To
    }

    /** Working on photo [at] of [of], [part] of it done. */
    data class Progress(val at: Int, val of: Int, val part: Float)

    /** What came of it: [done] of them, [there] of these saved before; [failed] weren't made. */
    data class Outcome(val done: Int, val there: Int, val failed: Int, val to: To, val error: String? = null)

    var choice by mutableStateOf(ExportChoice.load(app))
        private set
    var progress by mutableStateOf<Progress?>(null)
        private set
    var outcome by mutableStateOf<Outcome?>(null)
        private set

    /** One of the photos says where it was taken. */
    var hasPlace by mutableStateOf(false)
        private set

    /** The size of the one photo's file in bytes; null while it isn't known. */
    var fileSize by mutableStateOf<Long?>(null)
        private set

    /** The one photo's size in pixels as it would be exported whole. */
    var pixels by mutableStateOf<Pair<Int, Int>?>(null)
        private set

    val photos = items.filter { !it.primary.isVideo }
    val raws = photos.count { it.raw != null }
    val videos = items.size - photos.size

    private val store = PhotoEditStore.get(app)
    private val copies = SavedCopies(app)
    private var job: Job? = null
    private var sizeJob: Job? = null

    /** One export or estimate at a time: both use the photo's one renderer. */
    private val lock = Mutex()

    /** The gallery's one photo, opened for the size and still open for the export. */
    private var opened: Pair<OpenPhoto, EditState>? = null

    init {
        if (choice.format !in ExportChoice.Format.offered(raws > 0)) choice = choice.copy(format = ExportChoice.Format.JPEG)
        scope.launch { hasPlace = withContext(Dispatchers.IO) { photos.any { placeOf(it.primary) || it.raw?.let(::placeOf) == true } } }
        estimate()
    }

    fun set(to: ExportChoice) {
        if (progress != null || to == choice) return
        choice = to
        outcome = null
        ExportChoice.save(app, to)
        estimate()
    }

    private fun edited(item: GalleryItemGroup): Boolean =
        if (open != null) state()?.let { it != EditState(open.bases.shot) } ?: false else store.hasEdit(PhotoEditStore.key(item))

    /** [item]'s file as it is, when that is what was asked for. */
    private suspend fun untouched(item: GalleryItemGroup): GalleryRawEntry? {
        val file = item.primary
        if (file.isRaw || edited(item) || !choice.suits(file.extension)) return null
        if (item.raw == null) return file
        // Settings › Smaller photos: the RAW beside it still has the whole size.
        val side = withContext(Dispatchers.IO) { longSideOf(file) }
        return file.takeIf { ExportChoice.isWhole(side) }
    }

    private fun longSideOf(entry: GalleryRawEntry): Int? = runCatching {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        app.contentResolver.openInputStream(Uri.parse(entry.id))?.use { BitmapFactory.decodeStream(it, null, bounds) }
        maxOf(bounds.outWidth, bounds.outHeight).takeIf { it > 0 }
    }.getOrNull()

    /** The one photo of the gallery, opened once. Under [lock]. */
    private suspend fun single(): Pair<OpenPhoto, EditState> {
        open?.let { photo -> return photo to (state() ?: throw IllegalStateException("No photo open")) }
        opened?.let { return it }
        val photo = OpenPhoto(app, scope, photos.single(), settings)
        try {
            return (photo to photo.open()).also { opened = it }
        } catch (t: Throwable) {
            photo.close()
            throw t
        }
    }

    private fun estimate() {
        fileSize = null
        val item = photos.singleOrNull() ?: return
        sizeJob?.cancel()
        sizeJob = scope.launch {
            delay(ESTIMATE_DELAY_MS)
            val now = choice
            val me = coroutineContext[Job]
            try {
                val asItIs = if (now.format == ExportChoice.Format.RAW) item.raw else untouched(item)
                fileSize = if (asItIs != null) {
                    withContext(Dispatchers.IO) { sizeOf(Uri.parse(asItIs.id)) }
                } else {
                    lock.withLock {
                        val (photo, state) = single()
                        pixels = photo.sizeOf(state)
                        photo.estimate(state, now.settings(settings)) { me?.isActive != false }
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                Log.w(TAG, "no estimate of the file size", e)
            }
        }
    }

    fun start(to: To) {
        if (progress != null) return
        sizeJob?.cancel()
        outcome = null
        // Videos have nothing to export and only go along to another app.
        val todo = if (to == To.Share) items else photos.filter { choice.format != ExportChoice.Format.RAW || it.raw != null }
        val files = ArrayList<Uri>()
        val made = ArrayList<Uri>()
        var done = 0
        var there = 0
        var failed = 0
        var error: String? = null
        progress = Progress(1, todo.size, 0f)
        job = scope.launch {
            val me = coroutineContext[Job]
            try {
                lock.withLock {
                    val dir = File(app.cacheDir, "$SHARED/${System.currentTimeMillis()}")
                    withContext(Dispatchers.IO) { clearOld() }
                    for ((i, item) in todo.withIndex()) {
                        progress = Progress(i + 1, todo.size, 0f)
                        val part: (Float) -> Unit = { f ->
                            // Thrown between two tiles: the unfinished file is deleted, the finished ones stay.
                            if (me?.isActive == false) throw CancellationException("stopped")
                            scope.launch { progress = progress?.copy(part = f) }
                        }
                        try {
                            when {
                                item.primary.isVideo -> files += Uri.parse(item.primary.id)
                                choice.format == ExportChoice.Format.RAW -> if (item.raw != null) files += raw(item, item.raw, to, dir) else continue
                                to == To.Share -> files += shared(item, dir, part)
                                else -> {
                                    val key = copies.key(item, if (edited(item)) editText(item) else null, choice)
                                    val file = untouched(item)?.takeIf { choice.location || !withContext(Dispatchers.IO) { placeOf(it) } }
                                    val old = file?.id?.takeIf { !PrivatePhotos.isPrivate(item) } ?: copies[key]
                                    if (old != null && withContext(Dispatchers.IO) { readable(Uri.parse(old)) }) {
                                        there++
                                    } else {
                                        val uri = if (file != null) withContext(Dispatchers.IO) { PrivatePhotos.copyToPhotos(app, file).first }
                                        else photo(item) { photo, state -> photo.export(state, choice.settings(settings), part) }
                                        copies[key] = uri.toString()
                                        made += uri
                                    }
                                }
                            }
                            done++
                        } catch (e: CancellationException) {
                            throw e
                        } catch (e: Throwable) {
                            Log.w(TAG, "could not export ${item.primary.displayName}", e)
                            failed++
                            error = e.message ?: e.javaClass.simpleName
                        }
                    }
                }
                if (to == To.Share && files.isNotEmpty()) files.map { PrivatePhotos.shared(app, it) }.let { onShare(it, mimeOf(it)) }
            } finally {
                made.forEach(onSaved)
                progress = null
                outcome = Outcome(done, there, failed, to, error)
            }
        }
    }

    fun stop() {
        job?.cancel()
    }

    /** The sheet is gone. The gallery's photo is let go once nothing works on it. */
    fun close() {
        job?.cancel()
        sizeJob?.cancel()
        scope.launch {
            lock.withLock {
                opened?.first?.close()
                opened = null
            }
        }
    }

    private suspend fun <T> photo(item: GalleryItemGroup, use: suspend (OpenPhoto, EditState) -> T): T {
        if (open != null || photos.size == 1) return single().let { use(it.first, it.second) }
        return OpenPhoto(app, scope, item, settings).use { photo -> use(photo, photo.open()) }
    }

    private suspend fun editText(item: GalleryItemGroup): String? =
        if (open != null) state()?.let { PhotoEditStore.text(it) } else withContext(Dispatchers.IO) { store.editText(PhotoEditStore.key(item)) }

    // ---- For another app ----

    private suspend fun shared(item: GalleryItemGroup, dir: File, part: (Float) -> Unit): Uri {
        untouched(item)?.let { file ->
            val uri = Uri.parse(file.id)
            if (choice.location || !withContext(Dispatchers.IO) { placeOf(file) }) return uri
            if (choice.format == ExportChoice.Format.JPEG) return withContext(Dispatchers.IO) { withoutPlace(uri, fileIn(dir, file.displayName)) }
        }
        return photo(item) { photo, state ->
            val name = photo.copyFileName(state, requireNotNull(choice.format.file).extension)
            val file = withContext(Dispatchers.IO) { fileIn(dir, name) }
            photo.exportTo(file, state, choice.settings(settings), part)
            provided(file)
        }
    }

    /** The DNG as it is, and its edits if it has any. */
    private suspend fun raw(item: GalleryItemGroup, entry: GalleryRawEntry, to: To, dir: File): List<Uri> {
        val dng = Uri.parse(entry.id)
        val edits = if (edited(item)) photo(item) { photo, state -> photo.sidecar(state) } else null
        return withContext(Dispatchers.IO) {
            val xmp = edits?.let { text -> fileIn(dir, DevelopSidecar.name(entry.displayName)).also { it.writeText(text) } }
            if (to is To.Folder) {
                val made = put(to.tree, entry.displayName, "image/x-adobe-dng", dng)
                // The folder may have given the DNG another name: the edits have to have the same.
                if (xmp != null) put(to.tree, DevelopSidecar.name(made), "application/octet-stream", Uri.fromFile(xmp))
                emptyList()
            } else {
                listOfNotNull(dng, xmp?.let(::provided))
            }
        }
    }

    /** Copies [from] into the folder [tree]; the name it got there. */
    private fun put(tree: Uri, name: String, mime: String, from: Uri): String {
        val resolver = app.contentResolver
        val folder = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
        val to = DocumentsContract.createDocument(resolver, folder, mime, name) ?: throw IOException("Cannot write $name")
        try {
            val input = resolver.openInputStream(from) ?: throw IOException("Cannot read $name")
            input.use { i -> (resolver.openOutputStream(to, "w") ?: throw IOException("Cannot write $name")).use { o -> i.copyTo(o, 1 shl 20) } }
        } catch (t: Throwable) {
            runCatching { DocumentsContract.deleteDocument(resolver, to) }
            throw t
        }
        return resolver.query(to, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null } ?: name
    }

    private fun withoutPlace(from: Uri, to: File): Uri {
        app.contentResolver.openInputStream(from)?.use { i -> to.outputStream().use { i.copyTo(it) } } ?: throw IOException("Cannot read $from")
        ExifInterface(to).run {
            for (tag in PLACE_TAGS) setAttribute(tag, null)
            saveAttributes()
        }
        return provided(to)
    }

    private fun fileIn(dir: File, name: String): File {
        dir.mkdirs()
        val base = name.substringBeforeLast('.')
        val end = name.substringAfterLast('.')
        return generateSequence(0) { it + 1 }.map { File(dir, if (it == 0) name else "$base-$it.$end") }.first { !it.exists() }
    }

    private fun provided(file: File): Uri = FileProvider.getUriForFile(app, "${app.packageName}.reports", file)

    /** What was shared a day ago has been read by now. */
    private fun clearOld() {
        val old = System.currentTimeMillis() - 24 * 3600 * 1000L
        File(app.cacheDir, SHARED).listFiles()?.filter { it.lastModified() < old }?.forEach { it.deleteRecursively() }
    }

    private fun mimeOf(files: List<Uri>): String {
        val types = files.map { app.contentResolver.getType(it) ?: "application/octet-stream" }
        return types.distinct().singleOrNull() ?: if (types.all { it.startsWith("image/") }) "image/*" else "*/*"
    }

    private fun readable(uri: Uri): Boolean = runCatching { app.contentResolver.openFileDescriptor(uri, "r")?.use { true } }.getOrNull() == true

    private fun sizeOf(uri: Uri): Long? = runCatching { app.contentResolver.openFileDescriptor(uri, "r")?.use { it.statSize } }.getOrNull()?.takeIf { it > 0 }

    private fun placeOf(entry: GalleryRawEntry): Boolean =
        runCatching { app.contentResolver.openInputStream(Uri.parse(entry.id))?.use { ExifInterface(it).latLong != null } }.getOrNull() == true

    companion object {
        private const val TAG = "RawBoyCamera"
        private const val SHARED = "exports"
        private const val ESTIMATE_DELAY_MS = 350L
        private val PLACE_TAGS = listOf(
            ExifInterface.TAG_GPS_LATITUDE, ExifInterface.TAG_GPS_LATITUDE_REF, ExifInterface.TAG_GPS_LONGITUDE, ExifInterface.TAG_GPS_LONGITUDE_REF,
            ExifInterface.TAG_GPS_ALTITUDE, ExifInterface.TAG_GPS_ALTITUDE_REF, ExifInterface.TAG_GPS_TIMESTAMP, ExifInterface.TAG_GPS_DATESTAMP,
            ExifInterface.TAG_GPS_PROCESSING_METHOD, ExifInterface.TAG_GPS_SPEED, ExifInterface.TAG_GPS_SPEED_REF,
        )
    }
}
