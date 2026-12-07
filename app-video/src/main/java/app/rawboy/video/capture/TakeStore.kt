package app.rawboy.video.capture

import android.content.Context
import android.os.StatFs
import org.json.JSONObject
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** Summary of a recorded take stored under direct `/data` (`filesDir/takes/<id>/`) or legacy external takes. */
data class TakeSummary(
    val id: String,
    val dir: File,
    val rbrawFile: File,
    val wavFile: File?,
    val createdMs: Long,
    val lensLabel: String,
    val width: Int,
    val height: Int,
    val frameCount: Int,
    val droppedFrames: Int,
    val targetFps: Int,
    val actualFps: Double,
    val durationSec: Double,
    val totalBytes: Long,
    val audioOffsetUs: Long,
    val hasAudio: Boolean,
    val avgWriteMBps: Double,
    val audioSource: String,
    /** Set for a take on the external drive: [dir], [rbrawFile] and [wavFile] are then placeholders, never opened. */
    val ssd: SsdTake? = null,
    /** Highest phone (battery) temperature during the take, °C; NaN when not measured. */
    val maxTemperatureC: Float = Float.NaN,
) {
    val onSsd: Boolean get() = ssd != null

    /** Unique among phone and drive takes (a take copied to the phone keeps its id). */
    val key: String get() = if (ssd != null) "ssd:$id" else id
}

/**
 * Manages take folders, `take.json` metadata manifests, and free-space queries.
 *
 * Writes new takes into [takesRoot] (`context.filesDir/takes`, direct F2FS/ext4 on `/data`) instead of
 * `getExternalFilesDir()` (`/sdcard/Android/data/...`), which routes through Android's userspace FUSE
 * daemon and caps sequential writes on Pixel 9 Pro at ~125 MB/s. Existing takes on external storage are
 * still discovered and playable via [listTakes].
 */
class TakeStore(private val context: Context) {
    /** Direct `/data` takes root (bypasses Android FUSE for full UFS 3.1 sequential write speed). */
    val takesRoot: File
        get() = File(context.filesDir, "takes").apply { mkdirs() }

    /** Legacy external (FUSE) takes root — scanned for earlier takes and used for A/B speed benchmarking. */
    val externalTakesRoot: File?
        get() = context.getExternalFilesDir("takes")?.apply { mkdirs() }

    /**
     * Side files (WAV, manifest, motion data) of a take being recorded to the external drive. Written here at
     * full speed, then copied next to the `.rbraw` on the drive when the take stops; never listed as takes.
     */
    val ssdStagingRoot: File
        get() = File(context.filesDir, "ssd-staging").apply { mkdirs() }

    fun createTakeDir(root: File = takesRoot, name: String? = null): File {
        if (name != null) return File(root, name).apply { deleteRecursively(); mkdirs() }
        val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
        var dir = File(root, "VID_$stamp")
        var suffix = 1
        while (dir.exists()) {
            dir = File(root, "VID_${stamp}_$suffix")
            suffix++
        }
        dir.mkdirs()
        return dir
    }

    /** Folder for a take copied from the drive (its own name, or a suffix if the phone has one). */
    fun copyTargetDir(name: String): File {
        var dir = File(takesRoot, name)
        var suffix = 1
        while (dir.exists()) {
            dir = File(takesRoot, "${name}_$suffix")
            suffix++
        }
        return dir
    }

    fun availableBytes(): Long = runCatching { StatFs(takesRoot.absolutePath).availableBytes }.getOrDefault(0L)

    fun writeManifest(summary: TakeSummary, into: File = summary.dir) {
        val json = JSONObject().apply {
            put("id", summary.id)
            put("createdMs", summary.createdMs)
            put("lensLabel", summary.lensLabel)
            put("width", summary.width)
            put("height", summary.height)
            put("frameCount", summary.frameCount)
            put("droppedFrames", summary.droppedFrames)
            put("targetFps", summary.targetFps)
            put("actualFps", summary.actualFps)
            put("durationSec", summary.durationSec)
            put("totalBytes", summary.totalBytes)
            put("audioOffsetUs", summary.audioOffsetUs)
            put("hasAudio", summary.hasAudio)
            put("avgWriteMBps", summary.avgWriteMBps)
            put("audioSource", summary.audioSource)
            if (!summary.maxTemperatureC.isNaN()) put("maxTemperatureC", summary.maxTemperatureC.toDouble())
        }
        File(into, "take.json").writeText(json.toString(2))
    }

    fun listTakes(): List<TakeSummary> {
        val roots = listOfNotNull(takesRoot, externalTakesRoot).distinctBy { it.absolutePath }
        val dirs = roots.flatMap { root -> root.listFiles()?.filter { it.isDirectory }.orEmpty() }
        return dirs.mapNotNull { dir ->
            val rbraw = File(dir, "take.rbraw")
            if (!rbraw.exists() || rbraw.length() < 4096) return@mapNotNull null
            val wav = File(dir, "take.wav").takeIf { it.exists() && it.length() > 44 }
            val manifest = File(dir, "take.json")
            if (manifest.exists()) {
                runCatching {
                    val j = JSONObject(manifest.readText())
                    TakeSummary(
                        id = j.optString("id", dir.name),
                        dir = dir,
                        rbrawFile = rbraw,
                        wavFile = wav,
                        createdMs = j.optLong("createdMs", rbraw.lastModified()),
                        lensLabel = j.optString("lensLabel", "W"),
                        width = j.optInt("width", 0),
                        height = j.optInt("height", 0),
                        frameCount = j.optInt("frameCount", 0),
                        droppedFrames = j.optInt("droppedFrames", 0),
                        targetFps = j.optInt("targetFps", 24),
                        actualFps = j.optDouble("actualFps", 24.0),
                        durationSec = j.optDouble("durationSec", 0.0),
                        totalBytes = rbraw.length() + (wav?.length() ?: 0L),
                        audioOffsetUs = j.optLong("audioOffsetUs", 0L),
                        hasAudio = wav != null && j.optBoolean("hasAudio", true),
                        avgWriteMBps = j.optDouble("avgWriteMBps", 0.0),
                        audioSource = j.optString("audioSource", ""),
                        maxTemperatureC = j.optDouble("maxTemperatureC", Double.NaN).toFloat(),
                    )
                }.getOrNull()
            } else {
                TakeSummary(
                    id = dir.name,
                    dir = dir,
                    rbrawFile = rbraw,
                    wavFile = wav,
                    createdMs = rbraw.lastModified(),
                    lensLabel = "?",
                    width = 0,
                    height = 0,
                    frameCount = 0,
                    droppedFrames = 0,
                    targetFps = 24,
                    actualFps = 24.0,
                    durationSec = 0.0,
                    totalBytes = rbraw.length() + (wav?.length() ?: 0L),
                    audioOffsetUs = 0L,
                    hasAudio = wav != null,
                    avgWriteMBps = 0.0,
                    audioSource = "RECOVERED",
                )
            }
        }.sortedByDescending { it.createdMs }
    }

    fun deleteTake(summary: TakeSummary): Boolean = summary.ssd == null && summary.dir.deleteRecursively()
}
