package app.rawboy.video.capture

import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.system.Os
import android.util.Log
import app.rawboy.video.raw.RawVideoNative
import org.json.JSONObject
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** Where a take lives on the external drive: its folder and files as Storage Access Framework documents. */
data class SsdTake(
    val dirUri: Uri,
    val rbrawUri: Uri,
    val wavUri: Uri?,
    val motionUri: Uri?,
    val jsonUri: Uri?,
)

/**
 * Takes on an external USB-C drive (SSD), reached through the Storage Access Framework.
 *
 * Android gives apps no file path to a USB drive, only documents under a folder the user picked
 * ([Intent.ACTION_OPEN_DOCUMENT_TREE], kept with a persistable permission). The system's provider hands out real
 * file descriptors on the drive's own file system, so the native writer streams to them exactly as it does to
 * `/data`. A take is the same folder as on the phone (`VID_…/take.rbraw`, `take.wav`, `take.json`, `take.motion`),
 * so a computer can open it straight from the drive (RawBoy Video on the web, `tools/rbraw/unpack_cdng.py`).
 */
class SsdStore(private val context: Context) {
    private val prefs = context.getSharedPreferences("video_ssd", Context.MODE_PRIVATE)
    private val resolver: ContentResolver get() = context.contentResolver

    /** Drive state for the UI: whether the chosen folder is reachable, its name and free space. */
    data class Status(val connected: Boolean, val label: String, val freeBytes: Long)

    /** A take being recorded: its folder on the drive, the `.rbraw` descriptor for the native writer. */
    class Recording(
        val name: String,
        val dirUri: Uri,
        val rbrawUri: Uri,
        /** Detached read-write descriptor for [RawVideoNative.writerOpenFd] (the writer owns it). */
        val rbrawFd: Int,
        /** A second descriptor on the same file, kept here for free-space and file-system queries. */
        private val probe: ParcelFileDescriptor,
    ) {
        val fileSystemType: Long = runCatching { RawVideoNative.fileSystemType(probe.fd) }.getOrDefault(0L)

        fun freeBytes(): Long = runCatching {
            val st = Os.fstatvfs(probe.fileDescriptor)
            st.f_bavail * st.f_frsize
        }.getOrDefault(-1L)

        fun close() {
            runCatching { probe.close() }
        }
    }

    /** The folder picked on the drive, or null. */
    val treeUri: Uri?
        get() = prefs.getString(KEY_TREE, null)?.let(Uri::parse)

    /** Record new takes to the drive (true) or to the phone. Kept across launches. */
    var recordToSsd: Boolean
        get() = prefs.getBoolean(KEY_RECORD_TO_SSD, false) && treeUri != null
        set(value) = prefs.edit().putBoolean(KEY_RECORD_TO_SSD, value).apply()

    /** If the drive isn't there when a take starts: record to the phone (true) or don't record (false). */
    var fallbackToPhone: Boolean
        get() = prefs.getBoolean(KEY_FALLBACK, true)
        set(value) = prefs.edit().putBoolean(KEY_FALLBACK, value).apply()

    /** Last drive speed test of the chosen folder's drive (MiB/s), or null. */
    var measuredMBps: Double?
        get() = prefs.getFloat(KEY_MBPS, -1f).takeIf { it > 0f }?.toDouble()
        set(value) = prefs.edit().putFloat(KEY_MBPS, (value ?: -1.0).toFloat()).apply()

    /** Keeps the folder the user picked (read and write, across reboots) and forgets the previous one. */
    fun choose(tree: Uri) {
        val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        resolver.takePersistableUriPermission(tree, flags)
        val old = treeUri
        if (old != null && old != tree) {
            runCatching { resolver.releasePersistableUriPermission(old, flags) }
        }
        prefs.edit().putString(KEY_TREE, tree.toString()).putBoolean(KEY_RECORD_TO_SSD, true).remove(KEY_MBPS).apply()
    }

    private fun rootDocId(tree: Uri): String = DocumentsContract.getTreeDocumentId(tree)

    /** Whether the folder is reachable now, its drive's name and free space (blocking: call off the main thread). */
    fun status(): Status? {
        val tree = treeUri ?: return null
        val docId = rootDocId(tree)
        val connected = runCatching {
            resolver.query(
                DocumentsContract.buildDocumentUriUsingTree(tree, docId),
                arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID),
                null, null, null,
            )?.use { it.moveToFirst() } ?: false
        }.getOrDefault(false)
        // Unplugged, only the id is left, so remember the drive's own name from the last time it was seen.
        var label = prefs.getString(KEY_LABEL, null)?.takeIf { prefs.getString(KEY_LABEL_TREE, null) == tree.toString() }
            ?: SsdRules.labelFromDocId(docId)
        var free = -1L
        // The external storage provider names its roots after the volume ("1234-ABCD:folder" lives on root "1234-ABCD").
        runCatching {
            resolver.query(
                DocumentsContract.buildRootsUri(tree.authority ?: return@runCatching),
                arrayOf(
                    DocumentsContract.Root.COLUMN_ROOT_ID,
                    DocumentsContract.Root.COLUMN_TITLE,
                    DocumentsContract.Root.COLUMN_AVAILABLE_BYTES,
                ),
                null, null, null,
            )?.use { c ->
                val rootId = docId.substringBefore(':')
                while (c.moveToNext()) {
                    if (c.getString(0) == rootId) {
                        val title = c.getString(1).orEmpty()
                        val folder = docId.substringAfter(':', "")
                        label = if (folder.isEmpty()) title else "$title/$folder"
                        if (!c.isNull(2)) free = c.getLong(2)
                        if (connected) prefs.edit().putString(KEY_LABEL, label).putString(KEY_LABEL_TREE, tree.toString()).apply()
                    }
                }
            }
        }
        // USB drives often leave the root's available-bytes column empty (or the root id doesn't match): ask the file
        // system itself through a descriptor on any file of the drive.
        if (free < 0 && connected) free = probeFreeBytes(tree)
        return Status(connected = connected, label = label, freeBytes = free)
    }

    /** Free bytes from `fstatvfs` on a file of the drive: an existing one, else a small temporary one. -1 if unknown. */
    private fun probeFreeBytes(tree: Uri): Long {
        fun freeOf(doc: Uri, mode: String): Long = runCatching {
            resolver.openFileDescriptor(doc, mode)?.use {
                val st = Os.fstatvfs(it.fileDescriptor)
                st.f_bavail * st.f_frsize
            } ?: -1L
        }.getOrDefault(-1L)

        val rootDoc = rootDocId(tree)
        val existing = runCatching { children(tree, rootDoc) }.getOrDefault(emptyList())
            .firstOrNull { it.mime != DocumentsContract.Document.MIME_TYPE_DIR }
        if (existing != null) {
            val v = freeOf(DocumentsContract.buildDocumentUriUsingTree(tree, existing.docId), "r")
            if (v >= 0) return v
        }
        val root = DocumentsContract.buildDocumentUriUsingTree(tree, rootDoc)
        val probe = createDocument(root, MIME_BINARY, PROBE_NAME) ?: return -1L
        return try {
            freeOf(probe, "rw")
        } finally {
            deleteQuietly(probe)
        }
    }

    private fun createDocument(parent: Uri, mime: String, name: String): Uri? = runCatching {
        DocumentsContract.createDocument(resolver, parent, mime, name)
    }.onFailure { Log.w(TAG, "createDocument $name failed", it) }.getOrNull()

    private data class Child(val docId: String, val name: String, val mime: String, val size: Long, val modified: Long)

    private fun children(tree: Uri, parentDocId: String): List<Child> {
        val out = ArrayList<Child>()
        resolver.query(
            DocumentsContract.buildChildDocumentsUriUsingTree(tree, parentDocId),
            arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE,
                DocumentsContract.Document.COLUMN_SIZE,
                DocumentsContract.Document.COLUMN_LAST_MODIFIED,
            ),
            null, null, null,
        )?.use { c ->
            while (c.moveToNext()) {
                out += Child(
                    docId = c.getString(0),
                    name = c.getString(1).orEmpty(),
                    mime = c.getString(2).orEmpty(),
                    size = if (c.isNull(3)) 0L else c.getLong(3),
                    modified = if (c.isNull(4)) 0L else c.getLong(4),
                )
            }
        }
        return out
    }

    /**
     * Makes `VID_<stamp>/take.rbraw` in the chosen folder and opens it for the native writer. Null (with the reason
     * in [onError]) when the drive is gone or refuses.
     */
    fun startTake(onError: (String) -> Unit): Recording? {
        val tree = treeUri ?: return null.also { onError("Choose a folder on the SSD first") }
        val rootDoc = rootDocId(tree)
        val rootUri = DocumentsContract.buildDocumentUriUsingTree(tree, rootDoc)
        val taken = runCatching { children(tree, rootDoc).map { it.name }.toSet() }.getOrElse {
            onError("SSD not found: is it plugged in?")
            return null
        }
        val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
        val name = SsdRules.uniqueName("VID_$stamp", taken)
        val dir = createDocument(rootUri, DocumentsContract.Document.MIME_TYPE_DIR, name)
            ?: return null.also { onError("Can't create a folder on the SSD") }
        val rbraw = createDocument(dir, MIME_BINARY, RBRAW_NAME)
        if (rbraw == null) {
            deleteQuietly(dir)
            onError("Can't create a file on the SSD")
            return null
        }
        return try {
            val main = resolver.openFileDescriptor(rbraw, "rw") ?: error("no descriptor")
            val probe = main.dup()
            Recording(name, dir, rbraw, main.detachFd(), probe)
        } catch (t: Throwable) {
            Log.w(TAG, "open $rbraw failed", t)
            deleteQuietly(dir)
            onError("Can't write to the SSD: ${t.message}")
            null
        }
    }

    /** Copies a finished side file (WAV, manifest, motion data) from the phone into the take's folder on the drive. */
    fun copyInto(dirUri: Uri, file: File, name: String, mime: String): Boolean {
        if (!file.exists()) return false
        val doc = createDocument(dirUri, mime, name) ?: return false
        return runCatching {
            resolver.openOutputStream(doc, "w")!!.use { out ->
                FileInputStream(file).use { it.copyTo(out, COPY_BUFFER) }
            }
            true
        }.onFailure { Log.w(TAG, "copy $name failed", it); deleteQuietly(doc) }.getOrDefault(false)
    }

    /** Takes in the chosen folder (blocking). Empty when the drive is not connected. */
    fun listTakes(): List<TakeSummary> {
        val tree = treeUri ?: return emptyList()
        val rootDoc = rootDocId(tree)
        val dirs = runCatching { children(tree, rootDoc) }.getOrElse { return emptyList() }
            .filter { it.mime == DocumentsContract.Document.MIME_TYPE_DIR }
        return dirs.mapNotNull { dir ->
            runCatching { readTake(tree, dir) }.onFailure { Log.w(TAG, "skip ${dir.name}", it) }.getOrNull()
        }.sortedByDescending { it.createdMs }
    }

    private fun readTake(tree: Uri, dir: Child): TakeSummary? {
        val files = children(tree, dir.docId).associateBy { it.name }
        val rbraw = files[RBRAW_NAME]?.takeIf { it.size >= 4096 } ?: return null
        val wav = files[WAV_NAME]?.takeIf { it.size > 44 }
        val doc = { c: Child -> DocumentsContract.buildDocumentUriUsingTree(tree, c.docId) }
        val ssd = SsdTake(
            dirUri = doc(dir),
            rbrawUri = doc(rbraw),
            wavUri = wav?.let(doc),
            motionUri = files[MOTION_NAME]?.let(doc),
            jsonUri = files[JSON_NAME]?.let(doc),
        )
        val placeholder = File(SSD_PLACEHOLDER_ROOT, dir.name)
        val total = rbraw.size + (wav?.size ?: 0L)
        val j = ssd.jsonUri?.let { uri ->
            runCatching { resolver.openInputStream(uri)?.use { JSONObject(it.bufferedReader().readText()) } }.getOrNull()
        }
        return TakeSummary(
            id = j?.optString("id", dir.name) ?: dir.name,
            dir = placeholder,
            rbrawFile = File(placeholder, RBRAW_NAME),
            wavFile = null,
            createdMs = j?.optLong("createdMs", rbraw.modified) ?: rbraw.modified,
            lensLabel = j?.optString("lensLabel", "?") ?: "?",
            width = j?.optInt("width", 0) ?: 0,
            height = j?.optInt("height", 0) ?: 0,
            frameCount = j?.optInt("frameCount", 0) ?: 0,
            droppedFrames = j?.optInt("droppedFrames", 0) ?: 0,
            targetFps = j?.optInt("targetFps", 24) ?: 24,
            actualFps = j?.optDouble("actualFps", 24.0) ?: 24.0,
            durationSec = j?.optDouble("durationSec", 0.0) ?: 0.0,
            totalBytes = total,
            audioOffsetUs = j?.optLong("audioOffsetUs", 0L) ?: 0L,
            hasAudio = wav != null,
            avgWriteMBps = j?.optDouble("avgWriteMBps", 0.0) ?: 0.0,
            audioSource = j?.optString("audioSource", "") ?: "RECOVERED",
            ssd = ssd,
            maxTemperatureC = j?.optDouble("maxTemperatureC", Double.NaN)?.toFloat() ?: Float.NaN,
        )
    }

    /** Detached read-only descriptor on the take's `.rbraw` for [RawVideoNative.readerOpenFd], or -1. */
    fun openReaderFd(take: SsdTake): Int = runCatching {
        resolver.openFileDescriptor(take.rbrawUri, "r")!!.detachFd()
    }.getOrDefault(-1)

    /** Size of a drive document in bytes, or -1. */
    fun sizeOf(uri: Uri): Long = runCatching { resolver.openFileDescriptor(uri, "r")!!.use { it.statSize } }.getOrDefault(-1L)

    /** Read-only stream on a drive document starting at [offset] (resumable downloads over Wi-Fi). */
    fun openAt(uri: Uri, offset: Long): InputStream {
        val pfd = resolver.openFileDescriptor(uri, "r") ?: throw java.io.FileNotFoundException(uri.toString())
        val stream = ParcelFileDescriptor.AutoCloseInputStream(pfd)
        if (offset > 0) {
            try {
                stream.channel.position(offset)
            } catch (t: Throwable) {
                runCatching { stream.close() }
                throw t
            }
        }
        return stream
    }

    fun openWav(take: SsdTake): InputStream? = take.wavUri?.let { runCatching { resolver.openInputStream(it) }.getOrNull() }

    /**
     * Copies a take from the drive into [destDir] on the phone (MP4/DNG export, sharing and stabilization work on
     * phone takes). [onProgress] gets bytes copied so far. Leaves nothing behind on failure.
     */
    fun copyToPhone(take: SsdTake, destDir: File, onProgress: (Long) -> Unit): Boolean {
        destDir.mkdirs()
        var copied = 0L
        val parts = listOfNotNull(
            take.rbrawUri to RBRAW_NAME,
            take.wavUri?.let { it to WAV_NAME },
            take.jsonUri?.let { it to JSON_NAME },
            take.motionUri?.let { it to MOTION_NAME },
        )
        return runCatching {
            for ((uri, name) in parts) {
                resolver.openInputStream(uri)!!.use { input ->
                    FileOutputStream(File(destDir, name)).use { out ->
                        val buf = ByteArray(COPY_BUFFER)
                        while (true) {
                            val n = input.read(buf)
                            if (n < 0) break
                            out.write(buf, 0, n)
                            copied += n
                            onProgress(copied)
                        }
                    }
                }
            }
            true
        }.onFailure {
            Log.w(TAG, "copy to phone failed", it)
            destDir.deleteRecursively()
        }.getOrDefault(false)
    }

    fun delete(take: SsdTake): Boolean = deleteQuietly(take.dirUri)

    fun deleteQuietly(doc: Uri): Boolean = runCatching { DocumentsContract.deleteDocument(resolver, doc) }.getOrDefault(false)

    /** Drive speed test result: MiB/s (≤ 0 on failure) and the file system it wrote to. */
    data class Benchmark(val mbps: Double, val fileSystemType: Long, val error: String?)

    /**
     * Writes [SsdRules.BENCHMARK_MB] MiB to a temporary file on the drive, then deletes it (blocking). [onProgress]
     * gets the MiB written so far and the live rate (MiB/s over the last second) after every 32 MiB, flushed to the
     * drive each time so the rate is the drive's, not the phone's write cache.
     */
    fun benchmark(onProgress: (writtenMb: Int, liveMBps: Double?) -> Unit = { _, _ -> }): Benchmark {
        val tree = treeUri ?: return Benchmark(-1.0, 0L, "No SSD folder chosen")
        val root = DocumentsContract.buildDocumentUriUsingTree(tree, rootDocId(tree))
        val doc = createDocument(root, MIME_BINARY, BENCH_NAME) ?: return Benchmark(-1.0, 0L, "SSD not found")
        return try {
            val pfd = resolver.openFileDescriptor(doc, "rw") ?: return Benchmark(-1.0, 0L, "Can't open a file on the SSD")
            run {
                val type = runCatching { RawVideoNative.fileSystemType(pfd.fd) }.getOrDefault(0L)
                val chunk = ByteArray(BENCH_CHUNK).also { buf ->
                    // Pseudo-random, so a controller can't compress it away.
                    var x = 0x12345678
                    for (i in buf.indices step 4) {
                        x = x xor (x shl 13); x = x xor (x ushr 17); x = x xor (x shl 5)
                        for (k in 0 until 4) buf[i + k] = (x ushr (8 * k)).toByte()
                    }
                }
                val meter = SpeedMeter()
                val totalBytes = SsdRules.BENCHMARK_MB.toLong() * 1024L * 1024L
                var written = 0L
                val t0 = System.nanoTime()
                meter.add(t0, 0L)
                ParcelFileDescriptor.AutoCloseOutputStream(pfd).use { out ->
                    while (written < totalBytes) {
                        val n = minOf(chunk.size.toLong(), totalBytes - written).toInt()
                        out.write(chunk, 0, n)
                        written += n
                        if (written % BENCH_REPORT_BYTES == 0L || written >= totalBytes) {
                            pfd.fileDescriptor.sync()
                            meter.add(System.nanoTime(), written)
                            onProgress((written / (1024L * 1024L)).toInt(), meter.recentMBps())
                        }
                    }
                    pfd.fileDescriptor.sync()
                }
                val secs = (System.nanoTime() - t0) / 1e9
                val mbps = if (secs > 0) SsdRules.BENCHMARK_MB / secs else 0.0
                if (mbps > 0) measuredMBps = mbps
                Benchmark(mbps, type, if (mbps > 0) null else "Write failed (drive full or unplugged?)")
            }
        } catch (t: Throwable) {
            Benchmark(-1.0, 0L, t.message ?: "Write failed (drive full or unplugged?)")
        } finally {
            deleteQuietly(doc)
        }
    }

    companion object {
        private const val TAG = "RawBoyVideoSsd"
        private const val KEY_TREE = "tree"
        private const val KEY_RECORD_TO_SSD = "recordToSsd"
        private const val KEY_FALLBACK = "fallbackToPhone"
        private const val KEY_LABEL = "label"
        private const val KEY_LABEL_TREE = "labelTree"
        private const val KEY_MBPS = "measuredMBps"
        private const val BENCH_CHUNK = 4 shl 20
        private const val BENCH_REPORT_BYTES = 32L shl 20
        private const val COPY_BUFFER = 1 shl 20
        const val MIME_BINARY = "application/octet-stream"
        const val RBRAW_NAME = "take.rbraw"
        const val WAV_NAME = "take.wav"
        const val JSON_NAME = "take.json"
        const val MOTION_NAME = "take.motion"
        private const val BENCH_NAME = ".rawboy-speed-test.tmp"
        private const val PROBE_NAME = ".rawboy-space-probe.tmp"

        /** Root of the placeholder files of takes on the drive (never opened: [TakeSummary.ssd] says where they are). */
        const val SSD_PLACEHOLDER_ROOT = "/rawboy-ssd"
    }
}
