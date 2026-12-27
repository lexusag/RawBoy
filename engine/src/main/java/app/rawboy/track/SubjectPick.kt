package app.rawboy.track

import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/** A rectangle in fractions of the picture as the viewfinder shows it, phone upright (x right, y down). */
data class Box(val left: Float, val top: Float, val right: Float, val bottom: Float) {
    val width get() = right - left
    val height get() = bottom - top
    val x get() = (left + right) / 2f
    val y get() = (top + bottom) / 2f
    val area get() = max(0f, width) * max(0f, height)

    fun holds(px: Float, py: Float) = px in left..right && py in top..bottom
    fun moved(dx: Float, dy: Float) = Box(left + dx, top + dy, right + dx, bottom + dy)

    /** Larger by [share] of its size on every side. */
    fun grown(share: Float) = Box(left - width * share, top - height * share, right + width * share, bottom + height * share)

    /** How much of both boxes is shared: 1 the same box, 0 apart. */
    fun overlap(o: Box): Float {
        val w = min(right, o.right) - max(left, o.left)
        val h = min(bottom, o.bottom) - max(top, o.top)
        if (w <= 0f || h <= 0f) return 0f
        return w * h / max(1e-6f, area + o.area - w * h)
    }

    /** Turned [degrees] clockwise about the picture's middle, in quarter turns, with the picture. */
    fun turned(degrees: Int): Box = when (Math.floorMod(degrees, 360)) {
        90 -> Box(1f - bottom, left, 1f - top, right)
        180 -> Box(1f - right, 1f - bottom, 1f - left, 1f - top)
        270 -> Box(top, 1f - right, bottom, 1f - left)
        else -> this
    }

    companion object {
        fun around(x: Float, y: Float, width: Float, height: Float) =
            Box(x - width / 2f, y - height / 2f, x + width / 2f, y + height / 2f)
    }
}

/**
 * A person or an animal in the picture. [aim]: the part that is followed: a person's head (from the figure alone only
 * roughly, see [SubjectFinder]), an animal as a whole. [guessed]: the pose didn't show the head, [aim] is only where heads are.
 */
data class Figure(val kind: Kind, val box: Box, val aim: Box, val score: Float = 1f, val guessed: Boolean = false) {
    enum class Kind { PERSON, ANIMAL }

    fun moved(dx: Float, dy: Float) = copy(box = box.moved(dx, dy), aim = aim.moved(dx, dy))
}

/** Which figure a tap means, and which one is the followed one again. The rules follow iOS's SubjectPick.swift. */
object SubjectPick {
    /** A tap this close beside a figure still means it (share of its size). */
    private const val TAP_MARGIN = 0.05f

    /** The figure a tap at ([x], [y]) means: whose head it is on, else the smallest there (a cat on somebody's lap). */
    fun at(x: Float, y: Float, figures: List<Figure>): Figure? {
        val under = figures.filter { it.box.grown(TAP_MARGIN).holds(x, y) || it.aim.holds(x, y) }
        val heads = under.filter { it.kind == Figure.Kind.PERSON && it.aim.holds(x, y) }
        return heads.ifEmpty { under }.minByOrNull { it.box.area }
    }

    /** What the gimbal's trigger means, with no place given: a person before an animal, then the largest and most central. */
    fun main(figures: List<Figure>): Figure? {
        val people = figures.filter { it.kind == Figure.Kind.PERSON }
        return people.ifEmpty { figures }.maxByOrNull { it.box.area * (1f - 0.7f * min(1f, hypot(it.box.x - 0.5f, it.box.y - 0.5f) * 2f)) }
    }

    /**
     * The followed figure [last] among [figures]. [here]: where the picture itself still shows it (the tracker's patch),
     * null while it doesn't: then the figure must be near where it was, and of a like size, so somebody passing in front
     * isn't taken for it. [unseenMs]: how long neither saw it; with several to choose from it takes a moment, and after a
     * longer one the only figure in the picture is taken wherever it is.
     */
    fun again(last: Figure, here: Pair<Float, Float>?, unseenMs: Long, figures: List<Figure>): Figure? {
        val same = figures.filter { it.kind == last.kind }
        if (here != null) {
            return same.filter { it.box.grown(TAP_MARGIN).holds(here.first, here.second) }.maxByOrNull { it.box.overlap(last.box) }
        }
        val reach = max(MIN_REACH, max(last.aim.width, last.aim.height) * 1.5f)
        val near = same.filter {
            val like = it.box.area / max(1e-6f, last.box.area)
            // A face the camera found says nothing yet about the figure's size.
            (last.box == last.aim || like in 1f / LIKE_SIZE..LIKE_SIZE) &&
                (it.box.overlap(last.box) > MIN_OVERLAP || hypot(it.aim.x - last.aim.x, it.aim.y - last.aim.y) < reach)
        }
        if (near.isNotEmpty() && (same.size == 1 || unseenMs >= SURE_MS)) return near.maxByOrNull { it.box.overlap(last.box) }
        return if (unseenMs >= ONLY_ONE_MS) same.singleOrNull() else null
    }

    private const val MIN_REACH = 0.12f
    private const val MIN_OVERLAP = 0.2f
    private const val LIKE_SIZE = 3f
    private const val SURE_MS = 500L
    private const val ONLY_ONE_MS = 1_500L
}
