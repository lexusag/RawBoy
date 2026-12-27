package app.rawboy.camera

import android.content.Context
import android.util.Log
import app.rawboy.export.MediaStoreOutput
import app.rawboy.export.OutputNaming
import java.io.File
import java.io.IOException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import app.rawboy.camera.gallery.PrivatePhotos

/**
 * Shots that must not be lost although their develop failed: with RAW off the raw lives only in a temporary file,
 * which used to be deleted with the error. Such a raw (or a lens without RAW's phone JPEG) is moved into
 * `files/unsaved/` and saved to the gallery as it is (DNG in Pictures/<folder>/RAW, JPEG in Pictures/<folder>).
 * A file the gallery refuses (storage full, MediaStore error) stays there: [count] drives the viewfinder's
 * "N unsaved · Retry", and [saveAll] runs again on every start and return to the camera. Temporary raws a killed
 * process left in the cache folder are taken in once per process ([adoptLeftovers]), before the first capture.
 * Port of iOS's PhotoSaver/UnsavedStore rescue path.
 */
internal object UnsavedShots {
    private const val TAG = "RawBoyCamera"
    private const val DIR = "unsaved"
    private const val DNG_MIME = "image/x-adobe-dng"
    private const val JPEG_MIME = "image/jpeg"

    /** The phone's JPEG of a lens without RAW, undeveloped: beside the developed photos, under its own name. */
    private val JPEG_NAMING = OutputNaming(folder = Edition.FOLDER, suffix = "")

    /** CameraViewModel.capture's temporary files: `IMG_yyyyMMdd_HHmmss-<shot id>.dng|jpg` in the cache folder. */
    private val TEMPORARY = Regex("""^(IMG_\d{8}_\d{6})-\d+\.(dng|jpg)$""")

    private val _count = MutableStateFlow(0)

    /** Files waiting in `files/unsaved/` for the gallery. */
    val count = _count.asStateFlow()

    private val lock = Mutex()

    private fun dir(app: Context) = File(app.filesDir, DIR)

    /** The gallery name a temporary capture file stands for (`IMG_…-7.dng` → `IMG_….dng`), or null for other files. */
    fun leftoverName(fileName: String): String? =
        TEMPORARY.matchEntire(fileName)?.let { "${it.groupValues[1]}.${it.groupValues[2]}" }

    /** [name], or `<stem>-2.<ext>`, `-3`… if [taken] says it is in use. */
    fun uniqueName(name: String, taken: (String) -> Boolean): String {
        if (!taken(name)) return name
        val stem = name.substringBeforeLast('.')
        val ext = name.substringAfterLast('.', "")
        var n = 2
        while (true) {
            val candidate = if (ext.isEmpty()) "$stem-$n" else "$stem-$n.$ext"
            if (!taken(candidate)) return candidate
            n++
        }
    }

    /**
     * Moves [file] (a shot's temporary raw or JPEG) into the unsaved folder as [name]. Returns the kept file, or null
     * if it is gone or couldn't be moved. IO thread.
     */
    private fun keepFile(app: Context, file: File, name: String): File? {
        if (!file.isFile || file.length() == 0L) return null
        val d = dir(app).apply { mkdirs() }
        val target = File(d, uniqueName(name) { File(d, it).exists() })
        if (file.renameTo(target)) return target
        return try {
            file.copyTo(target)
            file.delete()
            target
        } catch (e: IOException) {
            Log.w(TAG, "could not keep ${file.name}", e)
            target.delete()
            null
        }
    }

    /**
     * Rescues a shot whose develop failed: keeps [temporary] as [name] and saves it to the gallery at once.
     * Returns true when it reached the gallery, false when it waits for Retry, null when there was nothing to keep.
     */
    suspend fun rescue(app: Context, temporary: File, name: String): Boolean? = lock.withLock {
        val kept = keepFile(app, temporary, name) ?: return@withLock null
        val saved = save(app, kept)
        refreshCount(app)
        saved
    }

    /**
     * Takes in the temporary raws a killed process left behind (the queue lived in memory). Only while nothing is being
     * captured or developed in this process, so a shot in flight is never taken. Returns how many were taken. IO thread.
     */
    suspend fun adoptLeftovers(app: Context, idle: () -> Boolean): Int = lock.withLock {
        if (!idle()) return@withLock 0
        // Files this process writes are newer than its start: never take a capture that is still being written.
        val processStart = System.currentTimeMillis() -
            (android.os.SystemClock.elapsedRealtime() - android.os.Process.getStartElapsedRealtime())
        var n = 0
        app.cacheDir.listFiles()?.forEach { f ->
            val name = leftoverName(f.name) ?: return@forEach
            if (f.lastModified() >= processStart) return@forEach
            if (keepFile(app, f, name) != null) n++ else if (f.length() == 0L) f.delete()
        }
        if (n > 0) Log.i(TAG, "took in $n unsaved shots left by an earlier process")
        refreshCount(app)
        n
    }

    /** Saves every waiting file to the gallery. Returns how many were saved. IO thread. */
    suspend fun saveAll(app: Context): Int = lock.withLock {
        var saved = 0
        dir(app).listFiles()?.sortedBy { it.name }?.forEach { if (save(app, it)) saved++ }
        refreshCount(app)
        saved
    }

    /** Re-counts the folder (on start, so the chip shows files left from before). IO thread. */
    suspend fun refresh(app: Context) = lock.withLock { refreshCount(app) }

    private fun refreshCount(app: Context) {
        _count.value = dir(app).listFiles()?.count { it.isFile } ?: 0
    }

    /** Copies [file] into MediaStore and deletes it when the copy is complete. */
    private fun save(app: Context, file: File): Boolean {
        val jpeg = file.extension.equals("jpg", ignoreCase = true)
        val resolver = app.contentResolver
        var uri: android.net.Uri? = null
        return try {
            val (u, shown) = MediaStoreOutput.create(
                resolver,
                MediaStoreOutput.baseNameOf(file.name),
                if (jpeg) "jpg" else "dng",
                if (jpeg) JPEG_MIME else DNG_MIME,
                // Where new photos go now; the setting of the shot itself is gone with its process.
                PrivatePhotos.naming(app, if (jpeg) JPEG_NAMING else CameraViewModel.RAW_NAMING, CameraSettingsStore.onlyInApp(app)),
            )
            uri = u
            val out = resolver.openOutputStream(u, "w") ?: throw IOException("Cannot write $shown")
            out.use { o -> file.inputStream().use { it.copyTo(o, 1 shl 20) } }
            MediaStoreOutput.publish(resolver, u)
            file.delete()
            Log.i(TAG, "saved unsaved ${file.name} as $shown")
            true
        } catch (e: Throwable) {
            Log.w(TAG, "could not save unsaved ${file.name}", e)
            uri?.let { runCatching { MediaStoreOutput.delete(resolver, it) } }
            false
        }
    }
}
