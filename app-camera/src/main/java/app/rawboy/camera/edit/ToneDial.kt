package app.rawboy.camera.edit

import app.rawboy.develop.CurvePoint
import app.rawboy.develop.LevelsSetting
import app.rawboy.develop.Tone
import app.rawboy.develop.ToneChannel
import app.rawboy.develop.ToneCurves
import java.util.Locale
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.log2
import kotlin.math.max
import kotlin.math.pow
import kotlin.math.roundToInt

/** What is open of Levels and Curve; [BASIC]: neither. */
enum class LightSection { BASIC, LEVELS, CURVE }

/** A value of Levels or of a curve's point: 0..255 as in other editors, the middle of the levels as a gamma. Pure, as [EditDial]. Port of iOS `ToneDial.swift`. */
enum class ToneDial(
    /** English; the screen translates it. */
    val title: String,
) : RulerScale {
    BLACK("Black"),
    MID("Mid"),
    WHITE("White"),
    OUT_BLACK("Out black"),
    OUT_WHITE("Out white"),
    INPUT("Input"),
    OUTPUT("Output");

    // ---- Levels ----

    fun value(l: LevelsSetting): Float = when (this) {
        BLACK -> l.black
        MID -> l.mid
        WHITE -> l.white
        OUT_BLACK -> l.outBlack
        OUT_WHITE -> l.outWhite
        INPUT, OUTPUT -> 0f
    }

    val home: Float get() = value(LevelsSetting.NONE)

    fun range(l: LevelsSetting): ClosedFloatingPointRange<Float> = when (this) {
        BLACK -> 0f..(l.white - LevelsSetting.MIN_GAP)
        WHITE -> (l.black + LevelsSetting.MIN_GAP)..255f
        MID -> LevelsSetting.MID_RANGE
        OUT_BLACK -> 0f..l.outWhite
        OUT_WHITE -> l.outBlack..255f
        INPUT, OUTPUT -> 0f..255f
    }

    /** [stepped] false keeps what lies between two steps, for the picture under a finger ([EditDial.set]). */
    fun set(v: Float, l: LevelsSetting, stepped: Boolean = true): LevelsSetting {
        val to = (if (stepped) snapped(v) else v).coerceIn(range(l))
        return when (this) {
            BLACK -> l.copy(black = to)
            MID -> l.copy(mid = to)
            WHITE -> l.copy(white = to)
            OUT_BLACK -> l.copy(outBlack = to)
            OUT_WHITE -> l.copy(outWhite = to)
            INPUT, OUTPUT -> l
        }
    }

    // ---- A curve's point ----

    fun value(p: CurvePoint, unit: CurveUnit = CurveUnit.BYTE): Float = whole(unit.shown(if (this == INPUT) p.x else p.y))

    fun range(points: List<CurvePoint>, i: Int, unit: CurveUnit = CurveUnit.BYTE): ClosedFloatingPointRange<Float> {
        if (this != INPUT) return unit.shown(0f)..unit.shown(1f)
        // Grey stays grey's: only what comes out for it can move.
        if (unit == CurveUnit.SIGNED && points[i].x == Tone.GREY) return 0f..0f
        val lo = if (i > 0) points[i - 1].x + ToneCurves.MIN_GAP else 0f
        val hi = if (i < points.size - 1) points[i + 1].x - ToneCurves.MIN_GAP else 1f
        val low = ceil(unit.shown(lo))
        return low..max(floor(unit.shown(hi)), low)
    }

    fun set(v: Float, points: List<CurvePoint>, i: Int, stepped: Boolean = true, unit: CurveUnit = CurveUnit.BYTE): List<CurvePoint> {
        val to = unit.place(if (stepped) snapped(v) else v)
        if (this == OUTPUT) return ToneCurves.move(points, i, points[i].x, to)
        return if (unit == CurveUnit.SIGNED && points[i].x == Tone.GREY) points else ToneCurves.move(points, i, to, points[i].y)
    }

    // ---- The ruler ----

    fun snapped(v: Float): Float = if (this == MID) Math.round(v * 100f) / 100f else whole(v)

    override val nudge: Float get() = if (this == MID) 0.05f else 5f

    override fun text(v: Float, turning: Boolean): String = text(v, turning, CurveUnit.BYTE)

    fun text(v: Float, turning: Boolean, unit: CurveUnit): String {
        if (this == MID) return String.format(Locale.ROOT, "%.2f", v)
        val t = unit.text(v.roundToInt())
        // As wide with one digit as with three: see EditDial.text.
        return if (turning) t.padStart(3, EditDial.FIGURE_SPACE) else t
    }

    override fun dragged(start: Float, travel: Float, range: ClosedFloatingPointRange<Float>): Float = dragged(start, travel, range, CurveUnit.BYTE)

    fun dragged(start: Float, travel: Float, range: ClosedFloatingPointRange<Float>, unit: CurveUnit): Float =
        (if (this == MID) start * 2f.pow(travel / OCTAVE) else start + travel / EditDial.MAJOR_SPACING * unit.major).coerceIn(range)

    override fun ticks(v: Float, reach: Float, range: ClosedFloatingPointRange<Float>): List<Tick> = ticks(v, reach, range, CurveUnit.BYTE)

    fun ticks(v: Float, reach: Float, range: ClosedFloatingPointRange<Float>, unit: CurveUnit): List<Tick> {
        if (this != MID) return EditDial.evenTicks(v, reach, range, unit.major) { unit.text(it * unit.major.toInt()) }
        val out = ArrayList<Tick>()
        fun add(x: Float, label: String?) {
            if (abs(x) <= reach) out += Tick(x, label)
        }
        fun place(g: Float) = log2(g / v) * OCTAVE
        for ((i, g) in GAMMAS.withIndex()) {
            add(place(g), if (g == g.roundToInt().toFloat()) g.toInt().toString() else g.toString())
            val next = GAMMAS.getOrNull(i + 1) ?: break
            val gap = (place(next) - place(g)) / EditDial.TICKS_PER_MAJOR
            for (n in 1 until EditDial.TICKS_PER_MAJOR) add(place(g) + gap * n, null)
        }
        return out
    }

    companion object {
        val LEVELS = listOf(BLACK, MID, WHITE, OUT_BLACK, OUT_WHITE)
        val CURVE = listOf(INPUT, OUTPUT)

        /** Dp the middle's gamma takes to double: equal steps look about equal that way. */
        private const val OCTAVE = 120f
        private val GAMMAS = floatArrayOf(0.1f, 0.15f, 0.2f, 0.3f, 0.4f, 0.5f, 0.7f, 1f, 1.4f, 2f, 3f, 4f, 6f, 9f)

        private fun whole(v: Float): Float = v.roundToInt().toFloat()
    }
}

/** The numbers a curve's 0..1 is shown as: 0..255, OKLab's lightness as 0..100, its a and b as -100..100 with grey at 0. */
enum class CurveUnit {
    BYTE, PERCENT, SIGNED;

    fun shown(x: Float): Float = when (this) {
        BYTE -> x * 255f
        PERCENT -> x * 100f
        SIGNED -> (x - Tone.GREY) * 200f
    }

    fun place(v: Float): Float = when (this) {
        BYTE -> v / 255f
        PERCENT -> v / 100f
        SIGNED -> v / 200f + Tone.GREY
    }

    /** Between two numbers of the ruler. */
    val major: Float get() = if (this == BYTE) 10f else 5f

    fun text(v: Int): String = if (this == SIGNED && v != 0) (if (v < 0) EditDial.MINUS else "+") + abs(v) else v.toString()

    companion object {
        fun of(c: ToneChannel, lab: Boolean): CurveUnit = if (!lab) BYTE else if (c.isColor) SIGNED else PERCENT
    }
}

/** The ruler of a value of the curve in its numbers. */
data class CurveScale(val dial: ToneDial, val unit: CurveUnit) : RulerScale {
    override val nudge: Float get() = dial.nudge
    override fun text(v: Float, turning: Boolean): String = dial.text(v, turning, unit)
    override fun ticks(v: Float, reach: Float, range: ClosedFloatingPointRange<Float>): List<Tick> = dial.ticks(v, reach, range, unit)
    override fun dragged(start: Float, travel: Float, range: ClosedFloatingPointRange<Float>): Float = dial.dragged(start, travel, range, unit)
}

/**
 * What the graph shows of a curve. Everyday colours crowd around grey, so that of a and b starts out enlarged around it. Fractions
 * of the graph on one side, of the curve on the other.
 */
data class CurveWindow(val zoom: Float) {
    fun seen(v: Float): Float = if (zoom == 1f) v else (v - Tone.GREY) * zoom + Tone.GREY
    fun at(s: Float): Float = if (zoom == 1f) s else (s - Tone.GREY) / zoom + Tone.GREY
    fun shows(v: Float): Boolean = seen(v) in -0.001f..1.001f

    /** The nearest value in sight. */
    fun kept(v: Float): Float = v.coerceIn(at(0f), at(1f))

    /** The bins of a histogram in sight, whose middle one is grey's. */
    fun bins(all: IntArray): IntArray {
        if (zoom == 1f) return all
        val middle = all.size / 2
        val reach = (middle / zoom).toInt()
        return all.copyOfRange(middle - reach, middle + reach + 1)
    }

    companion object {
        val WHOLE = CurveWindow(1f)
        val NEAR = CurveWindow(2.5f)
    }
}

/** Where things stand on the graph over the photo, and what a finger there means. Fractions of the graph, y upwards. Pure. */
object ToneTouch {
    /** How near a finger has to come, in dp. */
    const val REACH = 28f

    sealed interface Grab {
        data class Point(val index: Int) : Grab

        /** On the curve between points: a new one belongs there. */
        data object Line : Grab
    }

    fun curve(points: List<CurvePoint>, x: Float, y: Float, width: Float, height: Float): Grab? {
        val i = ToneCurves.nearest(points, x, y, REACH / width, height / width)
        if (i >= 0) return Grab.Point(i)
        if (x <= points.first().x || x >= points.last().x) return null
        // Near the line, not only straight above or below it: a steep curve passes close by at the side.
        var d = -REACH
        while (d <= REACH) {
            val at = x + d / width
            if (at in 0f..1f && hypot(d, (ToneCurves.evaluate(points, at) - y) * height) <= REACH) return Grab.Line
            d += 4f
        }
        return null
    }

    /** The handle of Levels at a touch: the outputs stand above the histogram, the inputs under it, and between them is the photo's. */
    fun levels(l: LevelsSetting, x: Float, y: Float, width: Float): ToneDial? {
        val all = when {
            y > 0.7f -> listOf(ToneDial.OUT_BLACK to l.outBlack, ToneDial.OUT_WHITE to l.outWhite)
            y < 0.36f -> listOf(ToneDial.BLACK to l.black, ToneDial.MID to l.middle, ToneDial.WHITE to l.white)
            else -> return null
        }
        val (dial, at) = all.map { (d, v) -> d to abs(v / 255f - x) * width }.minBy { it.second }
        return dial.takeIf { at <= REACH * 1.4f }
    }
}
