package app.rawboy.camera.capture

import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.roundToInt

/**
 * The geometry of the manual dial (port of iOS `DialMath.swift`): a pointer that stays put and a row of ticks, one per
 * step, that moves under it with the finger. A position is in steps (EV thirds, a stop's index, hundreds of kelvin) and
 * may lie between two while a finger holds the scale. Pure, so the rules are tested without a screen.
 */
object DialMath {
    fun clamp(position: Float, range: IntRange): Float = position.coerceIn(range.first.toFloat(), range.last.toFloat())

    /** Pixels from the pointer to step [index]'s tick with the pointer at [position], towards higher values (to the right). */
    fun offset(index: Int, position: Float, spacing: Float): Float = (index - position) * spacing

    /**
     * The position after the finger moved the ticks by [travel] pixels towards lower values (left): the ticks follow the
     * finger, so the value under the pointer goes the other way.
     */
    fun position(start: Float, travel: Float, spacing: Float, range: IntRange): Float =
        clamp(start + travel / spacing.coerceAtLeast(1f), range)

    /** The step a position stands for: the nearest one. */
    fun snap(position: Float, range: IntRange): Int = clamp(position, range).roundToInt()

    /** The steps whose ticks lie within [reach] pixels of the pointer; null when none does. */
    fun visible(position: Float, spacing: Float, reach: Float, range: IntRange): IntRange? {
        val span = reach / spacing.coerceAtLeast(1f)
        val low = maxOf(range.first, ceil(position - span).toInt())
        val high = minOf(range.last, floor(position + span).toInt())
        return if (low <= high) low..high else null
    }

    // The quick values under the dial (a tap jumps to one).
    val ISO_PRESETS = listOf(100, 200, 400, 800, 1600, 3200)

    /** The shutter's as divisors of a second. */
    val SHUTTER_PRESETS = listOf(1000, 500, 250, 125, 60, 30)

    /** RAW video's shutter values, as angles of the frame (the longest, 360°, is a whole frame). */
    val VIDEO_ANGLE_PRESETS = listOf(45, 90, 180, 360)
    val KELVIN_PRESETS = listOf(3200, 4000, 5000, 5600, 6500)
    val EV_PRESETS = listOf(-2, -1, 0, 1, 2)

    /** The presets as steps of a scale, without those [range] doesn't reach: [step] gives a preset's step. */
    fun presets(values: List<Int>, range: IntRange, step: (Int) -> Int?): List<Int> =
        values.mapNotNull(step).filter { it in range }
}

/** The values of the manual panel, in the order they stand in it. */
enum class ManualControl {
    ISO, SHUTTER, WB, EV,

    /** The photo's shape, with the grid and the level at its ends. Not an exposure value: it never counts as set by hand. */
    FRAME;

    companion object {
        /**
         * Video from the ISP ([video]) has no ISO and shutter; RAW video has them, as photo mode. A video's FRAME has the grid
         * and the level, no shapes.
         */
        fun offered(video: Boolean): List<ManualControl> = if (video) listOf(WB, EV, FRAME) else entries

        /** The highlighted one: the selected value, or EV where it isn't offered. */
        fun current(selected: ManualControl, video: Boolean): ManualControl =
            if (selected in offered(video)) selected else EV

        /** A tap on a name: on the highlighted one it goes back to auto (EV to 0, the shape to the whole frame); on another it only selects. */
        fun tapReturnsToAuto(tapped: ManualControl, selected: ManualControl, video: Boolean): Boolean =
            tapped == current(selected, video)
    }
}
