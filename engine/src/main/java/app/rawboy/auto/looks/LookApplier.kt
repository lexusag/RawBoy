package app.rawboy.auto.looks

import app.rawboy.auto.analysis.AutoTone
import app.rawboy.auto.analysis.NoiseLevel
import app.rawboy.auto.analysis.Warmth
import app.rawboy.develop.CropRect
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.withCrop
import app.rawboy.develop.Preset
import app.rawboy.develop.PresetGroup
import app.rawboy.develop.Presets
import kotlin.math.abs
import kotlin.math.pow
import kotlin.math.roundToInt

/**
 * The user's controls on top of the auto develop and the look; all 0 = as suggested. [brightness] -100..100 shifts
 * exposure; [warmth] -100..100 warms or cools; [tint] -50..50 (+ = magenta), [contrast] -50..50, [lumaContrast] -50..50 (contrast on luminance only, colour saturation holds), [saturation]
 * -100..100 and [grain] -50..50 are added to the slider values the auto develop and the look arrive at, except negative
 * [saturation], which moves the saturation they arrive at towards -100 (-100 = black and white). [denoise] -100..100
 * shifts the auto luma and colour denoise, colour first (see [LookApplier.denoise]).
 * [rotation] is clockwise quarter turns (0..3) on top of the photo's own orientation. [straighten] (degrees, -45..45)
 * adds to the develop's straighten angle and [crop] (fractions of the rotated + straightened frame, null = the whole
 * frame) replaces its crop: Auto's Crop & rotate.
 */
data class Adjustments(
    val brightness: Float = 0f,
    val warmth: Float = 0f,
    val tint: Float = 0f,
    val contrast: Float = 0f,
    val lumaContrast: Float = 0f,
    val saturation: Float = 0f,
    val grain: Float = 0f,
    val denoise: Float = 0f,
    val rotation: Int = 0,
    val straighten: Float = 0f,
    val crop: CropRect? = null,
) {
    companion object {
        val NONE = Adjustments()
    }
}

/** Combines the auto develop with a look and the user's [Adjustments]. */
object LookApplier {
    const val DEFAULT_STRENGTH = 100f

    /** Brightness ±100 = ±3 EV on top of auto exposure (RawBoy Camera also shoots with it as AE compensation). */
    const val BRIGHTNESS_EV = 3f

    /** Warmth ±100 = temperature x2 / ÷2 on top of the auto white balance (tint follows, see [Warmth]). */
    private const val WARMTH_RANGE = 2f

    /** The most Denoise +100 adds to the auto luma denoise (colour denoise gets +100). */
    private const val LUMA_DENOISE_MAX_SHIFT = 60f

    /**
     * (luma, colour) denoise for [p]'s auto values with the Denoise adjustment [adjust] -100..100 on top. Colour noise
     * (blotches) goes first, as it costs little detail: above 0 colour denoise rises fast (ease-out, +100 at the top) and luma
     * slowly (t², +[LUMA_DENOISE_MAX_SHIFT] at the top); below 0 luma drops fast and colour slowly, both off at -100.
     * A colour denoise that follows luma (null) gets its own value once Denoise moves.
     */
    internal fun denoise(p: DevelopParams, adjust: Float): Pair<Float, Float?> {
        if (adjust == 0f) return p.denoise to p.colorDenoise
        val t = (abs(adjust) / 100f).coerceAtMost(1f)
        val fast = 1f - (1f - t) * (1f - t)
        val slow = t * t
        val (luma, color) = if (adjust > 0f) LUMA_DENOISE_MAX_SHIFT * slow to 100f * fast else -100f * fast to -100f * slow
        return (p.denoise + luma).coerceIn(0f, 100f) to ((p.colorDenoise ?: p.denoise) + color).coerceIn(0f, 100f)
    }

    /** Recomputes base denoise for the final [exposure] and [shadows] when auto denoise is active ([noise] or [iso]). */
    private fun denoiseBase(p: DevelopParams, exposure: Float, shadows: Float, noise: NoiseLevel, iso: Float): DevelopParams {
        if (p.displaySource || (!noise.measured && iso <= 0f)) return p
        val (luma, color) = AutoTone.autoDenoise(noise, iso, exposure, shadows)
        return p.copy(denoise = luma, colorDenoise = color)
    }

    /** [p] with a look's own denoise [boost] on top of the auto one; display sources get none. */
    private fun boosted(p: DevelopParams, boost: Float): DevelopParams {
        if (p.displaySource || boost == 0f) return p
        val (luma, color) = denoise(p, boost)
        return p.copy(denoise = luma, colorDenoise = color)
    }

    /**
     * [strength] 0..100 scales the LUT and every adjustment of [look] (0 = the auto
     * develop alone); [adjust] comes on top, at full strength. When [noise] or [iso] is supplied, the base denoise
     * adapts to the final exposure and shadows before [adjust.denoise] is applied on top.
     */
    fun apply(
        base: DevelopParams,
        look: Look,
        strength: Float,
        adjust: Adjustments,
        hasFace: Boolean,
        noise: NoiseLevel = NoiseLevel.NONE,
        iso: Float = 0f,
    ): DevelopParams {
        val k = strength / 100f
        val exposure = (base.exposure + look.exposure * k + adjust.brightness / 100f * BRIGHTNESS_EV).coerceIn(-5f, 5f)
        fun add(value: Float, delta: Float, min: Float = -100f, max: Float = 100f) = (value + delta * k).coerceIn(min, max)
        val shadows = add(base.shadows, look.shadows)
        val lookDenoised = boosted(denoiseBase(base, exposure, shadows, noise, iso), look.denoiseBoost * k)
        val (lumaDenoise, colorDenoise) = denoise(lookDenoised, adjust.denoise)
        val developed = base.copy(
            exposure = exposure,
            contrast = (base.contrast + look.contrast * k + adjust.contrast).coerceIn(-100f, 100f),
            lumaContrast = (base.lumaContrast + look.lumaContrast * k + adjust.lumaContrast).coerceIn(-100f, 100f),
            saturation = saturation(base.saturation + look.saturation * k, adjust.saturation),
            denoise = lumaDenoise,
            colorDenoise = colorDenoise,
            highlights = add(base.highlights, look.highlights),
            shadows = shadows,
            blacks = add(base.blacks, look.blacks),
            whites = add(base.whites, look.whites),
            grain = (base.grain + look.grain * k + adjust.grain).coerceIn(0f, 100f),
            sharpening = if (base.displaySource) base.sharpening else add(base.sharpening, look.sharpening, 0f, 100f),
            localContrast = add(base.localContrast, look.localContrast),
            bloom = add(base.bloom, look.bloom, 0f),
            highpassContrast = add(base.highpassContrast, look.highpass),
            vignetteAmount = add(base.vignetteAmount, look.vignette),
            temperature = (base.temperature + look.warmth * k).coerceIn(Warmth.MIN_KELVIN, Warmth.MAX_KELVIN),
            skinRetouch = if (hasFace) add(base.skinRetouch, look.portraitRetouch, 0f) else base.skinRetouch,
            lut = if (k > 0f) look.lutId else null,
            lutAmount = look.lutAmount * k,
            // A film look renders the stock in place of AgX; Strength blends it with the AgX render.
            film = if (k > 0f) look.film else null,
            filmAmount = 100f * k,
            // A film look's grain is the stock's (AgX grain isn't rendered): Grain -50..50 scales it 0..2x.
            filmGrain = (look.filmGrain * (1f + adjust.grain / 50f)).coerceIn(0f, 200f),
            halation = look.halation,
            rotation = Math.floorMod(base.rotation + adjust.rotation, 4),
        )
        val warmed = Warmth.shift(framed(developed, adjust), WARMTH_RANGE.pow(adjust.warmth / 100f))
        return if (adjust.tint == 0f) warmed else warmed.copy(tint = (warmed.tint + adjust.tint).coerceIn(-100f, 100f))
    }

    /** [p] straightened and cropped by [adjust] (Auto's Crop & rotate); [p] itself when it sets neither. */
    private fun framed(p: DevelopParams, adjust: Adjustments): DevelopParams {
        if (adjust.straighten == 0f && adjust.crop == null) return p
        val straightened = if (adjust.straighten == 0f) p else p.copy(straighten = (p.straighten + adjust.straighten).coerceIn(-45f, 45f))
        return adjust.crop?.let { straightened.withCrop(it) } ?: straightened
    }

    /**
     * A RawBoy preset in place of a look: [base] (the auto develop) with every field the preset holds, exactly as RawBoy
     * applies it (tone mapper, film, LUT, colour, detail, retouch, lens corrections, gradient masks...), then [adjust]
     * on top as with a look. Fields the preset leaves out keep the auto develop's values; there is no Strength.
     * Denoise, Color denoise and sharpening come from the auto develop, measured on this photo (its ISO, exposure and
     * shadows), unless the preset holds the Denoise & sharpening group; the Denoise adjustment works on top either way.
     */
    fun applyPreset(
        base: DevelopParams,
        preset: Preset,
        adjust: Adjustments,
        noise: NoiseLevel = NoiseLevel.NONE,
        iso: Float = 0f,
    ): DevelopParams = adjusted(
        Presets.apply(preset, base),
        adjust,
        noise = if (PresetGroup.DENOISE in preset.groups) NoiseLevel.NONE else noise,
        iso = if (PresetGroup.DENOISE in preset.groups) 0f else iso,
    )

    /**
     * A whole develop from RawBoy ("Send to Auto", [app.rawboy.develop.Edits]) in place of a look: [edits] exactly as
     * RawBoy rendered them, denoise, sharpening, crop, masks and light leaks included, with [adjust] on top as with a
     * preset. Port of web's applyEditsDevelop.
     */
    fun applyEdits(edits: DevelopParams, adjust: Adjustments): DevelopParams = adjusted(edits, adjust)

    /** [p] with [adjust] on top (a preset's or RawBoy edits' develop). */
    private fun adjusted(
        p: DevelopParams,
        adjust: Adjustments,
        noise: NoiseLevel = NoiseLevel.NONE,
        iso: Float = 0f,
        boost: Float = 0f,
    ): DevelopParams {
        val exposure = (p.exposure + adjust.brightness / 100f * BRIGHTNESS_EV).coerceIn(-5f, 5f)
        val measured = denoiseBase(p, exposure, p.shadows, noise, iso)
        val (lumaDenoise, colorDenoise) = denoise(if (measured === p) p else boosted(measured, boost), adjust.denoise)
        val developed = p.copy(
            exposure = exposure,
            contrast = (p.contrast + adjust.contrast).coerceIn(-100f, 100f),
            lumaContrast = (p.lumaContrast + adjust.lumaContrast).coerceIn(-100f, 100f),
            saturation = saturation(p.saturation, adjust.saturation),
            denoise = lumaDenoise,
            colorDenoise = colorDenoise,
            // With a film stock its grain is the one rendered, so Grain scales that one, as in Film mode.
            grain = if (p.film != null) p.grain else (p.grain + adjust.grain).coerceIn(0f, 100f),
            filmGrain = if (p.film != null) (p.filmGrain * (1f + adjust.grain / 50f)).coerceIn(0f, 200f) else p.filmGrain,
            rotation = Math.floorMod(p.rotation + adjust.rotation, 4),
        )
        val warmed = Warmth.shift(framed(developed, adjust), WARMTH_RANGE.pow(adjust.warmth / 100f))
        return if (adjust.tint == 0f) warmed else warmed.copy(tint = (warmed.tint + adjust.tint).coerceIn(-100f, 100f))
    }

    /**
     * A photo's whole develop: [preset] (a RawBoy preset, see [applyPreset]) or else [look] (see [apply]), then its lens
     * preset ([Preset.isLensPreset], or null), which changes only the lens corrections: the profile switch, distortion, chromatic aberration,
     * vignette radius and vignetting. A look's own vignette stays on top of the lens preset's vignetting; a RawBoy
     * preset's Lens group gives way to the lens preset.
     */
    fun develop(
        base: DevelopParams,
        look: Look,
        strength: Float,
        adjust: Adjustments,
        hasFace: Boolean,
        preset: Preset?,
        lensPreset: Preset?,
        noise: NoiseLevel = NoiseLevel.NONE,
        iso: Float = 0f,
    ): DevelopParams {
        val developed = if (preset != null) applyPreset(base, preset, adjust, noise, iso) else apply(base, look, strength, adjust, hasFace, noise, iso)
        if (lensPreset == null) return developed
        val lens = Presets.apply(lensPreset, base)
        val lookVignette = if (preset != null) 0f else developed.vignetteAmount - base.vignetteAmount
        return developed.copy(
            lensProfile = lens.lensProfile,
            lensDistortion = lens.lensDistortion,
            lensAnamorphic = lens.lensAnamorphic,
            lensFisheye = lens.lensFisheye,
            lensFisheyeFov = lens.lensFisheyeFov,
            lensFisheyeAuto = lens.lensFisheyeAuto,
            lensFisheyeCircle = lens.lensFisheyeCircle,
            lensFisheyeX = lens.lensFisheyeX,
            lensFisheyeY = lens.lensFisheyeY,
            lensCrop = lens.lensCrop,
            caRed = lens.caRed,
            caBlue = lens.caBlue,
            vignetteAmount = (lens.vignetteAmount + lookVignette).coerceIn(-100f, 100f),
            vignetteMidpoint = lens.vignetteMidpoint,
        )
    }

    /**
     * Positive [adjust] adds to the auto + look saturation; negative scales it towards -100, so the slider's bottom is
     * black and white whatever the auto develop and the look added (an offset left ~30% of the colour).
     */
    private fun saturation(combined: Float, adjust: Float): Float {
        val c = combined.coerceIn(-100f, 100f)
        return if (adjust >= 0f) (c + adjust).coerceIn(-100f, 100f) else c + (-100f - c) * (-adjust / 100f).coerceAtMost(1f)
    }

    /**
     * Warmth and tint adjustments that make [unadjusted] (the develop before adjustments) render with [kelvin] and [tint].
     */
    fun whiteBalanceAdjust(unadjusted: DevelopParams, kelvin: Float, tint: Float): Pair<Float, Float> {
        val factor = if (unadjusted.temperature > 0f) kelvin / unadjusted.temperature else 1f
        if (factor <= 0f || !factor.isFinite()) return 0f to 0f
        val warmth = (100f * kotlin.math.ln(factor) / kotlin.math.ln(WARMTH_RANGE)).roundToInt().coerceIn(-100, 100).toFloat()
        val warmed = Warmth.shift(unadjusted, WARMTH_RANGE.pow(warmth / 100f))
        val tintDelta = (tint - warmed.tint).roundToInt().coerceIn(-50, 50).toFloat()
        return warmth to tintDelta
    }
}
