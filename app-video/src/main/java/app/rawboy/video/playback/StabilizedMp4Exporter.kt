package app.rawboy.video.playback

import android.content.Context
import android.net.Uri
import android.util.Log
import app.rawboy.motion.MotionData
import app.rawboy.stab.Stabilizer
import app.rawboy.video.capture.RawVideoCameraController
import app.rawboy.video.capture.TakeSummary
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.File
import java.io.FileInputStream
import java.util.concurrent.CancellationException

/**
 * Graded MP4 export through RawBoy's stabilizer (the engine's [Stabilizer], shared with RawBoy Camera): the take is
 * graded and encoded by [GradedMp4Exporter] into a temporary file at the final size and twice the bitrate, then
 * [Stabilizer] renders `<name>-stab.mp4` from it with the gyro recorded beside the take (`take.motion`) and the
 * temporary file goes. A take without usable motion data exports as a plain graded MP4 instead, with a note saying why.
 */
object StabilizedMp4Exporter {
    private const val TAG = "StabilizedMp4Exporter"
    private const val FOLDER = "RawBoy Video"

    class Result(
        val displayName: String,
        val uri: Uri,
        val width: Int,
        val height: Int,
        val stabilized: Boolean,
        /** Why the export is not stabilized, when it was asked to be. */
        val note: String?,
    )

    enum class Stage { GRADING, STABILIZING }

    fun motionFile(take: TakeSummary) = File(take.dir, RawVideoCameraController.MOTION_FILE_NAME)

    /** Whether [take] has a non-empty motion file on disk. */
    fun hasMotion(take: TakeSummary): Boolean = motionFile(take).let { it.exists() && it.length() > 64 }

    /**
     * Checks whether [take] can be gyro-stabilized without rendering. Returns null when ready, or a
     * clear user-facing explanation (e.g. OIS ON without lens-shift samples) when unavailable.
     */
    fun unavailableReason(take: TakeSummary, gain: FloatArray = MotionGains.forLens(take.lensLabel)): String? {
        val file = motionFile(take)
        if (!hasMotion(take)) {
            return "This take has no motion data (recorded before motion capture, or without a gyroscope)."
        }
        val data = runCatching { BufferedInputStream(FileInputStream(file), 1 shl 16).use { MotionData.read(it) } }
            .getOrNull() ?: return "This take's motion data could not be read."
        val (orientation, turns) = effectiveOrientation(data.headerJson, extraRotationDeg = 0)
        val swap = orientation % 180 != 0
        val (w, h) = GradedMp4Exporter.computeExportSize(
            if (swap) take.height else take.width,
            if (swap) take.width else take.height,
            ExportResolution.HD.maxLongEdge,
        )
        val expectedHeader = patchHeader(data.headerJson, w, h, take.targetFps, ExportSettings().bitrateBps, turns)
        return Stabilizer.refusal(data, gain, expectedHeader)?.let(::refusalNote)
    }

    fun exportToMovies(
        context: Context,
        take: TakeSummary,
        options: GradedMp4Exporter.Options,
        gain: FloatArray = floatArrayOf(1f, 1f),
        isCancelled: () -> Boolean = { false },
        onProgress: (stage: Stage, done: Int, total: Int) -> Unit,
    ): Result {
        fun plain(note: String?): Result {
            val r = GradedMp4Exporter.exportToMovies(context, take, options, isCancelled) { d, t -> onProgress(Stage.GRADING, d, t) }
            return Result(r.displayName, r.uri, r.width, r.height, stabilized = false, note = note)
        }

        val file = motionFile(take)
        if (!hasMotion(take)) return plain("No motion data was recorded with this take")
        val data = runCatching { BufferedInputStream(FileInputStream(file), 1 shl 16).use { MotionData.read(it) } }
            .getOrElse {
                Log.w(TAG, "unreadable motion data of ${take.id}", it)
                return plain("The take's motion data can't be read")
            }

        // The video's size is known before it exists: the take's raw crop turned upright and fitted to the choice.
        val (orientation, turns) = effectiveOrientation(data.headerJson, options.extraRotationDeg)
        val swap = orientation % 180 != 0
        val (w, h) = GradedMp4Exporter.computeExportSize(
            if (swap) take.height else take.width,
            if (swap) take.width else take.height,
            options.maxLongEdge,
        )
        val expectedHeader = patchHeader(data.headerJson, w, h, take.targetFps, options.bitrateBps, turns)
        Stabilizer.refusal(data, gain, expectedHeader)?.let { why -> return plain(refusalNote(why)) }

        val stabCacheDir = File(context.cacheDir, "stabilize").apply { mkdirs() }
        // Clear any stale multi-GB intermediates left behind if an earlier export was interrupted.
        stabCacheDir.listFiles()?.forEach { runCatching { it.delete() } }
        val pre = File(stabCacheDir, "${take.id}.mp4")
        try {
            val graded = GradedMp4Exporter.exportToMovies(
                context, take,
                options.copy(bitrateBps = ExportSettings.intermediateBitrateBps(options.bitrateBps), outputFile = pre),
                isCancelled,
            ) { d, t -> onProgress(Stage.GRADING, d, t) }
            val header = patchHeader(data.headerJson, graded.width, graded.height, take.targetFps, options.bitrateBps, turns)
            val finalInput = Stabilizer.inputOf(header)
            val name = graded.displayName.removeSuffix(".mp4")
            onProgress(Stage.STABILIZING, 0, 100)
            val outcome = Stabilizer.render(
                context, Uri.fromFile(pre), name, data, FOLDER, gain, header,
            ) { share ->
                if (isCancelled()) throw CancellationException("MP4 export cancelled")
                onProgress(Stage.STABILIZING, (share * 100).toInt().coerceIn(0, 100), 100)
            }
            return when (outcome) {
                is Stabilizer.Outcome.Saved -> Result(
                    "$name-stab.mp4", outcome.uri, finalInput.outWidth, finalInput.outHeight, stabilized = true, note = null,
                )
                is Stabilizer.Outcome.KeepsOptical, Stabilizer.Outcome.NoPlan -> {
                    pre.delete()
                    plain(refusalNote(outcome))
                }
            }
        } finally {
            runCatching { pre.delete() }
        }
    }

    private fun effectiveOrientation(headerJson: String, extraRotationDeg: Int): Pair<Int, Int> {
        val h = runCatching { JSONObject(headerJson) }.getOrNull()
        val sensorOri = h?.optJSONObject("lens")?.optInt("sensorOrientation", 90) ?: 90
        val baseTurns = h?.optJSONObject("recording")?.optInt("turns", 0) ?: 0
        val turns = ((baseTurns + extraRotationDeg / 90) % 4 + 4) % 4
        val uprightDeg = ((sensorOri + turns * 90) % 360 + 360) % 360
        return uprightDeg to turns
    }

    private fun refusalNote(o: Stabilizer.Outcome): String = when (o) {
        is Stabilizer.Outcome.KeepsOptical ->
            "${o.lens} had OIS ON without lens-shift data — toggle OIS OFF before recording to enable gyro stabilization."
        else -> "Not enough motion data to stabilize this take."
    }

    /** The `.motion` header, with the recording's size, rate, bitrate, and orientation turns as the exported video has them. */
    internal fun patchHeader(
        headerJson: String,
        width: Int,
        height: Int,
        fps: Int,
        bitrateBps: Int,
        turns: Int? = null,
    ): String {
        val h = JSONObject(headerJson)
        val rec = h.getJSONObject("recording")
        val minSide = minOf(width, height).coerceAtLeast(1)
        val maxSide = maxOf(width, height)
        val fullFrame43 = kotlin.math.abs(maxSide.toDouble() / minSide.toDouble() - 4.0 / 3.0) < 0.02
        rec.put("width", width).put("height", height).put("fps", fps).put("bitrate", bitrateBps)
        if (turns != null) rec.put("turns", ((turns % 4) + 4) % 4)
        rec.put("fullFrame", fullFrame43)
        return h.toString()
    }
}
