package app.rawboy.camera.timelapse

import org.json.JSONObject
import java.util.Locale
import kotlin.coroutines.cancellation.CancellationException
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.log2
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

/**
 * The rules of a timelapse series: how many frames it has, what it weighs and how long its clip is, when each frame is due,
 * and how the exposure may follow the light. No Android in here, so the unit tests run it; the camera's side is
 * [IntervalRecorder]. Port of iOS `IntervalPlan.swift`.
 */
enum class IntervalFormat(
    /** What the manifest and the settings call it. */
    val id: String,
    /** What a frame weighs until a series on this phone has shown it ([IntervalSettings.bytesPerFrame]). */
    val typicalBytes: Long,
    val extension: String,
    /** Seconds a frame takes to be captured and written, so an interval no phone keeps up with isn't offered as if it did. */
    val minInterval: Int,
) {
    /** The phone's own finished photo, which every app opens. */
    JPEG("jpeg", 4_000_000, "jpg", 1),

    /** The sensor's own Bayer frame, packed without loss (`DngJxlNative.compress`). */
    RAW("raw", 12_000_000, "dng", 2),
    ;

    /** The sensor's data, not a photo the phone has finished. */
    val isRaw: Boolean get() = this == RAW

    companion object {
        fun byId(id: String?): IntervalFormat? = entries.firstOrNull { it.id == id }
    }
}

/** What a series is exported as. */
enum class SeriesExportKind(
    val id: String,
    /** The finished file's name in the series' package. */
    val fileName: String,
    val mime: String,
) {
    /** 1080p, about half the time. */
    FAST("fast", "clip-1080p.mp4", "video/mp4"),

    /** 4K. */
    FINAL("final", "clip.mp4", "video/mp4"),
    GIF("gif", "clip.gif", "image/gif"),
}

/**
 * How long an export takes: seconds a frame, as the last export of the same sort went on this phone. Before the first one only
 * a guess, and a warm phone is slower.
 */
class SeriesPace(private val read: (String) -> Float?, private val write: (String, Float) -> Unit) {
    private fun name(format: IntervalFormat, kind: SeriesExportKind) = "series.pace.${format.id}.${kind.id}"

    fun perFrame(format: IntervalFormat, kind: SeriesExportKind): Double {
        read(name(format, kind))?.takeIf { it.isFinite() && it > 0 }?.let { return it.toDouble() }
        return when {
            kind == SeriesExportKind.FINAL -> if (format.isRaw) 0.9 else 0.5
            else -> if (format.isRaw) 0.7 else 0.3
        }
    }

    fun seconds(format: IntervalFormat, kind: SeriesExportKind, frames: Int): Int = ceil(perFrame(format, kind) * max(0, frames)).toInt()

    /** An export of [frames] took [seconds], waits left out. A long one counts for more than a short one: it shows the phone warm. */
    fun learn(format: IntervalFormat, kind: SeriesExportKind, frames: Int, seconds: Double) {
        if (frames < ENOUGH || seconds <= 0) return
        val weight = min(1.0, frames / 600.0)
        write(name(format, kind), (perFrame(format, kind) * (1 - weight) + seconds / frames * weight).toFloat())
    }

    companion object {
        /** Frames an export needs to say anything: the first ones wait for the shaders. */
        const val ENOUGH = 60
    }
}

/** What the person chose for the next series; remembered between launches. */
data class IntervalSettings(
    /** Seconds between frames. */
    val interval: Int = 5,
    /** Seconds the series runs, 0 = until stopped. */
    val total: Int = 5 * 3600,
    val format: IntervalFormat = IntervalFormat.RAW,
    /**
     * The camera adds light as it gets dark ([ExposureRamp]). Off: the exposure stays as it was at the start. Asked for before
     * each series and never remembered.
     */
    val smooth: Boolean = false,
    /** What frames of each format weighed in the last series here. */
    val frameBytes: Map<IntervalFormat, Long> = emptyMap(),
) {
    /** Never under the usual size: a series shot in the dark weighs half of one in daylight, which has to fit too. */
    fun bytesPerFrame(f: IntervalFormat): Long = max(f.typicalBytes, frameBytes[f] ?: 0)

    /** The interval in use: never shorter than the format can be written. */
    val step: Int get() = max(interval, format.minInterval)

    val endless: Boolean get() = total == 0

    /** Frames of the whole series; null when it runs until stopped. */
    val frames: Int? get() = if (endless) null else max(1, total / step)

    /** Frames of the whole series in [f]; for an endless one, of an hour of it. */
    fun frameCount(f: IntervalFormat): Int = max(1, (if (endless) 3600 else total) / max(interval, f.minInterval))

    /** What those frames weigh. */
    fun bytes(f: IntervalFormat): Long = frameCount(f) * bytesPerFrame(f)

    fun toJson(): JSONObject = JSONObject().put("interval", interval).put("total", total).put("format", format.id)
        .put("frameBytes", JSONObject().also { o -> frameBytes.forEach { (f, b) -> o.put(f.id, b) } })

    companion object {
        val INTERVALS = listOf(1, 2, 5, 10, 30, 60)

        /** Lengths in seconds; 0 = until stopped. */
        val TOTALS = listOf(30 * 60, 3600, 2 * 3600, 5 * 3600, 0)

        /** What was stored, anything unknown at its default. */
        fun parse(text: String?): IntervalSettings {
            val def = IntervalSettings()
            val o = text?.let { runCatching { JSONObject(it) }.getOrNull() } ?: return def
            val sizes = o.optJSONObject("frameBytes")
            return IntervalSettings(
                interval = o.optInt("interval").takeIf { it in INTERVALS } ?: def.interval,
                total = o.optInt("total", -1).takeIf { it in TOTALS } ?: def.total,
                format = IntervalFormat.byId(o.optString("format")) ?: def.format,
                frameBytes = IntervalFormat.entries.mapNotNull { f -> sizes?.optLong(f.id)?.takeIf { it > 0 }?.let { f to it } }.toMap(),
            )
        }
    }
}

/** Free space rules of a series: refuse to start with less than the floor, stop before the phone has none left. */
object TimelapseLimits {
    const val FREE_FLOOR = 1_000_000_000L
}

/** What a series comes to: frames, clip length and room. */
object IntervalForecast {
    /** Frames per second of the finished clip until the editor says otherwise. */
    const val CLIP_FPS = 30

    /** Whole seconds of a clip of [frames]. */
    fun clipSeconds(frames: Int, fps: Int = CLIP_FPS): Int = frames / max(1, fps)

    /** Frames that fit above the space the app leaves free. */
    fun framesThatFit(freeBytes: Long, bytesPerFrame: Long): Int =
        (max(0, freeBytes - TimelapseLimits.FREE_FLOOR) / max(1, bytesPerFrame)).coerceAtMost(Int.MAX_VALUE.toLong()).toInt()

    /** Bytes that are missing for [bytes] more above the space the app leaves free; 0 = they fit. */
    fun missing(bytes: Long, freeBytes: Long): Long = max(0, bytes + TimelapseLimits.FREE_FLOOR - freeBytes)

    /** "2:00", "1:05:00". */
    fun clock(seconds: Int): String {
        val s = max(0, seconds)
        return if (s >= 3600) "%d:%02d:%02d".format(Locale.ROOT, s / 3600, s / 60 % 60, s % 60) else "%d:%02d".format(Locale.ROOT, s / 60, s % 60)
    }
}

/**
 * When frames are due. Every frame has its slot at start + n x interval, counted from the start and not from the frame
 * before, so a long series doesn't drift; a slot the camera was still busy in is skipped and not made up for.
 */
class IntervalClock(
    val interval: Double,
    /** Slots of the series, null = until stopped. */
    val slots: Int?,
) {
    fun time(slot: Int): Double = slot * interval

    /** The next slot to shoot [elapsed] seconds in, after [last] was shot (-1 = none yet); null once the series is over. */
    fun next(last: Int, elapsed: Double): Int? {
        // A slot is still good shortly after its time; the first one is due at once.
        val due = ceil((elapsed - GRACE * interval) / interval).toInt()
        val slot = max(last + 1, due)
        return if (slots != null && slot >= slots) null else slot
    }

    companion object {
        /** How late a frame may be, as a share of the interval, before its slot is given up. */
        const val GRACE = 0.35
    }
}

/**
 * Smooth exposure: the camera follows the light in steps too small to see. What it aims for ([targetEv], over the exposure at
 * the start) moves slowly and evenly; the shutter and ISO the phone really applied differ a little, and that rest is what the
 * develop takes out of each frame ([correctionEv]). The aim itself is never taken out: that would make the sunset dark again.
 */
class ExposureRamp(val start: Exposure, isoRange: ClosedRange<Double>, secondsRange: ClosedRange<Double>, interval: Double) {
    data class Exposure(val seconds: Double, val iso: Double) {
        val gain: Double get() = seconds * iso
    }

    private val isoRange = min(isoRange.start, start.iso)..max(isoRange.endInclusive, start.iso)

    /** Up to the longest shutter the ramp uses: motion between frames shouldn't smear, and the frame has to fit in its interval. */
    private val secondsRange = min(secondsRange.start, start.seconds)..
        max(start.seconds, minOf(secondsRange.endInclusive, LONGEST_SHUTTER, interval * 0.4))

    /** The largest change per frame, in EV. */
    val maxStep: Double = min(max(interval * EV_PER_SECOND, 0.015), 1.0 / 3)

    /** The metering's offset at the start: a series set darker on purpose stays that much darker. */
    private var home: Double? = null

    /** The light's change, averaged over a few frames, so a cloud or a passer-by doesn't move the exposure. */
    private var wanted = 0.0

    /** EV over the start the series aims for now. */
    var targetEv = 0.0
        private set

    /** One frame on: [offset] is how much brighter (+) or darker (-) the scene meters now than the camera's own aim, EV. */
    fun advance(offset: Double): Exposure {
        if (!offset.isFinite()) return exposure
        val h = home ?: run {
            home = offset
            return exposure
        }
        // The light over the start's: what the metering is off by, on top of what the ramp has added already.
        val light = targetEv - (offset - h)
        wanted += (light - wanted) * SMOOTHING
        val change = wanted - targetEv
        if (abs(change) > DEAD_BAND) targetEv += change.coerceIn(-maxStep, maxStep)
        val low = log2(isoRange.start * secondsRange.start / start.gain)
        val high = log2(isoRange.endInclusive * secondsRange.endInclusive / start.gain)
        targetEv = targetEv.coerceIn(low, high)
        return exposure
    }

    /** The shutter and ISO for the aim: darker light lengthens the shutter first, then raises the ISO; brighter light the other way. */
    val exposure: Exposure
        get() {
            val ratio = 2.0.pow(targetEv)
            if (ratio >= 1) {
                val seconds = min(start.seconds * ratio, secondsRange.endInclusive)
                return Exposure(seconds, (start.gain * ratio / seconds).coerceIn(isoRange))
            }
            val iso = max(start.iso * ratio, isoRange.start)
            return Exposure((start.gain * ratio / iso).coerceIn(secondsRange), iso)
        }

    companion object {
        /** Light falls at up to about one EV in 100 s after sunset near the equator; faster than this is a lamp going out. */
        const val EV_PER_SECOND = 0.012

        /** Changes smaller than this are noise of the metering. */
        const val DEAD_BAND = 0.04
        const val SMOOTHING = 0.25
        const val LONGEST_SHUTTER = 0.5

        /** EV the develop adds to a frame taken at [applied] so that it is exactly as bright as the ramp aimed for. */
        fun correctionEv(targetEv: Double, applied: Exposure, start: Exposure): Double =
            if (applied.gain <= 0 || start.gain <= 0) 0.0 else targetEv - log2(applied.gain / start.gain)
    }
}

/** Why a series ended. The frames taken are kept whatever it was. */
enum class IntervalEnd(val id: String) {
    /** All planned frames, or an endless one stopped by hand. */
    DONE("done"),
    STOPPED("stopped"),
    SPACE("space"),
    HEAT("heat"),
    BATTERY("battery"),

    /** The app was left or closed, or something else took the camera. */
    INTERRUPTED("interrupted"),
    ;

    /** The tile says "412 / 3600, interrupted" then. */
    val isEarly: Boolean get() = this != DONE

    companion object {
        fun byId(id: String?): IntervalEnd? = entries.firstOrNull { it.id == id }
    }
}

/** A line of `frames.jsonl`, written after its frame: the slot, when it was taken, and the light the ramp aimed for and got. */
data class IntervalFrame(
    /** The frame's file: `%05d.dng` (or .jpg). */
    val n: Int,
    /** Seconds from the start. */
    val t: Double,
    /** What the develop adds to this frame, EV ([ExposureRamp.correctionEv]); 0 without smooth exposure. */
    val ev: Double,
    /** How light the phone made a finished photo, log2; null for a raw. */
    val light: Double? = null,
    val bytes: Long? = null,
) {
    fun toJson(): JSONObject = JSONObject().put("n", n).put("t", t).put("ev", ev).also { o ->
        light?.takeIf { it.isFinite() }?.let { o.put("light", it) }
        bytes?.let { o.put("bytes", it) }
    }

    companion object {
        fun fileName(n: Int, format: IntervalFormat = IntervalFormat.RAW): String = "%05d.".format(Locale.ROOT, n) + format.extension

        /** The number in a frame's file name; null when it isn't one of ours. */
        fun numberOf(fileName: String): Int? = fileName.substringBeforeLast('.').toIntOrNull()

        /** Null for a line cut short by a crash. */
        fun parse(line: String): IntervalFrame? = runCatching {
            val o = JSONObject(line)
            IntervalFrame(
                n = o.getInt("n"),
                t = o.getDouble("t"),
                ev = o.getDouble("ev"),
                light = if (o.has("light")) o.getDouble("light") else null,
                bytes = if (o.has("bytes")) o.getLong("bytes") else null,
            )
        }.getOrNull()
    }
}

/**
 * Evens out a series of finished photos: at the same ISO and shutter the phone makes one or another a little lighter, which
 * blinks in a clip. Each frame is brought to the median of its neighbours, so a sunset stays and so does a lamp switched on:
 * both last.
 */
object SeriesLevel {
    /** Neighbours on each side: half a second of the clip. */
    private const val REACH = 15

    /** A bigger difference is light that was there, not the phone's doing. */
    private const val LIMIT = 0.4

    /** EV to add to each frame that was measured, by its number, on top of its own `ev`. */
    fun corrections(log: Map<Int, IntervalFrame>): Map<Int, Double> {
        val frames = log.values.filter { it.light?.isFinite() == true }.sortedBy { it.n }
        // As the develop shows them, the ramp's own correction included.
        val light = frames.map { it.light!! + it.ev }
        val out = HashMap<Int, Double>()
        for (i in light.indices) {
            // As many on both sides, so that a slow change isn't pulled to one of them at the ends.
            val side = minOf(REACH, i, light.size - 1 - i)
            // The very ends have too few of their own: the nearest full neighbourhood of 5 decides.
            val around = if (side >= 2) light.subList(i - side, i + side + 1) else if (i < 2) light.take(5) else light.takeLast(5)
            val d = around.sorted()[around.size / 2] - light[i]
            if (abs(d) <= LIMIT) out[frames[i].n] = d
        }
        return out
    }
}

/**
 * A frame of a series that can't be read doesn't fail its export: the picture before it stands in, so the clip keeps its
 * length. Frames lost before the first readable one are owed to that one. Several in a row, or more than a small share, mean
 * something else is wrong: the export fails with what that frame said.
 */
class SeriesGaps<P : Any>(frames: Int) {
    private val limit = max(5, frames / 20)
    var missing = 0
        private set
    private var run = 0
    private var owed = 0
    private var last: P? = null
    private var failure: Throwable? = null

    /** What to write for the next frame, given its [picture] or why there is none: nothing while none has been read yet. */
    fun next(picture: Result<P>): List<P> {
        picture.onSuccess { made ->
            val times = owed + 1
            owed = 0
            run = 0
            last = made
            return List(times) { made }
        }
        val error = picture.exceptionOrNull()!!
        if (error is CancellationException) throw error
        failure = error
        missing++
        run++
        if (run > IN_A_ROW || missing > limit) throw error
        last?.let { return listOf(it) }
        owed++
        return emptyList()
    }

    /** Throws when not one frame could be read. */
    fun end() {
        if (last == null) failure?.let { throw it }
    }

    companion object {
        const val IN_A_ROW = 5
    }
}

/** Which frames of a clip a GIF takes: a GIF is small and short, or it runs into the hundreds of MB. */
object SeriesGif {
    const val WIDTH = 480
    const val FPS = 12
    const val MAX_SECONDS = 30

    /** How many frames of a clip of [count] frames at [fps] a GIF takes. */
    fun frames(count: Int, fps: Int): Int = min(MAX_SECONDS * FPS, max(1, (count / step(fps)).toInt()))

    /** The frames it takes out of the [clip]. */
    fun pick(clip: List<Int>, fps: Int): List<Int> =
        if (clip.isEmpty()) clip else List(frames(clip.size, fps)) { clip[min(clip.size - 1, (it * step(fps)).toInt())] }

    private fun step(fps: Int) = max(1.0, fps.toDouble() / FPS)
}

/** A clip's size: [width] x [height] of the frame after its crop, brought within [short] x [long] px; even, as encoders want it. */
fun clipSize(width: Int, height: Int, short: Int, long: Int): Pair<Int, Int> {
    val scale = minOf(1.0, short.toDouble() / min(width, height), long.toDouble() / max(width, height))
    fun even(v: Int) = max(2, floor(v * scale / 2 + 1e-6).toInt() * 2)
    return even(width) to even(height)
}
