package app.rawboy.camera.edit

import app.rawboy.develop.BrushStroke
import app.rawboy.develop.LayerAdjust
import app.rawboy.develop.MaskLayer
import app.rawboy.develop.MaskShape
import app.rawboy.develop.Masks
import kotlin.math.roundToInt

/** A value of the mask itself or of the brush, on the ruler; [EDGE] is the brush's feather. Pure, as [EditDial]. Port of iOS `MaskDial`. */
internal enum class MaskDial(
    /** English; the screen translates it. */
    val title: String,
    val range: ClosedFloatingPointRange<Float>,
    /** What ↺ goes back to. */
    val home: Float,
) : RulerScale {
    FEATHER("Feather", 0f..100f, 45f),
    STRENGTH("Strength", 0f..100f, 100f),
    BEND("Bend", -100f..100f, 0f),
    SIZE("Size", 1f..100f, 28f),
    EDGE("Feather", 0f..100f, 60f),
    FLOW("Flow", 1f..100f, 80f);

    /** Of the brush in hand, not of a mask. */
    val isTip: Boolean get() = this == SIZE || this == EDGE || this == FLOW

    fun value(l: MaskLayer): Float = when (this) {
        STRENGTH -> l.opacity
        FEATHER -> when (val s = l.shape) {
            is MaskShape.Radial -> s.feather
            is MaskShape.Stripe -> s.feather
            else -> 0f
        }
        BEND -> (l.shape as? MaskShape.Linear)?.curve ?: 0f
        SIZE, EDGE, FLOW -> 0f
    }

    fun set(v: Float, l: MaskLayer, stepped: Boolean = true): MaskLayer {
        val to = (if (stepped) v.roundToInt().toFloat() else v).coerceIn(range)
        val s = l.shape
        return when {
            this == STRENGTH -> l.copy(opacity = to)
            this == FEATHER && s is MaskShape.Radial -> l.copy(shape = s.copy(feather = to))
            this == FEATHER && s is MaskShape.Stripe -> l.copy(shape = s.copy(feather = to))
            this == BEND && s is MaskShape.Linear -> l.copy(shape = s.copy(curve = to))
            else -> l
        }
    }

    override val nudge: Float get() = 5f
    override fun text(v: Float, turning: Boolean): String = EditDial.CONTRAST.text(v, turning).removePrefix("+")
    override fun dragged(start: Float, travel: Float, range: ClosedFloatingPointRange<Float>): Float =
        (start + travel / EditDial.MAJOR_SPACING * MAJOR).coerceIn(range)

    override fun ticks(v: Float, reach: Float, range: ClosedFloatingPointRange<Float>): List<Tick> =
        EditDial.evenTicks(v, reach, range, MAJOR) { text(it * MAJOR) }

    companion object {
        private const val MAJOR = 10f

        fun of(l: MaskLayer, brushing: Boolean): List<MaskDial> {
            val kind = LayerKind.of(l)
            return when {
                kind == LayerKind.BRUSH -> listOf(SIZE, EDGE, FLOW, STRENGTH)
                brushing -> listOf(SIZE, EDGE, FLOW)
                kind == LayerKind.GRADIENT -> listOf(STRENGTH, BEND)
                kind == LayerKind.WHOLE -> listOf(STRENGTH)
                else -> listOf(FEATHER, STRENGTH)
            }
        }
    }
}

/** The brush in hand. [size] is of what is on screen: zoomed in, the same finger paints finer. [auto]: only on colours like the one under its middle. */
internal data class BrushTip(
    val erase: Boolean = false,
    val auto: Boolean = true,
    val size: Float = MaskDial.SIZE.home,
    val edge: Float = MaskDial.EDGE.home,
    val flow: Float = MaskDial.FLOW.home,
) {
    fun value(d: MaskDial): Float = if (d == MaskDial.SIZE) size else if (d == MaskDial.EDGE) edge else flow

    fun with(d: MaskDial, v: Float): BrushTip = v.roundToInt().toFloat().coerceIn(d.range).let {
        if (d == MaskDial.SIZE) copy(size = it) else if (d == MaskDial.EDGE) copy(edge = it) else copy(flow = it)
    }

    /** The radius in long sides of the photo, which is [zoom] times larger than the whole of it on screen. */
    fun radius(zoom: Double): Float {
        val whole = Masks.MIN_BRUSH_RADIUS + (Masks.MAX_BRUSH_RADIUS - Masks.MIN_BRUSH_RADIUS) * (size - 1) / 99
        return (whole / zoom.coerceAtLeast(1.0).toFloat()).coerceIn(Masks.MIN_BRUSH_RADIUS, Masks.MAX_BRUSH_RADIUS)
    }

    fun stroke(x: Float, y: Float, zoom: Double) =
        BrushStroke(Masks.newId(), erase, auto && !erase, radius(zoom), 100 - edge, flow, listOf(x, y))
}

/** An adjustment of a layer: 0 = none. Its ruler is the photo's own. Pure. */
internal enum class LayerDial(
    val title: String,
    val read: (LayerAdjust) -> Float,
    private val write: (LayerAdjust, Float) -> LayerAdjust,
) : RulerScale {
    EXPOSURE("Exposure", { it.exposure }, { a, v -> a.copy(exposure = v) }),
    CONTRAST("Contrast", { it.contrast }, { a, v -> a.copy(contrast = v) }),
    HIGHLIGHTS("Highlights", { it.highlights }, { a, v -> a.copy(highlights = v) }),
    SHADOWS("Shadows", { it.shadows }, { a, v -> a.copy(shadows = v) }),
    CLARITY("Clarity", { it.clarity }, { a, v -> a.copy(clarity = v) }),
    WARMTH("Warmth", { it.temperature }, { a, v -> a.copy(temperature = v) }),
    TINT("Tint", { it.tint }, { a, v -> a.copy(tint = v) }),
    SATURATION("Saturation", { it.saturation }, { a, v -> a.copy(saturation = v) });

    /** The photo's dial that counts the same way. */
    private val like: EditDial get() = if (this == EXPOSURE) EditDial.EXPOSURE else EditDial.CONTRAST
    val range: ClosedFloatingPointRange<Float> get() = like.limits
    override val nudge: Float get() = like.nudge

    fun set(v: Float, a: LayerAdjust, stepped: Boolean = true): LayerAdjust = write(a, (if (stepped) like.snapped(v) else v).coerceIn(range))

    override fun text(v: Float, turning: Boolean): String = like.text(v, turning)
    override fun ticks(v: Float, reach: Float, range: ClosedFloatingPointRange<Float>): List<Tick> = like.ticks(v, reach, range)
    override fun dragged(start: Float, travel: Float, range: ClosedFloatingPointRange<Float>): Float = like.dragged(start, travel, range)
}

/** Which colour a mask is tinted with. */
internal object MaskTint {
    /** The mean colour under the mask (0..1, as displayed) is red or orange: red over it wouldn't show. */
    fun isWarm(r: Double, g: Double, b: Double): Boolean {
        val top = maxOf(r, g, b)
        val spread = top - minOf(r, g, b)
        if (top <= 0 || spread / top <= 0.35) return false
        val sixth = if (top == r) (g - b) / spread else if (top == g) 2 + (b - r) / spread else 4 + (r - g) / spread
        val hue = (sixth * 60 + 360) % 360
        return hue >= 345 || hue <= 40
    }
}
