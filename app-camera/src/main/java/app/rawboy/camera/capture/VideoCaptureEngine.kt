package app.rawboy.camera.capture

import android.content.Context
import app.rawboy.camera.platform.RawVideoStream
import app.rawboy.lens.FrameAspect
import app.rawboy.rawvideo.RawVideoFormat

/**
 * How video mode records on a lens: [RAW] streams RAW_SENSOR and develops each frame itself (the engine's
 * `LiveRawVideoRecorder`), [ISP] is the camera's own video stream (`videoSession`, [VideoRecorder], [VideoProbe]).
 * RAW is the default wherever [VideoCaptureEngines.choose] allows it; ISP is the fallback that always works.
 */
enum class VideoCaptureEngine { RAW, ISP }

/** Why a lens records through the ISP ([VideoCaptureEngines.choose]); `null` reason = RAW. */
enum class IspReason(val label: String) {
    NO_RAW("no RAW on this lens"),
    MAX_RES_ONLY("RAW only at maximum resolution"),
    NO_RAW_FPS("RAW stream slower than 24 fps"),
    NO_ENCODER("no hardware video encoder"),
    LOW_MEMORY("under 4 GB of memory"),
    FELL_BACK("RAW video failed here before"),
    DEBUG("forced by video-debug.txt"),
    UNTESTED_PHONE("not tried on this phone (Settings › Experimental)"),
}

/** What went wrong with RAW video on a lens; remembered so the lens records through the ISP from then on. */
enum class RawVideoFailure(val label: String) {
    /** The RAW video session never configured (after the preview-stream retry, where one applies). */
    SESSION_FAILED("session failed"),

    /** No RAW frame within [VideoCaptureEngines.FIRST_FRAME_TIMEOUT_MS] of the session starting. */
    NO_FRAMES("no RAW frames"),

    /** 3A gave no usable white even with the preview stream attached. */
    DEAD_3A("no auto white balance"),

    /** The recorder couldn't start its encoder or GL before the first frame. */
    RECORDER_FAILED("recorder failed to start"),
}

/** A lens's facts [VideoCaptureEngines.choose] decides on (from `CameraController.Info` and the phone). */
data class RawVideoFacts(
    /** RAW_SENSOR is offered at all. */
    val raw: Boolean,
    /** RAW_SENSOR only in the maximum-resolution sensor mode (no binned stream fast enough for video). */
    val hiRes: Boolean,
    /** The RAW stream reaches 30 fps (`RawVideoFormat.supportsFps`). */
    val fps30: Boolean,
    /** The RAW stream reaches 24 fps. */
    val fps24: Boolean,
    /** A hardware HEVC or AVC encoder is there. */
    val hardwareEncoder: Boolean,
    /** `ActivityManager.MemoryInfo.totalMem`. */
    val totalMemoryBytes: Long,
    /** The phone's profile allows RAW video (`PreviewProfile.rawVideo`) or the user switched it on for an untested phone. */
    val allowed: Boolean = true,
)

/** [VideoCaptureEngines.choose]'s answer: the engine, and if it is [VideoCaptureEngine.ISP], why. */
data class VideoEngineChoice(val engine: VideoCaptureEngine, val reason: IspReason? = null) {
    val raw: Boolean get() = engine == VideoCaptureEngine.RAW
}

/**
 * The lenses RAW video failed on, for one build of the phone and the app ([VideoProbe.buildKey]): an update of
 * either may fix it, so another key forgets them all.
 */
data class RawVideoFallbacks(val buildKey: String = "", val lenses: Map<String, RawVideoFailure> = emptyMap()) {
    /** The failure remembered for [lensKey] under [key], or null. */
    fun failureOf(key: String, lensKey: String): RawVideoFailure? = if (key == buildKey) lenses[lensKey] else null

    /** These fallbacks with [lensKey] marked as [failure] under [key] (others dropped if [key] is new). */
    fun with(key: String, lensKey: String, failure: RawVideoFailure): RawVideoFallbacks =
        RawVideoFallbacks(key, (if (key == buildKey) lenses else emptyMap()) + (lensKey to failure))

    /** One line per lens for the device report, e.g. `back W: no RAW frames`. */
    fun describe(): List<String> = lenses.entries.sortedBy { it.key }.map { "${it.key}: ${it.value.label}" }

    fun encode(): String = lenses.entries.joinToString("\n") { "${it.key}=${it.value.name}" }

    companion object {
        fun decode(buildKey: String, text: String?): RawVideoFallbacks = RawVideoFallbacks(
            buildKey,
            text.orEmpty().lines().mapNotNull { line ->
                val parts = line.split('=', limit = 2)
                if (parts.size != 2) return@mapNotNull null
                val failure = RawVideoFailure.entries.firstOrNull { it.name == parts[1] } ?: return@mapNotNull null
                parts[0] to failure
            }.toMap(),
        )
    }
}

/** Where [RawVideoFallbacks] are kept. */
interface RawVideoFallbackStore {
    fun read(): RawVideoFallbacks
    fun write(fallbacks: RawVideoFallbacks)
}

/** [RawVideoFallbackStore] in SharedPreferences `video` (next to [PrefsVideoProbeStore]'s keys). */
class PrefsRawVideoFallbackStore(context: Context) : RawVideoFallbackStore {
    private val prefs = context.applicationContext.getSharedPreferences("video", Context.MODE_PRIVATE)

    override fun read(): RawVideoFallbacks =
        RawVideoFallbacks.decode(prefs.getString("rawFallbackKey", "") ?: "", prefs.getString("rawFallbacks", null))

    override fun write(fallbacks: RawVideoFallbacks) {
        prefs.edit().putString("rawFallbackKey", fallbacks.buildKey).putString("rawFallbacks", fallbacks.encode()).apply()
    }
}

/** Picks [VideoCaptureEngine] per lens, and the rules that send a RAW lens back to the ISP while it runs. */
object VideoCaptureEngines {
    /**
     * Phones sold with 4 GB report ~3.6-3.8 GB in `totalMem` (the kernel's and the modem's share is left out), so the
     * line sits under that: RAW video holds a few 12-25 MB raw frames in its queue on top of the viewfinder's.
     */
    const val MIN_MEMORY_BYTES = 3_400L * 1024 * 1024

    /** A RAW video session that has sent no frame by then has failed ([RawVideoFailure.NO_FRAMES]). */
    const val FIRST_FRAME_TIMEOUT_MS = 2_500L

    /**
     * Frames in a row without a usable as-shot white (`SENSOR_NEUTRAL_COLOR_POINT` missing, NaN or zero) before a
     * RAW-only stream is taken for stalled 3A: then the preview stream is attached ([NeutralWatch], [RawVideoStream.PROBE]).
     */
    const val DEAD_3A_FRAMES = 24

    /**
     * RAW or ISP for a lens. [override] (debug builds' `video-debug.txt`, `engine=raw|isp`) wins over everything but
     * a lens without a usable RAW stream: RAW can't be forced where there is none.
     */
    fun choose(
        facts: RawVideoFacts,
        failure: RawVideoFailure?,
        override: VideoCaptureEngine? = null,
    ): VideoEngineChoice {
        val isp = { reason: IspReason -> VideoEngineChoice(VideoCaptureEngine.ISP, reason) }
        if (!facts.raw) return isp(IspReason.NO_RAW)
        if (facts.hiRes) return isp(IspReason.MAX_RES_ONLY)
        if (!facts.fps30 && !facts.fps24) return isp(IspReason.NO_RAW_FPS)
        when (override) {
            VideoCaptureEngine.ISP -> return isp(IspReason.DEBUG)
            VideoCaptureEngine.RAW -> return VideoEngineChoice(VideoCaptureEngine.RAW)
            null -> {}
        }
        if (!facts.allowed) return isp(IspReason.UNTESTED_PHONE)
        if (!facts.hardwareEncoder) return isp(IspReason.NO_ENCODER)
        if (facts.totalMemoryBytes in 1 until MIN_MEMORY_BYTES) return isp(IspReason.LOW_MEMORY)
        if (failure != null) return isp(IspReason.FELL_BACK)
        return VideoEngineChoice(VideoCaptureEngine.RAW)
    }

    /**
     * The RAW video's framing: the whole 4:3 sensor when motion data is recorded (the stabilizer crops 16:9 out of
     * it later), else 16:9 at 4K or 1080p.
     */
    fun framing(motionData: Boolean, uhd: Boolean): RawVideoFormat.Framing = when {
        motionData -> RawVideoFormat.Framing.OPEN_GATE_4_3
        uhd -> RawVideoFormat.Framing.UHD_16_9
        else -> RawVideoFormat.Framing.HD_16_9
    }

    /**
     * The sensor area a RAW take of [shape] records. With motion data it is the whole 4:3 frame whatever the shape (the
     * stabilizer cuts its 16:9 out of it).
     */
    fun crop(sensorW: Int, sensorH: Int, motionData: Boolean, uhd: Boolean, shape: FrameAspect): RawVideoFormat.CropRect {
        if (motionData) return RawVideoFormat.computeCrop(sensorW, sensorH, framing(true, uhd))
        val (long, short) = RawVideoFormat.shapeSize(shape, uhd)
        return RawVideoFormat.computeCrop(sensorW, sensorH, long.toFloat() / short)
    }

    /** The file's size for that take, turned by [rotation] (degrees) when the phone was held upright. */
    fun outputSize(motionData: Boolean, uhd: Boolean, shape: FrameAspect, rotation: Int): Pair<Int, Int> {
        if (motionData) return RawVideoFormat.outputSize(framing(true, uhd), rotation)
        val (long, short) = RawVideoFormat.shapeSize(shape, uhd)
        return if (rotation % 180 != 0) short to long else long to short
    }

    /**
     * Clockwise degrees that turn a sensor frame upright as the phone is held ([deviceDegrees] clockwise from
     * portrait), as the photos' EXIF orientation does: the selfie camera's file is the true image, not mirrored.
     */
    fun rotation(sensorOrientation: Int, isFront: Boolean, deviceDegrees: Int): Int =
        if (isFront) ((sensorOrientation - deviceDegrees) % 360 + 360) % 360
        else ((sensorOrientation + deviceDegrees) % 360 + 360) % 360

    /** The viewfinder never draws fewer frames a second than this while RAW video records. */
    const val MIN_SCREEN_FPS = 12

    /**
     * How far the viewfinder steps back while a RAW take records, so the recorder's GPU work comes first: 0 = as
     * usual, 1 = half the frames, 2 = [MIN_SCREEN_FPS]. [thermalStride] is `ThermalLadder.Action.screenStride` (1-3);
     * [queued] frames waiting for the recorder and [droppedSinceLastTick] frames it dropped tell that the GPU is
     * behind.
     */
    fun sheddingLevel(thermalStride: Int, queued: Int, droppedSinceLastTick: Int): Int {
        val thermal = (thermalStride - 1).coerceIn(0, 2)
        val backlog = when {
            droppedSinceLastTick > 0 -> 2
            queued >= 2 -> 1
            else -> 0
        }
        return maxOf(thermal, backlog)
    }

    /** The viewfinder's frame cap at [level] ([sheddingLevel]) for a take at [videoFps]; 0 = no cap. */
    fun screenFps(level: Int, videoFps: Int): Int = when {
        level <= 0 -> 0
        level == 1 -> maxOf(MIN_SCREEN_FPS, videoFps / 2)
        else -> MIN_SCREEN_FPS
    }

    /**
     * The viewfinder's resolution (a fraction of the screen's) while a RAW take records and it is at [level]
     * ([sheddingLevel]). It shares the GPU with the recorder from the start of the take: at the full resolution
     * the recorder kept giving up detail in the file ([app.rawboy.rawvideo.RecorderRules.DetailLadder]).
     */
    fun screenScale(level: Int): Float = if (level <= 0) 0.75f else 0.5f

    /** Widest preview stream next to RAW video, enough for 3A (the picture comes from the raw). */
    const val SMALL_PREVIEW_WIDTH = 1280

    /**
     * The ISP preview stream's size next to a RAW video stream of [rawWidth] x [rawHeight]: the largest of [sizes]
     * (width, height) with the raw's aspect (within 1%) and at most [SMALL_PREVIEW_WIDTH] wide, or null if none.
     */
    fun smallPreviewSize(sizes: List<Pair<Int, Int>>, rawWidth: Int, rawHeight: Int): Pair<Int, Int>? {
        if (rawWidth <= 0 || rawHeight <= 0) return null
        val aspect = rawWidth.toDouble() / rawHeight
        return sizes.filter { (w, h) ->
            w in 1..SMALL_PREVIEW_WIDTH && h > 0 && kotlin.math.abs(w.toDouble() / h / aspect - 1.0) <= 0.01
        }.maxByOrNull { (w, h) -> w.toLong() * h }
    }
}

/**
 * Watches the as-shot white of a RAW-only video stream. [frame] returns true once [VideoCaptureEngines.DEAD_3A_FRAMES]
 * frames in a row had none: the session needs the preview stream (or, with it already attached, falls back to the ISP).
 */
class NeutralWatch(private val limit: Int = VideoCaptureEngines.DEAD_3A_FRAMES) {
    private var missing = 0
    private var tripped = false

    /** [neutral] is the frame's `SENSOR_NEUTRAL_COLOR_POINT` as floats (null when the result had none). */
    fun frame(neutral: FloatArray?): Boolean {
        if (tripped) return false
        if (usable(neutral)) {
            missing = 0
            return false
        }
        missing++
        if (missing >= limit) {
            tripped = true
            return true
        }
        return false
    }

    companion object {
        fun usable(neutral: FloatArray?): Boolean =
            neutral != null && neutral.size >= 3 && neutral.all { it.isFinite() && it > 0f }
    }
}
