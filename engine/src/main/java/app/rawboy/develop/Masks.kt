package app.rawboy.develop

import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

/**
 * Mask layers (Capture One style; mirrored in web's Masks.ts): each layer is a mask with its own adjustments,
 * blended over the global develop. Positions are fractions of the decoded image (display orientation, before crop
 * and lens), so a mask stays on the same scene content when the photo is cropped, straightened, rotated or
 * lens-corrected.
 *
 * - [MaskShape.Linear]: full effect on the (x0, y0) side, fading to none at (x1, y1). curve -100..100 bends the
 *   lines into arcs: + pulls their ends towards the full-effect side (a dome over a horizon), 0 = straight.
 * - [MaskShape.Radial]: centre (cx, cy), radii rx/ry as fractions of the image's long side (circles stay round),
 *   angle in degrees (clockwise), feather 0..100 = the outer part of the radius over which the effect fades.
 * - [MaskShape.Stripe]: a band (light leaks' streak) with a radial's geometry: centre (cx, cy), half length rx and half
 *   width ry (fractions of the long side), angle in degrees (clockwise). feather 0..100 = the outer part of the half
 *   width over which the effect fades (the ends fade over the same distance); bend -100..100 curves it along its length
 *   (100: its ends move one half length sideways), taper -100..100 narrows it towards one end, as a light leak's.
 * - [MaskShape.Brush]: no gradient; the mask is only what is painted.
 *
 * Any layer can also be painted on: strokes add to its mask (brush) or take away from it (erase, also from the
 * gradient), in order. Strokes belong to one photo's content, so presets never keep them (see [forPreset]).
 *
 * Adjustments use the global sliders' units (exposure EV -5..5, others -100..100). Temperature and tint are offsets
 * from the global white balance (+ = warmer / more magenta, as the global sliders). All 0 = no change.
 *
 * Everything is immutable with [List]s (never arrays): the editor compares params by value to skip re-renders.
 */
sealed interface MaskShape {
    data class Linear(val x0: Float, val y0: Float, val x1: Float, val y1: Float, val curve: Float = 0f) : MaskShape
    data class Radial(val cx: Float, val cy: Float, val rx: Float, val ry: Float, val angle: Float, val feather: Float) : MaskShape
    data class Stripe(
        val cx: Float, val cy: Float, val rx: Float, val ry: Float, val angle: Float, val feather: Float,
        val bend: Float = 0f, val taper: Float = 0f,
    ) : MaskShape
    data object Brush : MaskShape
}

/** One brush or erase stroke. Positions are image fractions, like gradient positions. */
data class BrushStroke(
    val id: String,
    val erase: Boolean,
    /** Auto mask: paint only on colours like the one under the brush centre. */
    val auto: Boolean,
    /** Fraction of the image's long side. */
    val radius: Float,
    /** 0..100 */
    val hardness: Float,
    /** 1..100: how much one pass adds. */
    val flow: Float,
    /** Flat x, y pairs. */
    val points: List<Float>,
)

data class LayerAdjust(
    val exposure: Float = 0f,
    val contrast: Float = 0f,
    val highlights: Float = 0f,
    val shadows: Float = 0f,
    val temperature: Float = 0f,
    val tint: Float = 0f,
    val saturation: Float = 0f,
    val clarity: Float = 0f,
    /** 0..100: lens blur (round, bokeh-like discs), up to [Masks.MAX_LENS_BLUR] of the long side at 100. */
    val lensBlur: Float = 0f,
    /** 0..100: local Portrait retouch inside this layer's mask. */
    val retouch: Float = 0f,
    /** Levels and curves inside the mask, after the photo's own (RawBoy Camera's photo editor). */
    val tone: Tone = Tone.NONE,
) {
    val isZero: Boolean get() = this == LayerAdjust()
}

data class MaskLayer(
    val id: String,
    val name: String,
    val enabled: Boolean = true,
    /** 0..100 */
    val opacity: Float = 100f,
    val invert: Boolean = false,
    val shape: MaskShape,
    val adjust: LayerAdjust = LayerAdjust(),
    val strokes: List<BrushStroke> = emptyList(),
) {
    /** True when the layer can't change the image (off, transparent or no adjustments). */
    val isIdentity: Boolean get() = !enabled || opacity <= 0f || adjust.isZero

    /** A gradient, or at least one stroke (an empty brush layer has nothing to mask with). */
    val hasMask: Boolean get() = shape !is MaskShape.Brush || strokes.isNotEmpty()
}

object Masks {
    /** Uniform arrays in the shader are this long. */
    const val MAX_LAYERS = 4

    /**
     * Linear curvature: at curve 100 the lines' ends, half the image's long side from the middle, are pulled this
     * many long sides along the gradient. Shared by the shader packing and the overlay so both bend alike.
     */
    const val CURVE_SCALE = 0.5f

    /** Lens blur radius at 100, a fraction of the image's long side. */
    const val MAX_LENS_BLUR = 0.03f

    /** Brush radius limits, fractions of the long side (the upper one bounds the cost of one dab). */
    const val MIN_BRUSH_RADIUS = 0.002f
    const val MAX_BRUSH_RADIUS = 0.15f

    /** Strongest active per-layer Portrait retouch among [layers] (0 when none). */
    fun maxLayerRetouch(layers: List<MaskLayer>): Float =
        layers.filter { it.enabled && it.opacity > 0f && it.hasMask }.maxOfOrNull { it.adjust.retouch } ?: 0f

    /** How far (px) a linear mask's lines are pulled along the gradient at perpendicular distance [s] (px). */
    fun curveOffset(curve: Float, s: Float, long: Float): Float = curve / 100f * CURVE_SCALE * 4f * s * s / long

    fun newId(): String = UUID.randomUUID().toString()

    fun name(shape: MaskShape): String = when (shape) {
        is MaskShape.Linear -> "Linear"
        is MaskShape.Radial -> "Radial"
        is MaskShape.Stripe -> "Stripe"
        MaskShape.Brush -> "Brush"
    }

    /** A graduated filter for the sky: full at the top, gone by the middle. */
    fun newLinear(name: String = "Linear") = MaskLayer(newId(), name, shape = MaskShape.Linear(0.5f, 0.15f, 0.5f, 0.5f))

    /** A centred ellipse with a soft edge. */
    fun newRadial(name: String = "Radial") =
        MaskLayer(newId(), name, shape = MaskShape.Radial(0.5f, 0.5f, 0.25f, 0.18f, 0f, 50f))

    /** A soft horizontal band across the middle, a little longer than the photo is wide (its length handles just past the edges). */
    fun newStripe(name: String = "Stripe") =
        MaskLayer(newId(), name, shape = MaskShape.Stripe(0.5f, 0.5f, 0.55f, 0.08f, 0f, 50f))

    /** Nothing until painted. */
    fun newBrush(name: String = "Brush") = MaskLayer(newId(), name, shape = MaskShape.Brush)

    /** The layers as a preset keeps them: gradients without strokes; brush-only layers are dropped. */
    fun forPreset(layers: List<MaskLayer>): List<MaskLayer> =
        layers.filter { it.shape !is MaskShape.Brush }.map { if (it.strokes.isEmpty()) it else it.copy(strokes = emptyList()) }

    // Preset files and a photo's edits (the same JSON as web's Masks.ts writes). Presets never write or read strokes.

    /** [layers] as JSON: as a preset keeps them ([forPreset]), or with brush layers and strokes for one photo's [Edits]. */
    fun toJson(layers: List<MaskLayer>, strokes: Boolean = false): JSONArray =
        JSONArray((if (strokes) layers else forPreset(layers)).map(::layerJson))

    private fun layerJson(l: MaskLayer) = JSONObject().apply {
        put("id", l.id)
        put("name", l.name)
        put("enabled", l.enabled)
        put("opacity", num(l.opacity))
        put("invert", l.invert)
        put(
            "shape",
            when (val s = l.shape) {
                is MaskShape.Linear -> JSONObject().apply {
                    put("kind", "linear"); put("x0", num(s.x0)); put("y0", num(s.y0)); put("x1", num(s.x1)); put("y1", num(s.y1))
                    put("curve", num(s.curve))
                }
                is MaskShape.Radial -> JSONObject().apply {
                    put("kind", "radial"); put("cx", num(s.cx)); put("cy", num(s.cy)); put("rx", num(s.rx)); put("ry", num(s.ry))
                    put("angle", num(s.angle)); put("feather", num(s.feather))
                }
                is MaskShape.Stripe -> JSONObject().apply {
                    put("kind", "stripe"); put("cx", num(s.cx)); put("cy", num(s.cy)); put("rx", num(s.rx)); put("ry", num(s.ry))
                    put("angle", num(s.angle)); put("feather", num(s.feather)); put("bend", num(s.bend)); put("taper", num(s.taper))
                }
                MaskShape.Brush -> JSONObject().put("kind", "brush")
            },
        )
        val a = l.adjust
        put(
            "adjust",
            JSONObject().apply {
                put("exposure", num(a.exposure)); put("contrast", num(a.contrast)); put("highlights", num(a.highlights))
                put("shadows", num(a.shadows)); put("temperature", num(a.temperature)); put("tint", num(a.tint))
                put("saturation", num(a.saturation)); put("clarity", num(a.clarity)); put("lensBlur", num(a.lensBlur))
                put("retouch", num(a.retouch))
                if (!a.tone.isIdentity) put("tone", a.tone.toJson())
            },
        )
        put(
            "strokes",
            JSONArray(
                l.strokes.map { st ->
                    JSONObject().apply {
                        put("erase", st.erase); put("auto", st.auto); put("radius", num(st.radius))
                        put("hardness", num(st.hardness)); put("flow", num(st.flow))
                        // 1/100000 of the image: far below a pixel, and a much smaller file (as web's Edits.ts).
                        put("points", JSONArray(st.points.map { Math.round(it * 1e5) / 1e5 }))
                    }
                },
            ),
        )
    }

    /** As [toJson] with strokes, and with the ids of layers and strokes: read back, a layer equals the one that was saved ([Edits.encodeFull]). */
    fun toFullJson(layers: List<MaskLayer>): JSONArray = JSONArray(
        layers.map { l ->
            layerJson(l).apply { l.strokes.forEachIndexed { i, st -> getJSONArray("strokes").getJSONObject(i).put("id", st.id) } }
        },
    )

    /** Layers from [toFullJson]. An id that is missing or taken gives way to a new one. */
    fun parseFull(v: Any?): List<MaskLayer> {
        val a = v as? JSONArray ?: return emptyList()
        val taken = HashSet<String>()
        fun kept(id: Any?): String = (id as? String)?.takeIf { it.isNotEmpty() && it.length <= 64 && taken.add(it) } ?: newId().also(taken::add)
        return (0 until a.length()).mapNotNull { i -> parseLayer(a.opt(i), strokes = true)?.copy(id = kept(a.getJSONObject(i).opt("id"))) }.take(MAX_LAYERS)
    }

    /** Floats via their shortest decimal, so 0.1 is written as 0.1. */
    internal fun num(f: Float): Double = f.toString().toDouble()

    /**
     * Layers from untrusted JSON, each with a fresh id: invalid ones are dropped, ranges clamped. Preset files hold
     * gradients only; [strokes] (a photo's own edits, [Edits]) also keeps brush layers and every layer's strokes.
     */
    fun parseLayers(v: Any?, strokes: Boolean = false): List<MaskLayer> {
        val a = v as? JSONArray ?: return emptyList()
        return (0 until a.length()).mapNotNull { parseLayer(a.opt(it), strokes) }.take(MAX_LAYERS)
    }

    private fun parseLayer(v: Any?, strokes: Boolean): MaskLayer? {
        val o = v as? JSONObject ?: return null
        val shape = parseShape(o.optJSONObject("shape"), strokes) ?: return null
        val a = o.optJSONObject("adjust") ?: JSONObject()
        fun adj(k: String, range: Float) = num(a, k, -range, range) ?: 0f
        return MaskLayer(
            id = newId(),
            name = o.optString("name").trim().ifEmpty { name(shape) },
            enabled = o.opt("enabled") as? Boolean ?: true,
            opacity = num(o, "opacity", 0f, 100f) ?: 100f,
            invert = o.opt("invert") == true,
            shape = shape,
            adjust = LayerAdjust(
                adj("exposure", 5f), adj("contrast", 100f), adj("highlights", 100f), adj("shadows", 100f),
                adj("temperature", 100f), adj("tint", 100f), adj("saturation", 100f), adj("clarity", 100f),
                num(a, "lensBlur", 0f, 100f) ?: 0f,
                num(a, "retouch", 0f, 100f) ?: 0f,
                Tone.parse(a.opt("tone")),
            ),
            // Strokes never come from presets.
            strokes = if (!strokes) emptyList() else o.optJSONArray("strokes")?.let { a ->
                (0 until a.length()).mapNotNull { parseStroke(a.opt(it)) }
            }.orEmpty(),
        )
    }

    private fun parseStroke(v: Any?): BrushStroke? {
        val o = v as? JSONObject ?: return null
        val a = o.optJSONArray("points") ?: return null
        val points = (0 until a.length()).map { i -> (a.opt(i) as? Number)?.toFloat()?.takeIf { it.isFinite() }?.coerceIn(-1f, 2f) }
        val radius = num(o, "radius", MIN_BRUSH_RADIUS, MAX_BRUSH_RADIUS)
        if (radius == null || points.size < 2 || points.size % 2 != 0 || points.any { it == null }) return null
        return BrushStroke(
            id = (o.opt("id") as? String)?.takeIf { it.isNotEmpty() && it.length <= 64 } ?: newId(), erase = o.opt("erase") == true, auto = o.opt("auto") == true, radius = radius,
            hardness = num(o, "hardness", 0f, 100f) ?: 50f, flow = num(o, "flow", 1f, 100f) ?: 100f,
            points = points.map { it!! },
        )
    }

    private fun parseShape(s: JSONObject?, brush: Boolean): MaskShape? {
        if (s == null) return null
        fun f(k: String, min: Float = -1f, max: Float = 2f) = num(s, k, min, max)
        return when (s.optString("kind")) {
            "linear" -> MaskShape.Linear(
                f("x0") ?: return null, f("y0") ?: return null, f("x1") ?: return null, f("y1") ?: return null,
                f("curve", -100f, 100f) ?: 0f, // older files: straight
            )
            "radial" -> MaskShape.Radial(
                f("cx") ?: return null, f("cy") ?: return null, f("rx", 0.005f, 3f) ?: return null, f("ry", 0.005f, 3f) ?: return null,
                f("angle", -360f, 360f) ?: return null, f("feather", 0f, 100f) ?: return null,
            )
            "stripe" -> MaskShape.Stripe(
                f("cx") ?: return null, f("cy") ?: return null, f("rx", 0.005f, 3f) ?: return null, f("ry", 0.002f, 3f) ?: return null,
                f("angle", -360f, 360f) ?: return null, f("feather", 0f, 100f) ?: return null,
                f("bend", -100f, 100f) ?: 0f, f("taper", -100f, 100f) ?: 0f,
            )
            "brush" -> if (brush) MaskShape.Brush else null
            else -> null
        }
    }

    private fun num(o: JSONObject, k: String, min: Float, max: Float): Float? {
        val v = o.opt(k) as? Number ?: return null
        val f = v.toFloat()
        return if (f.isFinite()) f.coerceIn(min, max) else null
    }
}
