package app.rawboy.export

import android.content.ContentResolver
import android.content.ContentValues
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.MediaStore
import java.io.File
import java.io.IOException
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap

/**
 * Where exports go and how they are named: Pictures/<folder>/<original>-<suffix>.<ext>
 * (<original>.<ext> with an empty suffix). [folder] may contain subfolders ("RawBoy Camera/RAW").
 *
 * A non-empty [tag] replaces the suffix and goes after a conflict counter, as written, with no hyphen:
 * "<original>[-001]<tag>.<ext>". RawBoy Camera's stacked RAW + JPEG names use it (".RAW-01.COVER"), so a counter
 * never splits the tag that galleries read.
 *
 * With a [privateDir] the file goes there instead of Pictures, under the same name: no other app sees it.
 */
data class OutputNaming(val folder: String = "RawBoy", val suffix: String = "rawboy", val tag: String = "", val privateDir: File? = null) {
    val relativePath: String get() = Environment.DIRECTORY_PICTURES + "/" + folder + "/"
}

/**
 * Creates output files in Pictures/<folder>/ named "<original>-<suffix>.<ext>",
 * falling back to "<original>-<suffix>-001.<ext>", "-002", ... on conflict.
 */
object MediaStoreOutput {
    private const val MAX_COUNTER = 999

    fun fileName(baseName: String, extension: String, counter: Int, naming: OutputNaming = OutputNaming()): String {
        if (naming.tag.isNotEmpty()) {
            val stem = if (counter == 0) baseName else String.format(Locale.ROOT, "%s-%03d", baseName, counter)
            return "$stem${naming.tag}.$extension"
        }
        val stem = if (naming.suffix.isEmpty()) baseName else "$baseName-${naming.suffix}"
        return if (counter == 0) "$stem.$extension" else String.format(Locale.ROOT, "%s-%03d.%s", stem, counter, extension)
    }

    /** Strips the extension and characters MediaStore won't accept. */
    fun baseNameOf(displayName: String): String {
        val stem = displayName.substringBeforeLast('.').ifBlank { displayName }
        return stem.replace(Regex("[/\\\\:*?\"<>|]"), "_").ifBlank { "image" }
    }

    /** Inserts a pending entry with a unique name. Returns its Uri and the final display name. */
    fun create(resolver: ContentResolver, baseName: String, format: ExportFormat, naming: OutputNaming): Pair<Uri, String> =
        create(resolver, baseName, format.extension, format.mimeType, naming)

    /** Like [create] for any image type (e.g. "dng", "image/x-adobe-dng"). */
    fun create(
        resolver: ContentResolver,
        baseName: String,
        extension: String,
        mimeType: String,
        naming: OutputNaming,
    ): Pair<Uri, String> {
        naming.privateDir?.let { return createIn(it, baseName, extension, naming) }
        val collection = MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        val visible = existingNames(resolver, collection, naming.relativePath)
        for (counter in 0..MAX_COUNTER) {
            val name = fileName(baseName, extension, counter, naming)
            if (name in visible) continue
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
                put(MediaStore.MediaColumns.RELATIVE_PATH, naming.relativePath)
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val uri = resolver.insert(collection, values) ?: throw IOException("Could not create $name")
            // Files we can't see (e.g. left by a previous install) make MediaStore
            // silently rename ours to "name (1).jpg". Detect that and use our own counter instead.
            if (displayName(resolver, uri) == name) return uri to name
            resolver.delete(uri, null, null)
        }
        throw IOException("Too many files named ${fileName(baseName, extension, 0, naming)}")
    }

    /** Files of a private folder that aren't finished yet, as MediaStore's pending entries. */
    private val writing = ConcurrentHashMap.newKeySet<String>()

    fun isBeingWritten(file: File): Boolean = file.path in writing

    private fun createIn(dir: File, baseName: String, extension: String, naming: OutputNaming): Pair<Uri, String> {
        if (!dir.isDirectory && !dir.mkdirs()) throw IOException("Cannot make $dir")
        for (counter in 0..MAX_COUNTER) {
            val file = File(dir, fileName(baseName, extension, counter, naming))
            // Taken before it exists, so that a gallery that looks in between doesn't show it.
            if (!writing.add(file.path)) continue
            if (file.createNewFile()) return Uri.fromFile(file) to file.name
            writing.remove(file.path)
        }
        throw IOException("Too many files named ${fileName(baseName, extension, 0, naming)}")
    }

    /** Deletes what [create] made; false when it is still there. */
    fun delete(resolver: ContentResolver, uri: Uri): Boolean {
        if (uri.scheme != "file") return resolver.delete(uri, null, null) > 0
        val file = File(uri.path ?: return false)
        writing.remove(file.path)
        return file.delete()
    }

    fun publish(resolver: ContentResolver, uri: Uri) {
        if (uri.scheme == "file") {
            uri.path?.let(writing::remove)
            return
        }
        resolver.update(uri, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null)
    }

    /**
     * Deletes this app's own entries that were left marked IS_PENDING: a save that was killed with the process, or
     * whose last step never ran, leaves a ".pending-<time>-<name>" file that no gallery shows but Storage cleanup counts.
     * MediaStore lists pending rows only to the app that made them, and [olderThanSeconds] keeps anything a save
     * could still be writing. Call once per process start, before the first capture. Returns how many were removed.
     */
    fun deleteStalePending(
        resolver: ContentResolver,
        collections: List<Uri> = listOf(
            MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY),
            MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY),
        ),
        olderThanSeconds: Long = STALE_PENDING_SECONDS,
        nowSeconds: Long = System.currentTimeMillis() / 1000,
    ): Int {
        var removed = 0
        for (collection in collections) {
            val ids = ArrayList<Long>()
            try {
                val args = Bundle().apply {
                    putString(
                        android.content.ContentResolver.QUERY_ARG_SQL_SELECTION,
                        "${MediaStore.MediaColumns.IS_PENDING} = 1 AND ${MediaStore.MediaColumns.DATE_ADDED} < ?",
                    )
                    putStringArray(
                        android.content.ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS,
                        arrayOf((nowSeconds - olderThanSeconds).toString()),
                    )
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        putInt(MediaStore.QUERY_ARG_MATCH_PENDING, MediaStore.MATCH_INCLUDE)
                    }
                }
                @Suppress("DEPRECATION")
                val uri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) collection else MediaStore.setIncludePending(collection)
                resolver.query(uri, arrayOf(MediaStore.MediaColumns._ID), args, null)?.use { c ->
                    while (c.moveToNext()) ids.add(c.getLong(0))
                }
            } catch (e: Exception) {
                android.util.Log.w("MediaStoreOutput", "stale pending query on $collection", e)
                continue
            }
            for (id in ids) {
                try {
                    removed += resolver.delete(android.content.ContentUris.withAppendedId(collection, id), null, null)
                } catch (e: Exception) {
                    android.util.Log.w("MediaStoreOutput", "stale pending delete $id", e)
                }
            }
        }
        if (removed > 0) android.util.Log.i("MediaStoreOutput", "removed $removed stale pending entries")
        return removed
    }

    /** A pending entry this much older than the process start can't belong to a save in flight. */
    const val STALE_PENDING_SECONDS = 3600L

    private fun existingNames(resolver: ContentResolver, collection: Uri, relativePath: String): Set<String> {
        val names = HashSet<String>()
        resolver.query(
            collection,
            arrayOf(MediaStore.MediaColumns.DISPLAY_NAME),
            "${MediaStore.MediaColumns.RELATIVE_PATH} = ?",
            arrayOf(relativePath),
            null,
        )?.use { c -> while (c.moveToNext()) c.getString(0)?.let(names::add) }
        return names
    }

    private fun displayName(resolver: ContentResolver, uri: Uri): String? =
        resolver.query(uri, arrayOf(MediaStore.MediaColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0) else null
        }
}
