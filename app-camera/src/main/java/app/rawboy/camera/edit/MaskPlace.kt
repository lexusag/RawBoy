package app.rawboy.camera.edit

import app.rawboy.develop.MaskLayer
import app.rawboy.develop.Masks
import app.rawboy.gl.ZoomMath
import app.rawboy.lens.LensTransform
import kotlin.math.atan2
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/** Where the photo's image lies in the editor's view: masks are kept in the image, fingers and outlines are on the screen (pixels). Port of iOS `MaskPlace.swift`. */
internal class MaskPlace private constructor(
    val lens: LensTransform,
    private val left: Double,
    private val top: Double,
    private val shownWidth: Double,
    private val shownHeight: Double,
    /** How many times larger than the whole photo it is shown. */
    val zoom: Double,
    private val view: Vec,
) {
    val math = MaskMath(lens.width.toDouble(), lens.height.toDouble())

    /** Screen pixels of one pixel of the finished photo. */
    val scale: Double = shownWidth / lens.outputWidth

    fun image(p: Vec): Vec = lens.source((p.x - left) / scale, (p.y - top) / scale).let { Vec(it[0], it[1]) }
    fun screen(p: Vec): Vec = lens.output(p.x, p.y).let { Vec(left + it[0] * scale, top + it[1] * scale) }

    /** The same in fractions of the image, as healed spots and faces are kept. */
    fun fraction(p: Vec): Vec = image(p).let { Vec((it.x / math.width).coerceIn(0.0, 1.0), (it.y / math.height).coerceIn(0.0, 1.0)) }
    fun screenOf(x: Double, y: Double): Vec = screen(Vec(x * math.width, y * math.height))

    /** The place in fractions of the finished picture. */
    fun output(p: Vec): Vec = Vec((p.x - left) / shownWidth, (p.y - top) / shownHeight)

    /** On the photo, not beside it. */
    fun holds(p: Vec): Boolean = p.x >= left && p.y >= top && p.x <= left + shownWidth && p.y <= top + shownHeight

    /** The part of the photo that is on screen. */
    private val low = Vec(max(left, 0.0), max(top, 0.0))
    private val high = Vec(min(left + shownWidth, view.x), min(top + shownHeight, view.y))
    val middle: Vec get() = (low + high) / 2.0

    /** The corners of what is on screen, in the image: a gradient's lines go from edge to edge. */
    val corners: List<Vec> by lazy { listOf(low, Vec(high.x, low.y), high, Vec(low.x, high.y)).map(::image) }

    /** Sky and ground start at their own side of what is on screen, the full effect outwards; the others in the middle. */
    fun new(way: LayerWay, name: String): MaskLayer = when (way) {
        LayerWay.SKY -> new(way.kind, name, -SIDE, up = true)
        LayerWay.GROUND -> new(way.kind, name, SIDE)
        else -> new(way.kind, name)
    }

    /** A new mask on what is on screen, upright there: [at] heights below its middle, or turned over ([up]). */
    private fun new(kind: LayerKind, name: String, at: Double = 0.0, up: Boolean = false): MaskLayer {
        val x = middle.x
        val way = image(Vec(x, high.y)) - image(Vec(x, low.y))
        val length = max(way.length, 1.0)
        return math.new(kind, name, image(middle) + way * at, length, way / (if (up) -length else length))
    }

    /** Whether a gradient works on the upper side of the photo as it is seen; null for other masks. */
    fun worksAbove(l: MaskLayer): Boolean? = math.line(l)?.let { (screen(it.end).y > screen(it.start).y) != l.invert }

    /** Screen pixels of a brush's radius (long sides of the image) at a place of the image. */
    fun radius(r: Float, at: Vec): Double = (screen(at + Vec((if (at.x < math.width / 2) r else -r) * math.long, 0.0)) - screen(at)).length

    /** [p], kept so far inside what is on screen that a whole handle shows. */
    fun inside(p: Vec, unit: Double): Vec {
        val m = 22 * unit
        fun kept(v: Double, lo: Double, hi: Double) = if (hi - lo < 2 * m) (lo + hi) / 2 else v.coerceIn(lo + m, hi - m)
        return Vec(kept(p.x, low.x, high.x), kept(p.y, low.y, high.y))
    }

    fun isSeen(p: Vec): Boolean = p.x >= low.x - 1 && p.x <= high.x + 1 && p.y >= low.y - 1 && p.y <= high.y + 1

    class Handle(val grip: MaskGrip, val at: Vec)

    /** What a finger can take hold of, on the screen; [unit]: pixels of a dp. A handle of an edge beyond the photo waits at the photo's edge. */
    fun handles(l: MaskLayer, unit: Double): List<Handle> = ends(l, unit).map { Handle(it.grip, inside(it.at, unit)) }

    private fun ends(l: MaskLayer, unit: Double): List<Handle> {
        if (LayerKind.of(l) == LayerKind.WHOLE) return emptyList()
        math.ellipse(l)?.let { e ->
            val c = screen(e.centre)
            val sides = listOf(e.at(1.0, 0.0), e.at(0.0, 1.0), e.at(-1.0, 0.0), e.at(0.0, -1.0)).map(::screen)
            // Around something small, a face in a group, they all stand outside it, or they would hide it.
            val small = sides.any { (it - c).length < 44 * unit }
            fun off(p: Vec, by: Double) = p + (p - c) / max((p - c).length, 1.0) * (by * unit)
            // Out from the edge at the lower right of the screen, however the ellipse is turned.
            val k = 0.7071
            val edge = listOf(e.at(k, k), e.at(-k, k), e.at(-k, -k), e.at(k, -k)).map(::screen).maxBy { it.x + it.y }
            return sides.mapIndexed { i, p -> Handle(MaskGrip.Side(i), if (small) off(p, 18.0) else p) } +
                Handle(MaskGrip.Turn, off(edge, 26.0)) + Handle(MaskGrip.All, if (small) off(c + c - edge, 26.0) else c)
        }
        val g = math.line(l) ?: return emptyList()
        val mid = (g.start + g.end) / 2.0
        val m = screen(mid)
        val v = g.end - g.start
        val dir = v / max(v.length, 1.0)
        val side = Vec(-dir.y, dir.x)
        // On the middle line, bent as it is, to the right on the screen.
        val step = screen(mid + side * 100.0) - m
        val away = 92 * unit * 100 / max(step.length, 1e-3) * (if (step.x < -1e-3) -1 else 1)
        val knob = mid + side * away - dir * Masks.curveOffset(g.bend, away.toFloat(), math.long.toFloat()).toDouble()
        return listOf(Handle(MaskGrip.Start, screen(g.start)), Handle(MaskGrip.End, screen(g.end)), Handle(MaskGrip.Turn, screen(knob)), Handle(MaskGrip.All, m))
    }

    /** The handle under a finger at [p]. */
    fun grip(l: MaskLayer, p: Vec, unit: Double): MaskGrip? =
        handles(l, unit).minByOrNull { (it.at - p).length }?.takeIf { (it.at - p).length <= 22 * unit }?.grip

    /** Whether [p] is on the mask or close to it: two fingers there turn and size it, elsewhere they zoom the photo. */
    fun isOn(l: MaskLayer, p: Vec): Boolean {
        val q = image(p)
        if (LayerKind.of(l) == LayerKind.WHOLE) return false
        math.ellipse(l)?.let { e ->
            val d = (q - e.centre).turned(-e.angle)
            return hypot(d.x / max(e.rx, 1.0), d.y / max(e.ry, 1.0)) < 1.25
        }
        val g = math.line(l) ?: return false
        val v = g.end - g.start
        return (q - g.start).dot(v) / max(v.dot(v), 1.0) in -0.5..1.5
    }

    /** What two fingers that went from [a], [b] to [c], [d] (screen) do to a mask. */
    fun move(a: Vec, b: Vec, c: Vec, d: Vec): MaskMove {
        val (p, q) = image(a) to image(b)
        val (r, s) = image(c) to image(d)
        val v = q - p
        val w = s - r
        if (v.length <= 1 || w.length <= 1) return MaskMove()
        val from = (p + q) / 2.0
        return MaskMove(from, (r + s) / 2.0 - from, w.length / v.length, atan2(v.x * w.y - v.y * w.x, v.dot(w)))
    }

    companion object {
        /** How far from the middle a gradient's own middle is, in heights of what is on screen. */
        private const val SIDE = 0.15

        /** null while there is no view yet. [center] and [scale]: the zoomed view's, null for the whole photo. */
        fun of(lens: LensTransform, viewWidth: Int, viewHeight: Int, center: Pair<Float, Float>?, scale: Float): MaskPlace? {
            if (viewWidth <= 0 || viewHeight <= 0) return null
            val w = lens.outputWidth
            val h = lens.outputHeight
            val fit = ZoomMath.fitRect(viewWidth, viewHeight, w, h, 0)
            val r = center?.let { ZoomMath.zoomedRect(it.first, it.second, viewWidth, viewHeight, w, h, scale) } ?: fit
            return MaskPlace(
                lens, r[0].toDouble(), r[1].toDouble(), r[2].toDouble(), r[3].toDouble(), r[2].toDouble() / fit[2],
                Vec(viewWidth.toDouble(), viewHeight.toDouble()),
            )
        }
    }
}
