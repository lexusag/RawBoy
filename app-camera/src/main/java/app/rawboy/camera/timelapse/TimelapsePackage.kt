package app.rawboy.camera.timelapse

import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max

/**
 * What a timelapse is on disk: one folder `<id>.rbtl` in the app's own storage, kept out of the backup, and one item in the
 * gallery, whatever is inside. Its frames never go to Photos: only a finished export does. Port of iOS `TimelapsePackage.swift`.
 *
 *     <id>.rbtl/
 *         manifest.json   kind, size, edits, state
 *         frames/         00000.dng, 00001.dng... (.jpg when shot so)
 *         frames.jsonl    a line per frame (IntervalFrame), added after its file
 *         clip.mp4        the last video exported
 *         video.mp4       what is left after "Keep only the video"
 *         cover.jpg       the first frame, for the gallery tile
 */
data class TimelapseManifest(
    val id: String,
    /** Milliseconds since the epoch. */
    val created: Long,
    val kind: Kind = Kind.SERIES,
    val state: State = State.RECORDING,
    val frameCount: Int = 0,
    val width: Int = 0,
    val height: Int = 0,
    val bytes: Long = 0,
    /** Seconds of the video (only [Kind.VIDEO]). */
    val duration: Double = 0.0,
    /** How it was shot and how it is edited; null for a [Kind.VIDEO]. */
    val series: Series? = null,
) {
    enum class Kind(val id: String) { SERIES("series"), VIDEO("video") }

    /** Where in its life the package is: [RECORDING] is a series that never finished (a crash). */
    enum class State(val id: String) { RECORDING("recording"), READY("ready") }

    data class Series(
        /** Seconds between frames. */
        val interval: Int,
        /** Frames that were planned, 0 = until stopped. */
        val planned: Int,
        val format: IntervalFormat,
        val smooth: Boolean = false,
        /** Why it ended; null while it runs (or a crash: [TimelapseStore.removeUnfinished] puts `interrupted`). */
        val ended: IntervalEnd? = null,
        /** The camera's settings the frames are developed with, as the photo editor stores them (Edits.encodeFull). */
        val shot: String? = null,
        /** The look they were shot with (LookPick.text). */
        val look: String? = null,
        /** How the frames are decoded and rendered besides (RenderContext as JSON). */
        val context: String? = null,
        /** The same as [shot] after the person's edits; null = as shot. */
        val edited: String? = null,
        /** Frames a second of the clip, and which frames it takes: every one, every 2nd, every 4th. */
        val fps: Int = IntervalForecast.CLIP_FPS,
        val every: Int = 1,
        /** Trim as fractions of the frames: 0..1. */
        val trimStart: Double = 0.0,
        val trimEnd: Double = 1.0,
        /** The finished files kept, by [SeriesExportKind.id], and the edits each was made with: asked for again, nothing is rendered. */
        val made: Map<String, String> = emptyMap(),
    ) {
        /** What the editor changes, taken over from [other]; how the series was shot stays as it is here. */
        fun takingEdits(other: Series) =
            copy(edited = other.edited, fps = other.fps, every = other.every, trimStart = other.trimStart, trimEnd = other.trimEnd)

        /** Indices into [count] frames that the clip shows, after the trim and the thinning. Never empty while there are frames. */
        fun picked(count: Int): List<Int> {
            if (count <= 0) return emptyList()
            val first = floor(trimStart * count).toInt().coerceIn(0, count - 1)
            val last = (ceil(trimEnd * count).toInt() - 1).coerceIn(first, count - 1)
            return (first..last step max(1, every)).toList()
        }

        fun clipSeconds(count: Int): Double = picked(count).size / max(1, fps).toDouble()

        companion object {
            val RATES = listOf(24, 25, 30)
            val STEPS = listOf(1, 2, 4)
        }
    }

    fun toJson(): JSONObject = JSONObject().put("version", 1).put("id", id).put("created", created).put("kind", kind.id).put("state", state.id)
        .put("frameCount", frameCount).put("width", width).put("height", height).put("bytes", bytes).put("duration", duration)
        .also { o ->
            val s = series ?: return@also
            val j = JSONObject().put("interval", s.interval).put("planned", s.planned).put("format", s.format.id).put("smooth", s.smooth)
                .put("fps", s.fps).put("every", s.every).put("trimStart", s.trimStart).put("trimEnd", s.trimEnd)
            s.ended?.let { j.put("ended", it.id) }
            s.shot?.let { j.put("shot", it) }
            s.look?.let { j.put("look", it) }
            s.context?.let { j.put("context", it) }
            s.edited?.let { j.put("edited", it) }
            if (s.made.isNotEmpty()) j.put("made", JSONObject(s.made))
            o.put("series", j)
        }

    companion object {
        /** Null when it isn't a manifest this version can read: the package is left alone then. */
        fun parse(text: String): TimelapseManifest? = runCatching {
            val o = JSONObject(text)
            if (o.getInt("version") > 1) return null
            fun JSONObject.text(key: String) = if (has(key)) getString(key) else null
            val series = o.optJSONObject("series")?.let { j ->
                val made = j.optJSONObject("made")
                Series(
                    interval = j.getInt("interval"),
                    planned = j.getInt("planned"),
                    format = IntervalFormat.byId(j.getString("format")) ?: return null,
                    smooth = j.optBoolean("smooth"),
                    ended = IntervalEnd.byId(j.text("ended")),
                    shot = j.text("shot"),
                    look = j.text("look"),
                    context = j.text("context"),
                    edited = j.text("edited"),
                    fps = j.optInt("fps", IntervalForecast.CLIP_FPS),
                    every = j.optInt("every", 1),
                    trimStart = j.optDouble("trimStart", 0.0),
                    trimEnd = j.optDouble("trimEnd", 1.0),
                    made = made?.keys()?.asSequence()?.associateWith { made.getString(it) } ?: emptyMap(),
                )
            }
            TimelapseManifest(
                id = o.getString("id"),
                created = o.getLong("created"),
                kind = Kind.entries.first { it.id == o.getString("kind") },
                state = State.entries.first { it.id == o.getString("state") },
                frameCount = o.optInt("frameCount"),
                width = o.optInt("width"),
                height = o.optInt("height"),
                bytes = o.optLong("bytes"),
                duration = o.optDouble("duration", 0.0),
                series = series,
            )
        }.getOrNull()
    }
}

/**
 * The packages on disk, under [root] (`noBackupFilesDir/timelapses`). The camera, the editor and an export each have a store of their
 * own and may write the same manifest at the same time, so all stores of one folder share one lock.
 */
class TimelapseStore(private val root: File) {
    private val lock = LOCKS.computeIfAbsent(root.absolutePath) { Any() }

    fun folder(id: String) = File(root, "$id.$EXTENSION")
    fun coverFile(id: String) = File(folder(id), "cover.jpg")
    fun framesDir(id: String) = File(folder(id), "frames")
    private fun logFile(id: String) = File(folder(id), "frames.jsonl")

    /** The only thing left of a series after "Keep only the video". */
    fun videoFile(id: String) = File(folder(id), "video.mp4")

    /** Where the finished file of [kind] is kept. */
    fun madeFile(id: String, kind: SeriesExportKind) = File(folder(id), kind.fileName)

    /** The video that stays when the originals go: the 4K one, unless only a 1080p one was made or that one shows newer edits. */
    fun clipFile(id: String): File {
        val final = madeFile(id, SeriesExportKind.FINAL)
        val fast = madeFile(id, SeriesExportKind.FAST)
        if (!fast.exists()) return final
        if (!final.exists()) return fast
        val made = load(id)?.series?.made.orEmpty()
        val same = made[SeriesExportKind.FINAL.id] == made[SeriesExportKind.FAST.id]
        return if (same || final.lastModified() >= fast.lastModified()) final else fast
    }

    /** The frames of [id], in the order they were shot. */
    fun frames(id: String): List<File> = framesDir(id).listFiles().orEmpty()
        .filter { f -> IntervalFormat.entries.any { it.extension == f.extension } && IntervalFrame.numberOf(f.name) != null }
        .sortedBy { it.name }

    /** What was noted about each frame, by its number; a line cut short by a crash is left out. */
    fun frameLog(id: String): Map<Int, IntervalFrame> {
        val file = logFile(id).takeIf { it.exists() } ?: return emptyMap()
        return file.useLines { lines -> lines.mapNotNull(IntervalFrame::parse).associateBy { it.n } }
    }

    /** Adds a frame's line; the log is never rewritten, so a crash costs one line at most. */
    fun log(frame: IntervalFrame, id: String) = logFile(id).appendText(frame.toJson().toString() + "\n")

    /** A new package folder with its first manifest (state `recording`). */
    fun create(series: TimelapseManifest.Series, now: Long = System.currentTimeMillis()): TimelapseManifest {
        val stamp = "TL_" + SimpleDateFormat("yyyyMMdd-HHmmss", Locale.ROOT).format(Date(now))
        var id = stamp
        var n = 2
        while (folder(id).exists()) id = "${stamp}_${n++}"
        if (!framesDir(id).mkdirs()) throw IOException("Could not create ${folder(id).name}")
        val manifest = TimelapseManifest(id, now, series = series)
        try {
            save(manifest)
        } catch (e: IOException) {
            delete(id)
            throw e
        }
        return manifest
    }

    /** Writes the manifest beside the old one and swaps them, so a crash leaves one of the two whole. */
    fun save(m: TimelapseManifest): Unit = synchronized(lock) {
        val file = File(folder(m.id), MANIFEST)
        val part = File(folder(m.id), "$MANIFEST.part")
        FileOutputStream(part).use {
            it.write(m.toJson().toString(2).toByteArray())
            it.fd.sync()
        }
        Files.move(part.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
    }

    fun load(id: String): TimelapseManifest? =
        File(folder(id), MANIFEST).takeIf { it.exists() }?.let { f -> runCatching { f.readText() }.getOrNull() }?.let(TimelapseManifest::parse)

    /** Loads, changes and saves in one go; null when the package is gone. */
    fun update(id: String, edit: (TimelapseManifest) -> TimelapseManifest): TimelapseManifest? = synchronized(lock) { load(id)?.let(edit)?.also(::save) }

    private fun ids(): List<String> = root.listFiles().orEmpty().filter { it.isDirectory && it.extension == EXTENSION }.map { it.nameWithoutExtension }

    /** Every finished package, newest first. */
    fun list(): List<TimelapseManifest> =
        ids().mapNotNull(::load).filter { it.state == TimelapseManifest.State.READY }.sortedByDescending { it.created }

    /**
     * What a crash or a closed app left: a series with frames becomes one that was interrupted, for its frames are all there;
     * one without a frame goes. [live] is the one being shot now, which nothing touches.
     */
    fun removeUnfinished(live: String?): Unit = synchronized(lock) {
        for (id in ids()) {
            // Only a manifest that says `recording` is a crash leftover; an unreadable one is kept.
            val m = load(id)?.takeIf { it.state == TimelapseManifest.State.RECORDING } ?: continue
            if (id == live) continue
            val count = frames(id).size
            if (count == 0) {
                delete(id)
                continue
            }
            runCatching {
                save(m.copy(state = TimelapseManifest.State.READY, frameCount = count, bytes = bytes(id), series = m.series?.copy(ended = IntervalEnd.INTERRUPTED)))
            }
        }
    }

    /**
     * A finished series with only its last exported video left: the frames go. Nothing is deleted before the video and the new
     * manifest are in place.
     */
    fun keepOnlyVideo(id: String, duration: Double, frames: Int, width: Int, height: Int): TimelapseManifest = synchronized(lock) {
        val m = load(id) ?: throw IOException("No such series")
        val clip = clipFile(id).takeIf { it.exists() } ?: throw IOException("The series has no video")
        Files.move(clip.toPath(), videoFile(id).toPath(), StandardCopyOption.REPLACE_EXISTING)
        val kept = m.copy(
            kind = TimelapseManifest.Kind.VIDEO, series = null, duration = duration, frameCount = frames, width = width, height = height,
            bytes = videoFile(id).length(),
        )
        save(kept)
        framesDir(id).deleteRecursively()
        logFile(id).delete()
        SeriesExportKind.entries.forEach { madeFile(id, it).delete() }
        kept
    }

    fun delete(id: String): Unit = synchronized(lock) {
        folder(id).deleteRecursively()
    }

    /** Bytes the package takes on disk. */
    fun bytes(id: String): Long = folder(id).walkTopDown().filter { it.isFile }.sumOf { it.length() }

    companion object {
        private const val EXTENSION = "rbtl"
        private const val MANIFEST = "manifest.json"

        /** One lock for every folder of packages, by its path. */
        private val LOCKS = ConcurrentHashMap<String, Any>()
    }
}
