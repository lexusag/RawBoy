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

    /** Whether [take] has motion data to stabilize with. */
    fun hasMotion(take: TakeSummary): Boolean = motionFile(take).let { it.exists() && it.length() > 64 }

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
        val orientation = runCatching {
            JSONObject(data.headerJson).getJSONObject("lens").optInt("sensorOrientation", 90)
        }.getOrDefault(90)
        val swap = orientation % 180 != 0
        val (w, h) = GradedMp4Exporter.computeExportSize(
            if (swap) take.height else take.width,
            if (swap) take.width else take.height,
            options.maxLongEdge,
        )
        val expectedHeader = patchHeader(data.headerJson, w, h, take.targetFps, options.bitrateBps)
        Stabilizer.refusal(data, gain, expectedHeader)?.let { why -> return plain(refusalNote(why)) }

        val pre = File(context.cacheDir, "stabilize/${take.id}.mp4")
        try {
            val graded = GradedMp4Exporter.exportToMovies(
                context, take,
                options.copy(bitrateBps = ExportSettings.intermediateBitrateBps(options.bitrateBps), outputFile = pre),
                isCancelled,
            ) { d, t -> onProgress(Stage.GRADING, d, t) }
            val header = patchHeader(data.headerJson, graded.width, graded.height, take.targetFps, options.bitrateBps)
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
                    "$name-stab.mp4", outcome.uri, graded.width, graded.height, stabilized = true, note = null,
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

    private fun refusalNote(o: Stabilizer.Outcome): String = when (o) {
        is Stabilizer.Outcome.KeepsOptical -> "Not stabilized: ${o.lens} keeps its optical stabilization (no lens-shift data)"
        else -> "Not stabilized: too little motion data"
    }

    /** The `.motion` header, with the recording's size, rate and bitrate as the exported video has them. */
    internal fun patchHeader(headerJson: String, width: Int, height: Int, fps: Int, bitrateBps: Int): String {
        val h = JSONObject(headerJson)
        val rec = h.getJSONObject("recording")
        rec.put("width", width).put("height", height).put("fps", fps).put("bitrate", bitrateBps).put("turns", 0)
        rec.put("fullFrame", width * 3 == height * 4 || height * 3 == width * 4)
        return h.toString()
    }
}
