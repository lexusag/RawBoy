package app.rawboy.camera.edit

import app.rawboy.color.Mat3
import app.rawboy.develop.BrushStroke
import app.rawboy.develop.FaceBox
import app.rawboy.develop.MaskLayer
import app.rawboy.develop.MaskShape
import app.rawboy.develop.Masks
import app.rawboy.lens.LensTransform
import kotlin.math.PI
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/** A place or a way, in pixels. */
internal data class Vec(val x: Double, val y: Double) {
    operator fun plus(o: Vec) = Vec(x + o.x, y + o.y)
    operator fun minus(o: Vec) = Vec(x - o.x, y - o.y)
    operator fun times(k: Double) = Vec(x * k, y * k)
    operator fun div(k: Double) = Vec(x / k, y / k)
    fun dot(o: Vec) = x * o.x + y * o.y
    val length: Double get() = hypot(x, y)
    fun turned(a: Double) = Vec(x * cos(a) - y * sin(a), x * sin(a) + y * cos(a))

    companion object {
        val ZERO = Vec(0.0, 0.0)
    }
}

/** What a local edit is. */
internal enum class LayerKind {
    RADIAL, GRADIENT, BRUSH, WHOLE;

    companion object {
        /**
         * A whole photo's mask is a circle this large (in long sides): it covers every frame, needs nothing new in the shader or the
         * file, and can be painted on, erased from and inverted as any other.
         */
        const val EVERYWHERE = 3f

        fun of(l: MaskLayer): LayerKind = when (val s = l.shape) {
            is MaskShape.Linear -> GRADIENT
            MaskShape.Brush -> BRUSH
            is MaskShape.Stripe -> RADIAL
            is MaskShape.Radial -> if (min(s.rx, s.ry) >= EVERYWHERE) WHOLE else RADIAL
        }
    }
}

/** The ways to a new local edit, as What to change? offers them. English; the screen translates it. */
internal enum class LayerWay(val kind: LayerKind, val title: String, val hint: String, val label: String) {
    SKY(LayerKind.GRADIENT, "Sky", "A soft edge from the top", "Sky"),
    GROUND(LayerKind.GRADIENT, "Ground", "A soft edge from the bottom", "Ground"),
    SPOT(LayerKind.RADIAL, "A spot", "Face, eyes, an object: a soft circle", "Spot"),
    BRUSH(LayerKind.BRUSH, "Paint it", "Any shape, with a finger", "Brush"),
    WHOLE(LayerKind.WHOLE, "Everything again", "A second pass over the whole photo", "Everything"),
}

/** What a finger on a mask holds. */
internal sealed interface MaskGrip {
    data object All : MaskGrip

    /** An ellipse's edge, clockwise from its right. */
    data class Side(val index: Int) : MaskGrip

    /** A gradient's line where the effect is still full, and where it ends. */
    data object Start : MaskGrip
    data object End : MaskGrip
    data object Turn : MaskGrip
}

/** Two fingers, or a drag of all the masks: turned and scaled about [pivot], then shifted. Image pixels, the angle in radians clockwise. */
internal data class MaskMove(val pivot: Vec = Vec.ZERO, val shift: Vec = Vec.ZERO, val scale: Double = 1.0, val turn: Double = 0.0) {
    val isNone: Boolean get() = shift == Vec.ZERO && scale == 1.0 && turn == 0.0

    operator fun invoke(p: Vec): Vec = pivot + shift + (p - pivot).turned(turn) * scale
}

/**
 * The masks' geometry: outlines, handles, what a drag makes of them. In pixels of an image [width] x [height]; the layers themselves
 * keep fractions of it. Pure, so the rules are tested without a screen. Port of iOS `MaskMath.swift`.
 */
internal data class MaskMath(val width: Double, val height: Double) {
    val long: Double get() = max(width, height)

    /** Edits read positions back from -1..2. */
    fun fractionX(p: Vec): Float = (p.x / width).coerceIn(-1.0, 2.0).toFloat()
    fun fractionY(p: Vec): Float = (p.y / height).coerceIn(-1.0, 2.0).toFloat()
    private fun pixels(x: Float, y: Float) = Vec(x * width, y * height)

    /** Radii in pixels, the angle in radians, the feather in 0..1. */
    data class Ellipse(val centre: Vec, val rx: Double, val ry: Double, val angle: Double, val feather: Double) {
        fun at(u: Double, v: Double): Vec = centre + Vec(u * rx, v * ry).turned(angle)
    }

    data class Line(val start: Vec, val end: Vec, val bend: Float)

    fun ellipse(l: MaskLayer): Ellipse? = when (val s = l.shape) {
        is MaskShape.Radial -> Ellipse(pixels(s.cx, s.cy), s.rx * long, s.ry * long, s.angle * PI / 180, s.feather / 100.0)
        is MaskShape.Stripe -> Ellipse(pixels(s.cx, s.cy), s.rx * long, s.ry * long, s.angle * PI / 180, s.feather / 100.0)
        is MaskShape.Linear, MaskShape.Brush -> null
    }

    private fun shape(e: Ellipse, like: MaskShape): MaskShape {
        val rx = (e.rx / long).coerceIn(MIN_RADIUS, 2.9).toFloat()
        val ry = (e.ry / long).coerceIn(MIN_RADIUS, 2.9).toFloat()
        val angle = wrapped(e.angle * 180 / PI).toFloat()
        val feather = (e.feather * 100).toFloat()
        if (like is MaskShape.Stripe) return MaskShape.Stripe(fractionX(e.centre), fractionY(e.centre), rx, ry, angle, feather, like.bend, like.taper)
        return MaskShape.Radial(fractionX(e.centre), fractionY(e.centre), rx, ry, angle, feather)
    }

    fun line(l: MaskLayer): Line? = (l.shape as? MaskShape.Linear)?.let { Line(pixels(it.x0, it.y0), pixels(it.x1, it.y1), it.curve) }

    private fun shape(start: Vec, end: Vec, bend: Float) =
        MaskShape.Linear(fractionX(start), fractionY(start), fractionX(end), fractionY(end), bend)

    // ---- New masks ----

    /** [centre] of what is on screen and its height there ([seen]): a mask made while zoomed in is small. [down]: the screen's own way down. */
    fun new(kind: LayerKind, name: String, centre: Vec, seen: Double, down: Vec): MaskLayer = MaskLayer(
        Masks.newId(), name,
        shape = when (kind) {
            // Upright, about a face.
            LayerKind.RADIAL -> MaskShape.Radial(
                fractionX(centre), fractionY(centre), (seen * 0.2 / long).toFloat(), (seen * 0.27 / long).toFloat(),
                wrapped(atan2(-down.x, down.y) * 180 / PI).toFloat(), 45f,
            )
            LayerKind.GRADIENT -> shape(centre + down * (seen * 0.13), centre - down * (seen * 0.13), 0f)
            LayerKind.BRUSH -> MaskShape.Brush
            LayerKind.WHOLE -> MaskShape.Radial(0.5f, 0.5f, LayerKind.EVERYWHERE, LayerKind.EVERYWHERE, 0f, 0f)
        },
    )

    /** A soft circle around a face whose box is in fractions of the picture; [up]: towards the top of the head. */
    fun around(face: FaceBox, up: Vec, name: String): MaskLayer {
        val centre = Vec(face.midX * width, face.midY * height)
        // A face is longer than it is wide, whichever way it is turned.
        val across = min(face.width * width, face.height * height)
        val along = max(max(face.width * width, face.height * height), across * 1.3)
        val tilt = wrapped(atan2(up.x, -up.y) * 180 / PI).toFloat()
        return MaskLayer(
            Masks.newId(), name,
            shape = MaskShape.Radial(fractionX(centre), fractionY(centre), (across * 0.75 / long).toFloat(), (along * 0.75 / long).toFloat(), tilt, 45f),
        )
    }

    // ---- Fingers ----

    /** [l] after a finger that holds [grip] went from [from] to [to]. */
    fun dragged(l: MaskLayer, grip: MaskGrip, from: Vec, to: Vec): MaskLayer {
        if (grip == MaskGrip.All) return moved(l, MaskMove(shift = to - from))
        ellipse(l)?.let { e ->
            val new = when (grip) {
                is MaskGrip.Side -> {
                    // That edge alone goes with the finger, the one across stays.
                    val axis = SIDES[grip.index].turned(e.angle)
                    val flat = grip.index % 2 == 0
                    val r = if (flat) e.rx else e.ry
                    val by = max((to - from).dot(axis) / 2, MIN_RADIUS * long - r)
                    e.copy(centre = e.centre + axis * by, rx = if (flat) r + by else e.rx, ry = if (flat) e.ry else r + by)
                }
                MaskGrip.Turn -> e.copy(angle = e.angle + angle(from - e.centre, to - e.centre))
                else -> return l
            }
            return l.copy(shape = shape(new, l.shape))
        }
        val g = line(l) ?: return l
        return when (grip) {
            // Anywhere the finger goes; the other end stays, so the gradient turns with it.
            MaskGrip.Start -> l.copy(shape = shape(apart(g.start + to - from, g.end, g.start - g.end), g.end, g.bend))
            MaskGrip.End -> l.copy(shape = shape(g.start, apart(g.end + to - from, g.start, g.end - g.start), g.bend))
            MaskGrip.Turn -> {
                val mid = (g.start + g.end) / 2.0
                val m = MaskMove(pivot = mid, turn = angle(from - mid, to - mid))
                l.copy(shape = shape(m(g.start), m(g.end), g.bend))
            }
            else -> l
        }
    }

    /** [p], but not closer to [other] than a gradient's ends may be; [was]: which way it lay before. */
    private fun apart(p: Vec, other: Vec, was: Vec): Vec {
        val v = p - other
        val least = MIN_LENGTH * long
        if (v.length >= least) return p
        val way = if (v.length > 1e-6) v else was
        return other + way / max(way.length, 1e-6) * least
    }

    private fun angle(a: Vec, b: Vec): Double =
        if (a.length > 1e-6 && b.length > 1e-6) atan2(a.x * b.y - a.y * b.x, a.dot(b)) else 0.0

    /** The mask moved, resized and turned. [strokes]: what is painted goes with it; a whole photo's mask stays everywhere. */
    fun moved(l: MaskLayer, m: MaskMove, strokes: Boolean = false): MaskLayer {
        if (m.isNone) return l
        var out = l
        if (LayerKind.of(l) != LayerKind.WHOLE) {
            val g = line(l)
            ellipse(l)?.let { e -> out = l.copy(shape = shape(e.copy(m(e.centre), e.rx * m.scale, e.ry * m.scale, e.angle + m.turn), l.shape)) }
                ?: g?.let { out = l.copy(shape = shape(m(it.start), m(it.end), it.bend)) }
        }
        if (!strokes || l.strokes.isEmpty()) return out
        // Other strokes for the raster, which draws only what is new under an id it knows.
        return out.copy(strokes = l.strokes.map { s -> carried(s, m.scale.toFloat(), m::invoke).copy(id = Masks.newId()) })
    }

    private fun carried(s: BrushStroke, scale: Float, map: (Vec) -> Vec): BrushStroke = s.copy(
        radius = (s.radius * scale).coerceIn(Masks.MIN_BRUSH_RADIUS, Masks.MAX_BRUSH_RADIUS),
        points = s.points.chunked(2).flatMap { (x, y) -> map(pixels(x, y)).let { listOf(fractionX(it), fractionY(it)) } },
    )

    /** [l] with what is painted where [move] would bring it, for its place alone. */
    fun placed(l: MaskLayer, move: MaskMove): MaskLayer =
        if (LayerKind.of(l).let { it == LayerKind.BRUSH || it == LayerKind.WHOLE }) moved(l, move, strokes = true) else l

    /** The middle of all the masks that have a place, to turn them about; null when there is nothing to move. */
    fun middle(layers: List<MaskLayer>): Vec? {
        val all = layers.mapNotNull(::place)
        return if (all.isEmpty()) null else all.reduce(Vec::plus) / all.size.toDouble()
    }

    /** Where a mask is; null for one without a place (the whole photo, nothing painted yet). */
    fun place(l: MaskLayer): Vec? = when (LayerKind.of(l)) {
        LayerKind.RADIAL -> ellipse(l)?.centre
        LayerKind.GRADIENT -> line(l)?.let { (it.start + it.end) / 2.0 }
        LayerKind.BRUSH, LayerKind.WHOLE -> {
            val p = l.strokes.flatMap { s -> s.points.chunked(2).map { (x, y) -> pixels(x, y) } }
            if (p.isEmpty()) null else Vec((p.minOf { it.x } + p.maxOf { it.x }) / 2, (p.minOf { it.y } + p.maxOf { it.y }) / 2)
        }
    }

    // ---- Outlines ----

    /** [dashed]: where a circle's effect is still full; the solid one is where it ends. [faint]: the middle of a gradient, and what is painted. */
    data class Outline(val points: List<Vec>, val dashed: Boolean = false, val faint: Boolean = false)

    /** [corners]: the frame's, for how far a gradient's lines go. */
    fun outlines(l: MaskLayer, corners: List<Vec>): List<Outline> {
        if (LayerKind.of(l) == LayerKind.WHOLE) return painted(l)
        ellipse(l)?.let { e ->
            fun ring(k: Double) = (0..72).map { i -> (i * PI / 36).let { e.at(k * cos(it), k * sin(it)) } }
            val full = 1 - e.feather
            return listOf(Outline(ring(1.0))) + if (full > 0.02 && full < 0.99) listOf(Outline(ring(full), dashed = true)) else emptyList()
        }
        val g = line(l) ?: return painted(l)
        if (corners.isEmpty()) return emptyList()
        val v = g.end - g.start
        val len = max(v.length, 1e-6)
        val dir = v / len
        val side = Vec(-dir.y, dir.x)
        val across = corners.map { (it - g.start).dot(side) }
        val lo = across.min()
        val hi = across.max()
        fun at(along: Double) = (0..48).map { i ->
            val s = lo + (hi - lo) * i / 48
            g.start + side * s + dir * (along - Masks.curveOffset(g.bend, s.toFloat(), long.toFloat()))
        }
        return listOf(Outline(at(0.0)), Outline(at(len / 2), faint = true), Outline(at(len)))
    }

    /** How much of the effect [p] gets, 0..1, about: to tell what lies under the mask, not to draw it. */
    fun weight(l: MaskLayer, p: Vec): Double {
        var w = 0.0
        val g = line(l)
        val e = ellipse(l)
        if (e != null) {
            val d = (p - e.centre).turned(-e.angle)
            val r = hypot(d.x / max(e.rx, 1.0), d.y / max(e.ry, 1.0))
            w = if (r >= 1) 0.0 else min((1 - r) / max(e.feather, 1e-3), 1.0)
        } else if (g != null) {
            val v = g.end - g.start
            w = (1 - (p - g.start).dot(v) / max(v.dot(v), 1e-6)).coerceIn(0.0, 1.0)
        }
        for (s in l.strokes) {
            val r = s.radius * long
            if (s.points.chunked(2).any { (x, y) -> (pixels(x, y) - p).length < r }) w = if (s.erase) 0.0 else 1.0
        }
        return if (l.invert) 1 - w else w
    }

    /** What was painted, as the ways the brush went. */
    fun painted(l: MaskLayer): List<Outline> =
        l.strokes.filter { !it.erase }.map { s -> Outline(s.points.chunked(2).map { (x, y) -> pixels(x, y) }, faint = true) }

    companion object {
        private const val MIN_RADIUS = 0.005

        /** Closest a gradient's two lines may come, in long sides. */
        private const val MIN_LENGTH = 0.01
        private val SIDES = listOf(Vec(1.0, 0.0), Vec(0.0, 1.0), Vec(-1.0, 0.0), Vec(0.0, -1.0))

        /** Within -180..180. */
        fun wrapped(degrees: Double): Double {
            val d = degrees % 360.0
            return if (d > 180) d - 360 else if (d < -180) d + 360 else d
        }
    }
}

/**
 * Where the frame of a photo stands in its image, for masks copied to a photo with another crop or turn: they land at the same place
 * of the frame, and a circle stays a circle. The lens's own bending is left out: it moves a mask by less than its feather.
 * [toImage]: output pixel to image pixel, 3 x 3.
 */
internal class MaskFrame(val toImage: DoubleArray, val width: Double, val height: Double, val image: MaskMath) {
    constructor(lens: LensTransform) : this(
        lens.outToImage, lens.outputWidth.toDouble(), lens.outputHeight.toDouble(), MaskMath(lens.width.toDouble(), lens.height.toDouble()),
    )

    /** The frame in fractions of the image: the same for two photos that differ in size alone. */
    private val corners: List<Vec>
        get() = listOf(Vec.ZERO, Vec(1.0, 0.0), Vec(0.0, 1.0)).map { project(it.x * width, it.y * height) }.map { Vec(it.x / image.width, it.y / image.height) }

    private fun project(x: Double, y: Double): Vec = LensTransform.project(toImage, x, y).let { Vec(it[0], it[1]) }

    fun isLike(o: MaskFrame): Boolean = corners.zip(o.corners).all { (a, b) -> (a - b).length < 0.001 }

    /** [layers] of a photo framed as this, for one framed as [to]. */
    fun carried(layers: List<MaskLayer>, to: MaskFrame): List<MaskLayer> {
        if (isLike(to)) return layers
        val inverse = Mat3.inverse(toImage)
        fun map(x: Float, y: Float): Vec {
            val o = LensTransform.project(inverse, x * image.width, y * image.height)
            return to.project(o[0] / width * to.width, o[1] / height * to.height)
        }
        // Sizes go by the frames' long sides, angles by which way is up.
        val scale = max(to.width, to.height) / max(width, height) * to.unit / unit * image.long / to.image.long
        val turn = to.angle - angle
        fun radius(r: Float) = (r * scale).toFloat().coerceIn(0.005f, 2.9f)
        // The shape's own direction taken along, not the turn added: between a mirrored frame and one that is not, a tilt leans the other way.
        fun degrees(a: Float, cx: Float, cy: Float): Float {
            val r = a * PI / 180
            val d = image.long / 100
            val way = map(cx + (cos(r) * d / image.width).toFloat(), cy + (sin(r) * d / image.height).toFloat()) - map(cx, cy)
            return MaskMath.wrapped(if (way.length > 0) atan2(way.y, way.x) * 180 / PI else a + turn * 180 / PI).toFloat()
        }
        val m = to.image
        return layers.map { l ->
            val shape = when (val s = l.shape) {
                is MaskShape.Linear -> {
                    val a = map(s.x0, s.y0)
                    val b = map(s.x1, s.y1)
                    MaskShape.Linear(m.fractionX(a), m.fractionY(a), m.fractionX(b), m.fractionY(b), s.curve)
                }
                is MaskShape.Radial -> if (LayerKind.of(l) == LayerKind.WHOLE) s else map(s.cx, s.cy).let { c ->
                    s.copy(m.fractionX(c), m.fractionY(c), radius(s.rx), radius(s.ry), degrees(s.angle, s.cx, s.cy))
                }
                is MaskShape.Stripe -> map(s.cx, s.cy).let { c ->
                    s.copy(m.fractionX(c), m.fractionY(c), radius(s.rx), radius(s.ry), degrees(s.angle, s.cx, s.cy))
                }
                MaskShape.Brush -> s
            }
            l.copy(
                shape = shape,
                strokes = l.strokes.map { s ->
                    s.copy(
                        radius = (s.radius * scale).toFloat().coerceIn(Masks.MIN_BRUSH_RADIUS, Masks.MAX_BRUSH_RADIUS),
                        points = s.points.chunked(2).flatMap { (x, y) -> map(x, y).let { listOf(m.fractionX(it), m.fractionY(it)) } },
                    )
                },
            )
        }
    }

    /** One output pixel to the right in the image, at the frame's middle. */
    private val across: Vec get() = project(width / 2 + 1, height / 2) - project(width / 2, height / 2)
    private val unit: Double get() = across.length
    private val angle: Double get() = atan2(across.y, across.x)
}
