package app.rawboy.camera.gallery

import android.content.Context
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import android.util.Log
import androidx.core.content.FileProvider
import app.rawboy.camera.CameraViewModel
import app.rawboy.camera.StackedNames
import app.rawboy.camera.edit.PhotoEditStore
import app.rawboy.export.MediaStoreOutput
import app.rawboy.export.OutputNaming
import java.io.File
import java.io.IOException
import java.io.OutputStream
import java.util.Calendar
import java.util.Locale

/**
 * Photos that are only in RawBoy (Settings › Saving › Only in RawBoy): files in the app's own folder that no other app and no
 * gallery sees. Their ids are `file:` addresses, which the resolver opens as it does MediaStore's. Uninstalling the app deletes
 * them; the phone's backup leaves them out. Counterpart of iOS "Only in RawBoy". IO thread, except [isPrivate] and [shared].
 */
internal object PrivatePhotos {
    private const val TAG = "RawBoyCamera"
    private const val DIR = "Photos"
    private val DATED = Regex("""IMG_(\d{4})(\d{2})(\d{2})_(\d{2})(\d{2})(\d{2})""")

    fun dir(context: Context): File = context.getExternalFilesDir(DIR) ?: File(context.filesDir, DIR).apply { mkdirs() }

    /** [naming] with the app's own folder in the place of Pictures while [on]. */
    fun naming(context: Context, naming: OutputNaming, on: Boolean): OutputNaming = if (on) naming.copy(privateDir = dir(context)) else naming

    fun isPrivate(uri: Uri): Boolean = uri.scheme == "file"

    fun isPrivate(item: GalleryItemGroup): Boolean = item.primary.id.startsWith("file:")

    /** The address another app can open. */
    fun shared(context: Context, uri: Uri): Uri =
        if (isPrivate(uri)) FileProvider.getUriForFile(context, "${context.packageName}.reports", File(requireNotNull(uri.path))) else uri

    private fun files(context: Context): List<File> = dir(context).listFiles()?.filter { it.isFile && !MediaStoreOutput.isBeingWritten(it) }.orEmpty()

    /** How many files there are, and their size in bytes. */
    fun space(context: Context): Pair<Int, Long> = files(context).let { all -> all.size to all.sumOf { it.length() } }

    fun entries(context: Context): List<GalleryRawEntry> = files(context).map { f ->
        val ext = f.extension.lowercase(Locale.ROOT)
        GalleryRawEntry(
            id = Uri.fromFile(f).toString(), displayName = f.name, dateAddedSeconds = takenAt(f.name) ?: (f.lastModified() / 1000),
            isRaw = ext == "dng", isVideo = false, extension = ext,
        )
    }

    /** When a shot was taken, by its name, in seconds: a copy or a later rewrite doesn't change it. */
    fun takenAt(name: String): Long? {
        val v = DATED.find(name)?.groupValues?.drop(1)?.map { it.toInt() } ?: return null
        return Calendar.getInstance().apply {
            clear()
            set(v[0], v[1] - 1, v[2], v[3], v[4], v[5])
        }.timeInMillis / 1000
    }

    /**
     * Runs [block] while nothing else rewrites, copies or moves the private files. A DNG is compressed in place, also hours after its
     * shot ([app.rawboy.camera.DngCompressJob]): a copy made meanwhile would be cut short.
     */
    fun <T> alone(block: () -> T): T = synchronized(filesLock, block)

    private val filesLock = Any()

    /** Copies all of [from] to [out] and returns its size; throws when the file is empty or changed while it was read. */
    fun copyWhole(from: File, out: OutputStream): Long {
        val size = from.length()
        val time = from.lastModified()
        if (size == 0L) throw IOException("${from.name} is empty")
        val copied = from.inputStream().use { it.copyTo(out, 1 shl 20) }
        if (copied != size || from.length() != size || from.lastModified() != time) throw IOException("${from.name} changed while it was copied")
        return copied
    }

    fun delete(uri: Uri): Boolean = File(uri.path ?: return false).delete()

    /** A copy in the phone's gallery, named and placed as if it had been saved there; its address and name. Throws unless it is whole. */
    fun copyToPhotos(context: Context, entry: GalleryRawEntry): Pair<Uri, String> = alone {
        val resolver = context.contentResolver
        val stacked = StackedNames.stemOf(entry.displayName) != null
        val naming = if (entry.isRaw && !stacked) CameraViewModel.RAW_NAMING else CameraViewModel.JPEG_NAMING.copy(suffix = "")
        val mime = when (entry.extension) {
            "dng" -> "image/x-adobe-dng"
            "heic" -> "image/heic"
            "png" -> "image/png"
            "tif", "tiff" -> "image/tiff"
            else -> "image/jpeg"
        }
        val (to, name) = MediaStoreOutput.create(resolver, MediaStoreOutput.baseNameOf(entry.displayName), entry.extension, mime, naming)
        try {
            val pfd = resolver.openFileDescriptor(to, "w") ?: throw IOException("Cannot write $name")
            val size = ParcelFileDescriptor.AutoCloseOutputStream(pfd).use { o ->
                // On the disk before the original may go.
                copyWhole(File(requireNotNull(Uri.parse(entry.id).path)), o).also { o.fd.sync() }
            }
            val written = resolver.openFileDescriptor(to, "r")?.use { it.statSize }
            if (written != size) throw IOException("$name has $written of $size bytes")
            keepTime(context, to, entry)
            MediaStoreOutput.publish(resolver, to)
            to to name
        } catch (t: Throwable) {
            runCatching { resolver.delete(to, null, null) }
            throw t
        }
    }

    /**
     * Gives the copy at [to] the shot's own time. A DNG names no time zone, and Android guesses it from when the file was written: a photo
     * moved an hour later would count as taken an hour late. Best effort: a phone that refuses it still has the photo.
     */
    private fun keepTime(context: Context, to: Uri, entry: GalleryRawEntry) {
        val at = takenAt(entry.displayName) ?: entry.dateAddedSeconds
        @Suppress("DEPRECATION")
        val column = MediaStore.MediaColumns.DATA
        val done = runCatching {
            val path = context.contentResolver.query(to, arrayOf(column), null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null }
            path != null && File(path).setLastModified(at * 1000)
        }.getOrDefault(false)
        if (!done) Log.w(TAG, "could not keep the time of ${entry.displayName}")
    }

    /**
     * Moves [items] to the phone's gallery with their edits. A file is deleted here only when its copy is complete, and a pair only
     * when both are. Returns how many photos were moved.
     */
    fun moveToPhotos(context: Context, items: List<GalleryItemGroup>): Int {
        val edits = PhotoEditStore.get(context)
        var moved = 0
        for (item in items.filter(::isPrivate)) if (alone { move(context, item, edits) }) moved++
        return moved
    }

    /** One photo, copied and then deleted here with nothing rewriting it in between; false when it stays. */
    private fun move(context: Context, item: GalleryItemGroup, edits: PhotoEditStore): Boolean {
        val parts = listOfNotNull(item.primary, item.raw?.takeIf { it.id != item.primary.id })
        val made = ArrayList<Pair<GalleryRawEntry, Pair<Uri, String>>>()
        try {
            for (part in parts) made += part to copyToPhotos(context, part)
        } catch (t: Throwable) {
            Log.w(TAG, "could not move ${item.primary.displayName} to Photos", t)
            for ((_, copy) in made) runCatching { context.contentResolver.delete(copy.first, null, null) }
            return false
        }
        for ((part, copy) in made) {
            edits.rename(PhotoEditStore.key(part.displayName), PhotoEditStore.key(copy.second))
            delete(Uri.parse(part.id))
        }
        return true
    }
}
