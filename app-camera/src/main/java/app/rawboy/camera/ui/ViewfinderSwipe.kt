package app.rawboy.camera.ui

import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.roundToInt

/**
 * The viewfinder's drag: its direction locks after the first [LOCK_DISTANCE_DP], sideways steps the film, up or down
 * steps Exposure in thirds (port of iOS `ViewfinderSwipe` + `DialMath`, same numbers). Pure, so the rules are tested
 * without a screen. Translations are in screen coordinates (see [screenTranslation]), in dp unless noted.
 */
object ViewfinderSwipe {
    enum class Axis { HORIZONTAL, VERTICAL }

    /** The haptic for a step: a light click, a stronger one on reaching or passing EV 0. */
    enum class Tick { NONE, LIGHT, STRONG }

    /** Travel after which the direction is fixed. */
    const val LOCK_DISTANCE_DP = 16f

    /** Vertical travel for one third-stop step, which is also the distance between the ruler's ticks. */
    const val DP_PER_STEP = 28f

    /** null until the finger has moved [lockDistance]. A diagonal counts as sideways, which changes nothing by itself. */
    fun axis(dx: Float, dy: Float, lockDistance: Float = LOCK_DISTANCE_DP): Axis? {
        if (hypot(dx, dy) < lockDistance) return null
        return if (abs(dy) > abs(dx)) Axis.VERTICAL else Axis.HORIZONTAL
    }

    /**
     * A drag measured in the upright-portrait viewfinder coordinates (inside [turned]) as the user sees it on the
     * screen, for a picture turned by [turns] clockwise quarter turns.
     */
    fun screenTranslation(dx: Float, dy: Float, turns: Int): Pair<Float, Float> = when (((turns % 4) + 4) % 4) {
        0 -> dx to dy
        1 -> -dy to dx
        2 -> -dx to -dy
        else -> dy to -dx
    }

    /** The click for a change from [old] to [new]; [detent] is EV 0, strong when reached or passed. */
    fun tick(old: Int, new: Int, detent: Int?): Tick {
        if (old == new) return Tick.NONE
        if (detent != null && old != detent && (old - detent) * (new - detent) <= 0) return Tick.STRONG
        return Tick.LIGHT
    }

    fun clamp(position: Float, range: IntRange): Float =
        position.coerceIn(range.first.toFloat(), range.last.toFloat())

    /**
     * The ruler's position after the finger moved [travel] down the screen since the lock: the ticks follow the
     * finger, so up brings higher values (brighter) under the fixed mark.
     */
    fun position(start: Float, travel: Float, spacing: Float, range: IntRange): Float =
        clamp(start - travel / spacing.coerceAtLeast(1f), range)

    /** The step a position stands for: the nearest one. */
    fun snap(position: Float, range: IntRange): Int = clamp(position, range).roundToInt()

    /** Distance from the mark to step [index]'s tick, downwards (higher values wait below). */
    fun offset(index: Int, position: Float, spacing: Float): Float = (index - position) * spacing

    /** The steps whose ticks lie within [reach] of the mark; null when none does. */
    fun visible(position: Float, spacing: Float, reach: Float, range: IntRange): IntRange? {
        val span = reach / spacing.coerceAtLeast(1f)
        val low = maxOf(range.first, ceil(position - span).toInt())
        val high = minOf(range.last, floor(position + span).toInt())
        return if (low <= high) low..high else null
    }
}
