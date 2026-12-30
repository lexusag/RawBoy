package app.rawboy.camera.edit

import app.rawboy.camera.capture.DialMath
import app.rawboy.develop.DevelopParams
import app.rawboy.gl.ShaderParams
import java.util.Locale
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** The editor's tabs. */
enum class EditTab { LOOK, ADJUST, RETOUCH, CROP }

/** A tick of a ruler: [x] dp from the pointer, and the number under a major one. */
data class Tick(val x: Float, val label: String?)

/** A value the editor's ruler turns. */
interface RulerScale {
    /** How far an accessibility step goes. */
    val nudge: Float

    /** [turning]: under a finger, where the text keeps its width. */
    fun text(v: Float, turning: Boolean = false): String

    /** The value after the finger moved the ticks [travel] dp to the left from [start]: they follow the finger. */
    fun dragged(start: Float, travel: Float, range: ClosedFloatingPointRange<Float>): Float

    /** The ticks within [reach] dp of the pointer standing at [v]. */
    fun ticks(v: Float, reach: Float, range: ClosedFloatingPointRange<Float>): List<Tick>
}

/**
 * The editor's values and how their ruler turns (port of iOS `EditDial.swift`). A value is shown as its distance from the photo
 * as it was shot, so an untouched photo reads 0 everywhere whatever the camera's develop had set; only a raw's temperature, in
 * kelvin, and the values of Detail and the effects, which have no less than none, are shown as they are. What is stored stays
 * the absolute setting. Pure, so the rules are tested without a screen.
 */
enum class EditDial(
    /** English; the screen translates it. */
    val title: String,
    private val read: (DevelopParams) -> Float,
    private val write: (DevelopParams, Float) -> DevelopParams,
    /** The setting's own limits (Pro's sliders; the tint's are Lightroom's). Warmth's are of the value itself. */
    val limits: ClosedFloatingPointRange<Float> = -100f..100f,
) : RulerScale {
    EXPOSURE("Exposure", { it.exposure }, { p, v -> p.copy(exposure = v) }, -5f..5f),
    CONTRAST("Contrast", { it.contrast }, { p, v -> p.copy(contrast = v) }),
    HIGHLIGHTS("Highlights", { it.highlights }, { p, v -> p.copy(highlights = v) }),
    SHADOWS("Shadows", { it.shadows }, { p, v -> p.copy(shadows = v) }),
    WHITES("Whites", { it.whites }, { p, v -> p.copy(whites = v) }),
    BLACKS("Blacks", { it.blacks }, { p, v -> p.copy(blacks = v) }),

    /** A raw's white in kelvin. */
    TEMPERATURE("Warmth", { it.temperature }, { p, v -> p.copy(temperature = v) }, 2000f..12000f),

    /** A JPEG's: warmer or colder than it is. Its own white is already part of the picture, so kelvin would promise too much. */
    WARMTH("Warmth", { it.temperature }, { p, v -> p.copy(temperature = v) }),
    TINT("Tint", { it.tint }, { p, v -> p.copy(tint = v) }, -150f..150f),
    SATURATION("Saturation", { it.saturation }, { p, v -> p.copy(saturation = v) }),
    SHARPENING("Sharpening", { it.sharpening }, { p, v -> p.copy(sharpening = v) }, 0f..100f),
    NOISE("Noise", { it.denoise }, { p, v -> p.copy(denoise = v) }, 0f..100f),
    COLOR_NOISE("Color noise", { it.colorNoise }, { p, v -> p.copy(colorDenoise = v) }, 0f..100f),
    GRAIN("Grain", { it.grain }, { p, v -> p.copy(grain = v) }, 0f..100f),

    /** The grain of a photo with a film stock, which has its own in place of the other: 100 is the stock as it is. */
    FILM_GRAIN("Grain", { it.filmGrain }, { p, v -> p.copy(filmGrain = v) }, 0f..200f),
    BLOOM("Bloom", { it.bloom }, { p, v -> p.copy(bloom = v) }, 0f..100f),

    /** The glow of a film's base around strong light, as an effect of its own: with any film, or none. */
    HALATION("Halation", { if (it.extremeHalation) 100f else it.filmHalo }, { p, v -> p.copy(filmHalo = v, extremeHalation = false) }, 0f..100f),
    LOCAL_CONTRAST("Local contrast", { it.localContrast }, { p, v -> p.copy(localContrast = v) });

    val isEffect: Boolean get() = this == GRAIN || this == FILM_GRAIN || this == BLOOM || this == HALATION

    /** It is behind More. */
    val isRest: Boolean get() = this in REST

    /** Shown and turned as it is stored, from 0 up, not as a distance. */
    private val plain: Boolean get() = isEffect || this in DETAIL

    /** An effect a finished JPEG has already. */
    fun isBaked(effects: Set<BakedEffect>): Boolean = when (this) {
        GRAIN, FILM_GRAIN -> BakedEffect.GRAIN in effects
        BLOOM -> BakedEffect.BLOOM in effects
        HALATION -> BakedEffect.HALATION in effects
        else -> false
    }

    /** The dial for this one on a photo with other colours or another film. */
    fun on(raw: Boolean, base: DevelopParams): EditDial {
        if (this == GRAIN || this == FILM_GRAIN) return grain(base)
        if (this != TEMPERATURE && this != WARMTH && this != SATURATION) return this
        val have = color(raw, base)
        return if (this in have) this else have[0]
    }

    /** What lies between two numbers on the ruler: 1 EV, or 20 units. Two small ticks stand between them. */
    val major: Float get() = if (this == EXPOSURE) 1f else 20f

    /** The finest change the ruler makes. */
    val step: Float get() = when (this) {
        EXPOSURE -> 0.05f
        TEMPERATURE -> 50f
        else -> 1f
    }

    override val nudge: Float get() = when (this) {
        EXPOSURE -> 0.1f
        TEMPERATURE -> 200f
        else -> 5f
    }

    // ---- Reading and setting ----

    /** The setting itself. */
    fun stored(p: DevelopParams): Float = read(p)

    fun store(p: DevelopParams, v: Float): DevelopParams = write(p, v)

    /** The value of a photo nobody has touched. */
    fun home(shot: DevelopParams): Float = if (this == TEMPERATURE || plain) read(shot) else 0f

    /** Whether the photo has its shot's value. */
    fun isHome(p: DevelopParams, shot: DevelopParams): Boolean =
        if (this == TEMPERATURE || this == WARMTH || plain) read(p) == read(shot) else value(p, shot) == 0f

    fun value(p: DevelopParams, shot: DevelopParams): Float = when {
        this == TEMPERATURE || plain -> read(p)
        this == WARMTH -> snapped((1e6f / shot.temperature - 1e6f / p.temperature) / MIRED_PER_WARMTH)
        else -> snapped(read(p) - read(shot))
    }

    /** How far the value can go, both ways; always with [shot]'s own in it. */
    fun range(shot: DevelopParams): ClosedFloatingPointRange<Float> = when {
        this == TEMPERATURE -> min(limits.start, shot.temperature)..max(limits.endInclusive, shot.temperature)
        this == WARMTH || plain -> limits
        else -> {
            val at = read(shot).coerceIn(limits)
            (limits.start - at)..(limits.endInclusive - at)
        }
    }

    /**
     * [p] with [value]. At [home] it is exactly what the shot had. [stepped] false keeps what lies between two steps: the
     * picture under a finger, which would stand still for a frame or two at a slow turn.
     */
    fun set(value: Float, p: DevelopParams, shot: DevelopParams, stepped: Boolean = true): DevelopParams {
        val r = range(shot)
        val within = value.coerceIn(r)
        val v = if (stepped) snapped(within).coerceIn(r) else within
        // A photo shot with Extreme halation reads 100 here, and 100 is that again: Reset and the eye bring it back.
        if (this == HALATION && shot.extremeHalation && v >= r.endInclusive) return p.copy(filmHalo = shot.filmHalo, extremeHalation = true)
        fun nearShot() = stepped && abs(within - read(shot)) <= step / 2
        return when {
            this in DETAIL -> {
                // Without a value of its own the colour noise follows the other: turning that one must not move it.
                val pinned = if (this == NOISE) p.copy(colorDenoise = p.colorNoise) else p
                val set = write(pinned, if (nearShot()) read(shot) else v)
                if (set.denoise == shot.denoise && set.colorNoise == shot.colorNoise) set.copy(colorDenoise = shot.colorDenoise) else set
            }
            plain || this == TEMPERATURE -> write(p, if (nearShot()) read(shot) else v)
            this == WARMTH -> p.copy(temperature = if (v == 0f) shot.temperature else 1e6f / (1e6f / shot.temperature - v * MIRED_PER_WARMTH))
            else -> write(p, if (v == 0f) read(shot) else (read(shot) + v).coerceIn(limits))
        }
    }

    fun snapped(v: Float): Float {
        val s = Math.round(v / step) * step
        return if (abs(s) < step / 2) 0f else Math.round(s * 100f) / 100f
    }

    // ---- From one film to another ----

    /** Both grains are one to who turns them: the film's goes twice as far. */
    private val span: Float get() = if (this == FILM_GRAIN) 2f else 1f

    /** How far an effect was turned, the same number for either grain. */
    fun turned(p: DevelopParams, shot: DevelopParams): Float = if (isHome(p, shot)) 0f else (value(p, shot) - carried(shot)) / span

    /** The other way: [p] with an effect turned as far as [by]. */
    fun turn(by: Float, p: DevelopParams, shot: DevelopParams): DevelopParams = set(if (by == 0f) home(shot) else carried(shot) + by * span, p, shot)

    /** What a carried distance is counted from: Extreme halation reads 100, but the number turned to goes on from the film's own. */
    private fun carried(shot: DevelopParams): Float = if (this == HALATION && shot.extremeHalation) shot.filmHalo else home(shot)

    // ---- The ruler ----

    /** Where a value stands on the ruler, in dp; kelvin evenly to the eye, not by number. */
    private fun place(v: Float): Float =
        if (this == TEMPERATURE) -1e6f / v / MIRED_PER_MAJOR * MAJOR_SPACING else v / major * MAJOR_SPACING

    override fun dragged(start: Float, travel: Float, range: ClosedFloatingPointRange<Float>): Float {
        val to = if (this == TEMPERATURE) {
            val mired = 1e6f / start - travel / MAJOR_SPACING * MIRED_PER_MAJOR
            if (mired <= 1e6f / range.endInclusive) range.endInclusive else 1e6f / mired
        } else {
            start + travel / MAJOR_SPACING * major
        }
        return to.coerceIn(range)
    }

    override fun ticks(v: Float, reach: Float, range: ClosedFloatingPointRange<Float>): List<Tick> {
        if (this != TEMPERATURE) return evenTicks(v, reach, range, major, ::label)
        val here = place(v)
        val out = ArrayList<Tick>()
        for ((i, k) in KELVINS.withIndex()) {
            val x = place(k) - here
            if (abs(x) <= reach) out += Tick(x, "${k.toInt()}K")
            val next = KELVINS.getOrNull(i + 1) ?: break
            val gap = (place(next) - place(k)) / TICKS_PER_MAJOR
            for (n in 1 until TICKS_PER_MAJOR) if (abs(x + gap * n) <= reach) out += Tick(x + gap * n, null)
        }
        return out
    }

    // ---- Text ----

    /**
     * "+0.7", "−40", "0", "5200K": a real minus sign, and no more decimals than the value has. [turning]: always two for the
     * exposure, so the text doesn't change its width under a finger.
     */
    override fun text(v: Float, turning: Boolean): String {
        if (this == TEMPERATURE) return "${(v / 10f).roundToInt() * 10}K"
        val at = snapped(v)
        if (plain) return at.toInt().toString().let { if (turning) it.padStart(3, FIGURE_SPACE) else it }
        if (at == 0f) return if (turning && this == EXPOSURE) "0.00" else "0"
        val a = abs(at)
        val digits = if (this == EXPOSURE) {
            String.format(Locale.ROOT, "%.2f", a).let { if (!turning && it.endsWith("0")) it.dropLast(1) else it }
        } else {
            a.roundToInt().toString()
        }
        return (if (at < 0) MINUS else "+") + digits
    }

    /** The number under a major tick. */
    private fun label(index: Int): String =
        if (index == 0) "0" else (if (index < 0) MINUS else if (plain) "" else "+") + abs(index) * major.toInt()

    companion object {
        /** What Auto takes as the light. */
        val LIGHT = listOf(EXPOSURE, CONTRAST, HIGHLIGHTS, SHADOWS, WHITES, BLACKS)
        val DETAIL = listOf(SHARPENING, NOISE, COLOR_NOISE)

        /** Adjust after its first six dials, behind More. */
        val REST = listOf(WHITES, BLACKS, LOCAL_CONTRAST, TINT) + DETAIL

        /** The grain that shows on a photo with [base]'s film. */
        fun grain(base: DevelopParams): EditDial = if (base.film != null) FILM_GRAIN else GRAIN

        /** The effects of the Look tab. */
        fun effects(base: DevelopParams): List<EditDial> = listOf(grain(base), BLOOM, HALATION)

        /** The colour of [base]. A black and white photo has no saturation to turn: it would only bring colour back. */
        fun color(raw: Boolean, base: DevelopParams): List<EditDial> =
            listOf(if (raw) TEMPERATURE else WARMTH, TINT) + if (LookBase.isGrey(base)) emptyList() else listOf(SATURATION)

        /** The first row of the Adjust tab: what most photos need. */
        fun main(raw: Boolean, base: DevelopParams): List<EditDial> =
            listOf(EXPOSURE, CONTRAST, HIGHLIGHTS, SHADOWS) + color(raw, base).filter { it != TINT }

        /** What the white balance's picker sets. */
        fun white(raw: Boolean): List<EditDial> = listOf(if (raw) TEMPERATURE else WARMTH, TINT)

        /** Dp between two numbers on the ruler. */
        const val MAJOR_SPACING = 48f
        const val TICKS_PER_MAJOR = 3
        const val MINUS = "\u2212"

        /** As wide as a digit. */
        const val FIGURE_SPACE = '\u2007'

        /** Mireds (1e6 / K, in which equal steps look equal) between two ticks' worth of dp, and per unit of Warmth. */
        private const val MIRED_PER_MAJOR = 20f
        private const val MIRED_PER_WARMTH = 0.8f

        /** The kelvins with a number under them: round ones, far enough from each other to be read. */
        private val KELVINS = floatArrayOf(
            2000f, 2100f, 2200f, 2300f, 2400f, 2600f, 2800f, 3000f, 3200f, 3500f, 3800f, 4200f, 5000f, 6000f, 7000f, 9000f, 12000f,
        )

        /** Ticks of an even scale with a number, [label] of its index, every [major] units. */
        fun evenTicks(v: Float, reach: Float, range: ClosedFloatingPointRange<Float>, major: Float, label: (Int) -> String): List<Tick> {
            val per = major / TICKS_PER_MAJOR
            val spacing = MAJOR_SPACING / TICKS_PER_MAJOR
            val ends = ceil(range.start / per - 0.01f).toInt()..floor(range.endInclusive / per + 0.01f).toInt()
            val seen = DialMath.visible(v / per, spacing, reach, ends) ?: return emptyList()
            return seen.map { i -> Tick(DialMath.offset(i, v / per, spacing), if (i % TICKS_PER_MAJOR == 0) label(i / TICKS_PER_MAJOR) else null) }
        }
    }
}

/** The colour noise's own value, or the other's while it follows that. */
internal val DevelopParams.colorNoise: Float get() = colorDenoise ?: denoise

/** The strength of a look: 0..100. */
object StrengthScale : RulerScale {
    val RANGE = 0f..100f
    override val nudge = 5f

    fun snapped(v: Float): Float = v.roundToInt().toFloat().coerceIn(RANGE)

    override fun text(v: Float, turning: Boolean): String =
        v.roundToInt().toString().let { if (turning) it.padStart(3, EditDial.FIGURE_SPACE) else it }

    override fun dragged(start: Float, travel: Float, range: ClosedFloatingPointRange<Float>): Float =
        (start + travel / EditDial.MAJOR_SPACING * MAJOR).coerceIn(range)

    override fun ticks(v: Float, reach: Float, range: ClosedFloatingPointRange<Float>): List<Tick> =
        EditDial.evenTicks(v, reach, range, MAJOR) { (it * MAJOR.toInt()).toString() }

    private const val MAJOR = 20f
}
