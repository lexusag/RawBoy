package app.rawboy.camera.edit

import android.util.Half
import app.rawboy.develop.DevelopParams
import app.rawboy.gl.PreviewImage
import kotlin.math.abs
import kotlin.math.log2
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Evens out a series when edits are pasted over it (port of iOS `SeriesMatch.swift`). The camera meters every frame anew, so the
 * same +0.7 EV leaves one frame lighter than the next: each photo gets the exposure and white balance it takes to look like the
 * photo the edits came from.
 *
 * - Exposure: how far the brightness of the two photos, as shot, lies apart. The two histograms are slid over each other to where
 *   they cover each other best, so that a bright thing coming into the frame doesn't pull on it like a mean would.
 * - White balance: between two answers, the copied photo's white as it is (one light, the camera's guess wandered) and that white
 *   moved by as much as the camera's guess moved (the light changed). The colours of the pictures say where between.
 *
 * Photos of different scenes, a day and a night, stay as pasted. Pure, so the rules are tested without a screen.
 */
internal object SeriesMatch {
    data class White(val mired: Float, val tint: Float)

    /** What a photo looks like as shot. */
    data class Scene(
        /** Share of the photo by brightness as it was shot, [BINS_PER_EV] to an EV. */
        val levels: List<Float>,
        /** log2(R / B) of the photo's middle tones, white balanced as the camera did. */
        val warmth: Float,
        val iso: Float,
        /** The camera's guess of the light. */
        val light: White,
        val raw: Boolean,
    )

    /** The scene of the photo edits were copied from, with the white it was given. */
    data class Source(val scene: Scene, val white: White) {
        constructor(scene: Scene, edited: DevelopParams) : this(scene, White(1e6f / edited.temperature, edited.tint))
    }

    /** What a photo gets on top of the pasted values; [temperature] null: the white balance as pasted. */
    data class Change(val ev: Float = 0f, val temperature: Float? = null, val tint: Float = 0f) {
        val isNone: Boolean get() = ev == 0f && temperature == null

        fun applied(p: DevelopParams): DevelopParams {
            val lit = if (ev != 0f) p.copy(exposure = p.exposure + ev) else p
            return if (temperature != null) lit.copy(temperature = temperature, tint = tint) else lit
        }
    }

    private const val BINS_PER_EV = 8
    private const val MIN_LOG = -14f
    private const val MAX_LOG = 6f

    /** The most a photo is made lighter or darker: further apart it isn't the metering any more. */
    private const val MAX_EV = 1.5f

    /** Less of the two histograms on each other than this, at their best, are two scenes. */
    private const val SAME_SCENE = 0.6f

    /** Nor are they one with the light this far apart: 90 mired is day and a lamp, 16 times the ISO day and night. */
    private const val MAX_MIRED = 90f
    private const val MAX_ISO = 16f

    /** log2(R / B) per mired, from Planck's law at the middles of red and blue. */
    private const val WARMTH_PER_MIRED = 0.0111f

    /** From the photo's whole-image copy [base]; [asShot] is the file's own white, [shot] how it was developed. */
    fun scene(base: PreviewImage, asShot: DevelopParams, shot: DevelopParams, iso: Float, raw: Boolean): Scene {
        val px = base.pixels.duplicate().order(java.nio.ByteOrder.nativeOrder()).asShortBuffer()
        return scene(base.width, base.height, { Half.toFloat(px.get(it)) }, asShot, shot, iso, raw)
    }

    /** [at]: the linear values, three to a pixel. */
    fun scene(width: Int, height: Int, at: (Int) -> Float, asShot: DevelopParams, shot: DevelopParams, iso: Float, raw: Boolean): Scene {
        val bins = ((MAX_LOG - MIN_LOG) * BINS_PER_EV).toInt()
        val levels = FloatArray(bins)
        val tones = ArrayList<Pair<Float, Float>>()
        val clip = 0.8f * if (shot.clipLevel > 0) shot.clipLevel else 1f
        var count = 0
        // Every second pixel both ways is plenty.
        for (y in 0 until height step 2) for (x in 0 until width step 2) {
            val i = (y * width + x) * 3
            val r = at(i)
            val g = at(i + 1)
            val b = at(i + 2)
            val l = 0.2627f * r + 0.678f * g + 0.0593f * b
            if (!l.isFinite() || l <= 0) continue
            levels[((log2(l) + shot.exposure - MIN_LOG) * BINS_PER_EV).toInt().coerceIn(0, bins - 1)] += 1f
            count++
            // Blown light was made neutral by the decoder: it says nothing of the light's colour.
            if (r > 0 && b > 0 && max(r, max(g, b)) < clip) tones += l to log2(r / b)
        }
        tones.sortBy { it.first }
        val middle = tones.subList(tones.size / 4, max(tones.size * 9 / 10, tones.size / 4)).map { it.second }.sorted()
        return Scene(
            blurred(levels.map { it / max(count, 1) }), if (middle.isEmpty()) 0f else middle[middle.size / 2], iso, White(1e6f / asShot.temperature, asShot.tint), raw,
        )
    }

    /** Neighbouring tones count as nearly the same: a series is never pixel for pixel. */
    private fun blurred(h: List<Float>): List<Float> {
        val k = floatArrayOf(1f, 4f, 6f, 4f, 1f)
        return h.indices.map { i -> (-2..2).sumOf { d -> ((h.getOrNull(i + d) ?: 0f) * k[d + 2] / 16f).toDouble() }.toFloat() }
    }

    /**
     * What a photo pasted to [pasted] needs to look like the source; null when it is another scene. [exposure] and [white]: only
     * what was copied is ever touched, and never the white balance of a JPEG.
     */
    fun change(scene: Scene, to: Source, pasted: DevelopParams, exposure: Boolean, white: Boolean): Change? {
        val from = to.scene
        val apart = scene.light.mired - from.light.mired
        val raws = scene.raw && from.raw
        if (raws && abs(apart) > MAX_MIRED) return null
        if (scene.iso > 0 && from.iso > 0 && max(scene.iso / from.iso, from.iso / scene.iso) > MAX_ISO) return null
        val shift = shift(scene.levels, from.levels) ?: return null
        // In the ruler's steps, and to where the ruler goes.
        val ev = if (exposure) (pasted.exposure + EditDial.EXPOSURE.snapped(shift)).coerceIn(EditDial.EXPOSURE.limits) - pasted.exposure else 0f
        if (!white || !raws) return Change(ev)
        // How much of what the camera's guess moved was the light: all of it if the pictures' colours agree already.
        val follow = if (abs(apart) < 1) 0f else (1 + (scene.warmth - from.warmth) / (WARMTH_PER_MIRED * apart)).coerceIn(0f, 1f)
        val kelvin = EditDial.TEMPERATURE.snapped(1e6f / max(to.white.mired + follow * apart, 1f)).coerceIn(EditDial.TEMPERATURE.limits)
        if (abs(kelvin - pasted.temperature) < EditDial.TEMPERATURE.step) return Change(ev)
        return Change(ev, kelvin, (to.white.tint + follow * (scene.light.tint - from.light.tint)).roundToInt().toFloat().coerceIn(EditDial.TINT.limits))
    }

    /** How many EV [a] has to move to lie best on [b]; null when even then they have too little in common. */
    private fun shift(a: List<Float>, b: List<Float>): Float? {
        val reach = (MAX_EV * BINS_PER_EV).toInt()
        fun overlap(s: Int): Float = a.indices.sumOf { i -> min(a[i], b.getOrNull(i + s) ?: 0f).toDouble() }.toFloat()

        // Between two as good, the one that changes less.
        fun score(s: Int): Float = overlap(s) - 0.02f * abs(s) / BINS_PER_EV
        val best = (-reach..reach).maxBy(::score)
        if (overlap(best) < SAME_SCENE) return null
        // Between the bins, by the parabola through the best one and its neighbours.
        val l = score(best - 1)
        val r = score(best + 1)
        val bend = l - 2 * score(best) + r
        val part = if (bend < 0) (0.5f * (l - r) / bend).coerceIn(-0.5f, 0.5f) else 0f
        return ((best + part) / BINS_PER_EV).coerceIn(-MAX_EV, MAX_EV)
    }
}
