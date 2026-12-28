package app.rawboy.camera.gallery

import android.content.ContentUris
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.text.format.Formatter
import android.util.LruCache
import android.util.Size
import androidx.exifinterface.media.ExifInterface
import app.rawboy.camera.Edition
import app.rawboy.camera.LastShot
import app.rawboy.camera.ShotSaver
import app.rawboy.camera.edit.PhotoEditStore
import app.rawboy.export.TiffPreview
import java.io.FileInputStream
import app.rawboy.export.MediaStoreOutput
import java.util.Locale
import kotlin.math.max
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withContext

/** Structured EXIF and file details shown in the gallery's info sheet. */
data class GalleryExif(
    val fileName: String,
    val formatBadge: String,
    val capturedAtMs: Long,
    val dimensions: String?,
    val fileSize: String?,
    val camera: String?,
    val lens: String?,
    val exposure: String?,
    val duration: String?,
    val location: String?,
)

/**
 * Queries, pairs, decodes, and deletes RawBoy Camera's own MediaStore photos and videos
 * (`Pictures/RawBoy Camera`, `Pictures/RawBoy Camera/RAW`, `Movies/RawBoy Camera`) using
 * Scoped Storage ownership — no `READ_MEDIA_IMAGES` permission required.
 *
 * When the camera was opened over the lock screen, [refresh] accepts [sessionOnlyUris] so
 * only shots captured during that locked session are shown.
 */
class GalleryStore(private val app: Context) {
    /**
     * The `.motion` file recorded with a video (named after it), if it is still there: what "Stabilize" in the gallery
     * needs. Null for photos, for videos recorded without motion data, and for stabilized copies.
     */
    fun motionFileOf(item: GalleryItemGroup): java.io.File? {
        if (!item.primary.isVideo) return null
        val name = item.primary.displayName.substringBeforeLast('.')
        if (name.endsWith("-stab")) return null
        val file = java.io.File(app.getExternalFilesDir("motion") ?: return null, "$name.motion")
        return file.takeIf { it.isFile && it.length() > 0 }
    }

    /** Keep and Reject. */
    val marks by lazy { PhotoMarksStore(app) }

    /** The photos' edits; the first use lists a folder. */
    internal val edits by lazy { PhotoEditStore.get(app) }

    /** Changes with every edit of [item]; null without one. [edited] is [PhotoEditStore.edited]'s value. */
    internal fun editStamp(item: GalleryItemGroup, edited: Map<String, Long>): Long? =
        if (item.primary.isVideo) null else edited[PhotoEditStore.key(item)]

    internal fun isEdited(item: GalleryItemGroup, edited: Map<String, Long>): Boolean = editStamp(item, edited) != null

    /** [item] is edited, and the picture of it isn't made (yet). */
    internal suspend fun awaitsPreview(item: GalleryItemGroup, edited: Map<String, Long>): Boolean =
        isEdited(item, edited) && withContext(Dispatchers.IO) { editPreview(item) == null }

    private fun editPreview(item: GalleryItemGroup): java.io.File? =
        if (item.primary.isVideo) null else edits.previewFile(PhotoEditStore.key(item))

    private val _items = MutableStateFlow<List<GalleryItemGroup>>(emptyList())
    val items = _items.asStateFlow()

    private val _loading = MutableStateFlow(false)
    val loading = _loading.asStateFlow()

    private val thumbCache = object : LruCache<String, Bitmap>(96) {}

    private val photoPath = Environment.DIRECTORY_PICTURES + "/" + Edition.FOLDER + "/"
    private val rawPath = Environment.DIRECTORY_PICTURES + "/" + Edition.FOLDER + "/RAW/"
    private val videoPath = Environment.DIRECTORY_MOVIES + "/" + Edition.FOLDER + "/"

    /** Synchronously drops any items not in [sessionUris] (used immediately on lock-screen launches). */
    fun restrictTo(sessionUris: Set<Uri>) {
        if (sessionUris.isEmpty()) {
            _items.value = emptyList()
            return
        }
        val allowed = sessionUris.mapTo(HashSet()) { it.toString() }
        _items.value = _items.value.filter { it.primary.id in allowed }
    }

    /** Re-queries MediaStore for RawBoy Camera's shots. If [sessionOnlyUris] is non-null, keeps only those URIs. */
    suspend fun refresh(sessionOnlyUris: Set<Uri>? = null) {
        if (_items.value.isEmpty()) _loading.value = true
        val grouped = withContext(Dispatchers.IO) { queryPaired(sessionOnlyUris) }
        _items.value = grouped
        _loading.value = false
    }

    /** Loads the newest shot's thumbnail at launch so the shutter thumbnail isn't blank. */
    suspend fun loadStartupThumbnail(): LastShot? = withContext(Dispatchers.IO) {
        val grouped = queryPaired(sessionOnlyUris = null)
        _items.value = grouped
        lastShot()
    }

    /** The newest item a picture can be made of, for the shutter's neighbour: a file that doesn't open must not take the gallery's button away. */
    suspend fun lastShot(): LastShot? {
        for (item in _items.value.take(LAST_SHOT_TRIES)) loadThumbnail(item, sizePx = 160)?.let { return LastShot(Uri.parse(item.primary.id), it) }
        return null
    }

    /** Loads a grid thumbnail (LRU-cached in memory). */
    suspend fun loadThumbnail(item: GalleryItemGroup, sizePx: Int = 320): Bitmap? {
        val key = item.id + (editStamp(item, edits.edited.value)?.let { "@$it" } ?: "")
        thumbCache.get(key)?.let { return it }
        return withContext(Dispatchers.IO) {
            val uri = Uri.parse(item.primary.id)
            val bitmap = editPreview(item)?.let { decodeSampledBitmap(Uri.fromFile(it), sizePx * 2) } ?: loadThumbnailBitmap(uri, item.primary.isVideo, sizePx)
            bitmap?.also { thumbCache.put(key, it) }
        }
    }

    /** Decodes a screen-sized full image for the single-photo pager, respecting EXIF orientation. */
    suspend fun loadFullImage(item: GalleryItemGroup, maxLongSide: Int = 2560): Bitmap? = withContext(Dispatchers.IO) {
        val uri = Uri.parse(item.primary.id)
        if (item.primary.isVideo) return@withContext loadThumbnailBitmap(uri, isVideo = true, sizePx = 1280)
        editPreview(item)?.let { decodeSampledBitmap(Uri.fromFile(it), maxLongSide) } ?: decodeSampledBitmap(uri, maxLongSide) ?: loadThumbnailBitmap(uri, isVideo = false, sizePx = 1600)
    }

    /** Moves photos that are only in RawBoy to the phone's gallery; how many made it. */
    suspend fun moveToPhotos(items: List<GalleryItemGroup>, sessionOnlyUris: Set<Uri>? = null): Int {
        // A DNG is written again after its shot is developed: moved after that. The compression while charging isn't counted
        // here; PrivatePhotos.alone keeps it off the files being moved.
        ShotSaver.pending.first { it == 0 }
        return withContext(Dispatchers.IO) { PrivatePhotos.moveToPhotos(app, items).also { _items.value = queryPaired(sessionOnlyUris) } }
    }

    /** Deletes one or more gallery items (both JPEG/HEIC and DNG when paired) from MediaStore. */
    suspend fun delete(targets: List<GalleryItemGroup>, sessionOnlyUris: Set<Uri>? = null): Int = withContext(Dispatchers.IO) {
        var deleted = 0
        for (item in targets) {
            thumbCache.remove(item.id)
            var gone = true
            for (id in item.allIds) {
                if (runCatching { MediaStoreOutput.delete(app.contentResolver, Uri.parse(id)) }.getOrDefault(false)) deleted++ else gone = false
            }
            if (gone) marks.set(null, item)
            if (gone && !item.primary.isVideo) edits.forget(PhotoEditStore.key(item))
        }
        val grouped = queryPaired(sessionOnlyUris)
        _items.value = grouped
        deleted
    }

    /** Reads EXIF or video metadata for the info sheet. */
    suspend fun loadExif(item: GalleryItemGroup): GalleryExif = withContext(Dispatchers.IO) {
        val primaryUri = Uri.parse(item.primary.id)
        val rawUri = item.raw?.takeIf { it.id != item.primary.id }?.let { Uri.parse(it.id) }
        val badge = GalleryPairing.badge(item)
        val sizeText = formatFileSize(primaryUri, rawUri)

        if (item.primary.isVideo) {
            val retriever = MediaMetadataRetriever()
            var dims: String? = null
            var loc: String? = null
            runCatching {
                retriever.setDataSource(app, primaryUri)
                val w = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull()
                val h = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull()
                val rot = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
                if (w != null && h != null && w > 0 && h > 0) {
                    dims = if (rot == 90 || rot == 270) "$h × $w" else "$w × $h"
                }
                loc = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_LOCATION)
            }
            runCatching { retriever.release() }
            return@withContext GalleryExif(
                fileName = item.primary.displayName,
                formatBadge = badge,
                capturedAtMs = item.dateAddedSeconds * 1000L,
                dimensions = dims,
                fileSize = sizeText,
                camera = null,
                lens = null,
                exposure = null,
                duration = GalleryPairing.formatDuration(item.primary.durationSeconds),
                location = loc,
            )
        }

        var dims: String? = null
        var camera: String? = null
        var lens: String? = null
        var exposure: String? = null
        var loc: String? = null

        runCatching {
            app.contentResolver.openInputStream(primaryUri)?.use { stream ->
                val exif = ExifInterface(stream)
                val w = exif.getAttributeInt(ExifInterface.TAG_IMAGE_WIDTH, 0)
                val h = exif.getAttributeInt(ExifInterface.TAG_IMAGE_LENGTH, 0)
                val orient = exif.getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
                if (w > 0 && h > 0) {
                    val swapped = orient == ExifInterface.ORIENTATION_ROTATE_90 || orient == ExifInterface.ORIENTATION_ROTATE_270 ||
                        orient == ExifInterface.ORIENTATION_TRANSPOSE || orient == ExifInterface.ORIENTATION_TRANSVERSE
                    dims = if (swapped) "$h × $w" else "$w × $h"
                }
                val make = exif.getAttribute(ExifInterface.TAG_MAKE)?.trim().orEmpty()
                val model = exif.getAttribute(ExifInterface.TAG_MODEL)?.trim().orEmpty()
                camera = when {
                    model.isNotEmpty() && make.isNotEmpty() && !model.startsWith(make, ignoreCase = true) -> "$make $model"
                    model.isNotEmpty() -> model
                    make.isNotEmpty() -> make
                    else -> null
                }
                lens = exif.getAttribute(ExifInterface.TAG_LENS_MODEL)?.trim()?.takeIf { it.isNotEmpty() }

                val parts = ArrayList<String>(4)
                val focal35 = exif.getAttributeInt(ExifInterface.TAG_FOCAL_LENGTH_IN_35MM_FILM, 0)
                val focal = exif.getAttributeDouble(ExifInterface.TAG_FOCAL_LENGTH, 0.0)
                when {
                    focal35 > 0 -> parts.add("$focal35 mm")
                    focal > 0.0 -> parts.add(String.format(Locale.ROOT, "%.1f mm", focal))
                }
                val fNum = exif.getAttributeDouble(ExifInterface.TAG_F_NUMBER, 0.0)
                if (fNum > 0.0) parts.add(String.format(Locale.ROOT, "f/%.1f", fNum))
                val exp = exif.getAttributeDouble(ExifInterface.TAG_EXPOSURE_TIME, 0.0)
                if (exp > 0.0) {
                    parts.add(
                        if (exp >= 1.0) String.format(Locale.ROOT, "%.1f s", exp)
                        else "1/${max(1, (1.0 / exp).roundToInt())} s"
                    )
                }
                val iso = exif.getAttributeInt(ExifInterface.TAG_PHOTOGRAPHIC_SENSITIVITY, 0)
                if (iso > 0) parts.add("ISO $iso")
                if (parts.isNotEmpty()) exposure = parts.joinToString(" · ")

                exif.latLong?.let { (lat, lon) ->
                    loc = String.format(Locale.ROOT, "%.5f, %.5f", lat, lon)
                }
            }
        }

        GalleryExif(
            fileName = item.primary.displayName,
            formatBadge = badge,
            capturedAtMs = item.dateAddedSeconds * 1000L,
            dimensions = dims,
            fileSize = sizeText,
            camera = camera,
            lens = lens,
            exposure = exposure,
            duration = null,
            location = loc,
        )
    }

    private fun queryPaired(sessionOnlyUris: Set<Uri>?): List<GalleryItemGroup> {
        val entries = ArrayList<GalleryRawEntry>()
        val allowed = sessionOnlyUris?.map { it.toString() }?.toSet()

        queryImages(photoPath, assumeRaw = false, allowed = allowed, out = entries)
        queryImages(rawPath, assumeRaw = true, allowed = allowed, out = entries)
        queryVideos(videoPath, allowed = allowed, out = entries)
        PrivatePhotos.entries(app).filterTo(entries) { allowed == null || it.id in allowed }

        return GalleryPairing.pair(entries, jpegSuffix = Edition.JPEG_SUFFIX)
    }

    private fun queryImages(
        relativePath: String,
        assumeRaw: Boolean,
        allowed: Set<String>?,
        out: MutableList<GalleryRawEntry>,
    ) {
        val collection = MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        val projection = arrayOf(
            MediaStore.Images.Media._ID,
            MediaStore.Images.Media.DISPLAY_NAME,
            MediaStore.Images.Media.DATE_ADDED,
            MediaStore.Images.Media.DATE_TAKEN,
        )
        val selection = "${MediaStore.MediaColumns.RELATIVE_PATH} = ? AND ${MediaStore.MediaColumns.IS_PENDING} = 0"
        val sort = "${MediaStore.Images.Media.DATE_ADDED} DESC"
        runCatching {
            app.contentResolver.query(collection, projection, selection, arrayOf(relativePath), sort)?.use { c ->
                val idCol = c.getColumnIndexOrThrow(MediaStore.Images.Media._ID)
                val nameCol = c.getColumnIndexOrThrow(MediaStore.Images.Media.DISPLAY_NAME)
                val addedCol = c.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_ADDED)
                val takenCol = c.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_TAKEN)
                while (c.moveToNext()) {
                    val id = c.getLong(idCol)
                    val uriStr = ContentUris.withAppendedId(collection, id).toString()
                    if (allowed != null && uriStr !in allowed) continue
                    val name = c.getString(nameCol) ?: continue
                    val ext = name.substringAfterLast('.', "").lowercase(Locale.ROOT)
                    val takenSec = c.getLong(takenCol) / 1000L
                    val addedSec = c.getLong(addedCol)
                    val ts = if (takenSec > 0L) takenSec else addedSec
                    val isRaw = assumeRaw || ext == "dng"
                    out.add(
                        GalleryRawEntry(
                            id = uriStr,
                            displayName = name,
                            dateAddedSeconds = ts,
                            isRaw = isRaw,
                            isVideo = false,
                            extension = ext.ifEmpty { if (isRaw) "dng" else "jpg" },
                        )
                    )
                }
            }
        }
    }

    private fun queryVideos(
        relativePath: String,
        allowed: Set<String>?,
        out: MutableList<GalleryRawEntry>,
    ) {
        val collection = MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        val projection = arrayOf(
            MediaStore.Video.Media._ID,
            MediaStore.Video.Media.DISPLAY_NAME,
            MediaStore.Video.Media.DATE_ADDED,
            MediaStore.Video.Media.DATE_TAKEN,
            MediaStore.Video.Media.DURATION,
        )
        val selection = "${MediaStore.MediaColumns.RELATIVE_PATH} = ? AND ${MediaStore.MediaColumns.IS_PENDING} = 0"
        val sort = "${MediaStore.Video.Media.DATE_ADDED} DESC"
        runCatching {
            app.contentResolver.query(collection, projection, selection, arrayOf(relativePath), sort)?.use { c ->
                val idCol = c.getColumnIndexOrThrow(MediaStore.Video.Media._ID)
                val nameCol = c.getColumnIndexOrThrow(MediaStore.Video.Media.DISPLAY_NAME)
                val addedCol = c.getColumnIndexOrThrow(MediaStore.Video.Media.DATE_ADDED)
                val takenCol = c.getColumnIndexOrThrow(MediaStore.Video.Media.DATE_TAKEN)
                val durCol = c.getColumnIndexOrThrow(MediaStore.Video.Media.DURATION)
                while (c.moveToNext()) {
                    val id = c.getLong(idCol)
                    val uriStr = ContentUris.withAppendedId(collection, id).toString()
                    if (allowed != null && uriStr !in allowed) continue
                    val name = c.getString(nameCol) ?: continue
                    val ext = name.substringAfterLast('.', "mp4").lowercase(Locale.ROOT)
                    val takenSec = c.getLong(takenCol) / 1000L
                    val addedSec = c.getLong(addedCol)
                    val ts = if (takenSec > 0L) takenSec else addedSec
                    val durMs = c.getLong(durCol)
                    out.add(
                        GalleryRawEntry(
                            id = uriStr,
                            displayName = name,
                            dateAddedSeconds = ts,
                            isRaw = false,
                            isVideo = true,
                            extension = ext,
                            durationSeconds = durMs / 1000.0,
                        )
                    )
                }
            }
        }
    }

    private fun loadThumbnailBitmap(uri: Uri, isVideo: Boolean, sizePx: Int): Bitmap? {
        runCatching {
            val made = app.contentResolver.loadThumbnail(uri, Size(sizePx, sizePx), null)
            return if (isVideo || app.contentResolver.getType(uri) !in DNG_TYPES) made else uprightDng(uri, made, sizePx)
        }
        if (isVideo) {
            val retriever = MediaMetadataRetriever()
            val frame = try {
                retriever.setDataSource(app, uri)
                retriever.getFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
            } catch (_: Throwable) {
                null
            } finally {
                runCatching { retriever.release() }
            }
            // The system's frame decoder timed out on 10-bit HEVC takes: decode the first frame ourselves.
            return frame ?: VideoFirstFrame.decode(app, uri, sizePx)
        }
        return decodeSampledBitmap(uri, sizePx)
    }

    /** [made] as the DNG says it has to be turned: the phone's own thumbnails of DNGs lie as the sensor does. */
    private fun uprightDng(uri: Uri, made: Bitmap, sizePx: Int): Bitmap {
        val orientation = orientationOf(uri)
        return when (GalleryPairing.dngTurn(orientation, made.width, made.height)) {
            DngTurn.NONE -> made
            DngTurn.TURN -> applyExifOrientation(made, orientation)
            DngTurn.UNKNOWN -> decodeSampledBitmap(uri, sizePx * 2) ?: made
        }
    }

    private fun orientationOf(uri: Uri): Int = app.contentResolver.openInputStream(uri)?.use {
        ExifInterface(it).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
    } ?: ExifInterface.ORIENTATION_NORMAL

    /** Android opens no TIFFs: ours are read here. */
    private fun decodeTiff(uri: Uri, maxLongSide: Int): Bitmap? = app.contentResolver.openFileDescriptor(uri, "r")?.use { pfd ->
        FileInputStream(pfd.fileDescriptor).channel.use { TiffPreview.read(it, maxLongSide) }
    }?.let { Bitmap.createBitmap(it.pixels, it.width, it.height, Bitmap.Config.ARGB_8888) }

    private fun decodeSampledBitmap(uri: Uri, maxLongSide: Int): Bitmap? = runCatching {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        app.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
        val w = bounds.outWidth
        val h = bounds.outHeight
        if (w <= 0 || h <= 0) return@runCatching decodeTiff(uri, maxLongSide)
        var sample = 1
        while (max(w / sample, h / sample) > maxLongSide) sample *= 2
        val opts = BitmapFactory.Options().apply { inSampleSize = sample }
        val raw = app.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, opts) } ?: return@runCatching null
        applyExifOrientation(raw, orientationOf(uri))
    }.getOrNull()

    private fun applyExifOrientation(src: Bitmap, orientation: Int): Bitmap {
        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> { matrix.postRotate(90f); matrix.postScale(-1f, 1f) }
            ExifInterface.ORIENTATION_TRANSVERSE -> { matrix.postRotate(270f); matrix.postScale(-1f, 1f) }
            else -> return src
        }
        val turned = Bitmap.createBitmap(src, 0, 0, src.width, src.height, matrix, true)
        if (turned != src) src.recycle()
        return turned
    }

    private fun formatFileSize(primary: Uri, raw: Uri?): String? {
        fun bytes(uri: Uri): Long? = runCatching {
            if (PrivatePhotos.isPrivate(uri)) return@runCatching java.io.File(uri.path.orEmpty()).length()
            app.contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use { c ->
                if (c.moveToFirst() && !c.isNull(0)) c.getLong(0) else null
            }
        }.getOrNull()
        val pBytes = bytes(primary) ?: return null
        val pText = Formatter.formatShortFileSize(app, pBytes)
        if (raw != null) {
            val rBytes = bytes(raw)
            if (rBytes != null && rBytes > 0) {
                return "$pText + ${Formatter.formatShortFileSize(app, rBytes)} RAW"
            }
        }
        return pText
    }

    companion object {
        const val RAWBOY_PRO_PACKAGE = "app.rawboy"
        private const val LAST_SHOT_TRIES = 8
        private val DNG_TYPES = setOf("image/x-adobe-dng", "image/dng")

        fun mimeTypeOf(item: GalleryItemGroup, preferRaw: Boolean = false): String {
            val entry = if (preferRaw && item.raw != null) item.raw else item.primary
            if (entry.isVideo) return "video/mp4"
            return when (entry.extension.lowercase(Locale.ROOT)) {
                "dng" -> "image/x-adobe-dng"
                "heic", "heif" -> "image/heic"
                "png" -> "image/png"
                "tif", "tiff" -> "image/tiff"
                else -> "image/jpeg"
            }
        }

        fun isRawBoyProInstalled(context: Context): Boolean = runCatching {
            context.packageManager.getLaunchIntentForPackage(RAWBOY_PRO_PACKAGE) != null
        }.getOrDefault(false)
    }
}
