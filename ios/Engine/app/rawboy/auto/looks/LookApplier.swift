import Foundation

/**
 * The user's controls on top of the auto develop and the look; all 0 = as suggested. [brightness] -100..100 shifts
 * exposure; [warmth] -100..100 warms or cools; [tint] -50..50 (+ = magenta), [contrast] -50..50, [lumaContrast] -50..50 (contrast on luminance only, colour saturation holds), [saturation]
 * -100..100 and [grain] -50..50 are added to the slider values the auto develop and the look arrive at, except negative
 * [saturation], which moves the saturation they arrive at towards -100 (-100 = black and white). [denoise] -100..100
 * shifts the auto luma and colour denoise, colour first (see LookApplier.denoise). [retouch] 0..100 adds Portrait retouch
 * (a natural skin retouch, see PortraitRetouch) on top of what the look or preset sets. [rotation] is clockwise quarter turns (0..3) on top of the photo's own orientation. [straighten] (degrees, -45..45)
 * adds to the develop's straighten angle and [crop] (fractions of the rotated + straightened frame, nil = the whole
 * frame) replaces its crop: Auto's Crop & rotate.
 */
public struct Adjustments: Equatable, Sendable {
    public var brightness: Float = 0
    public var warmth: Float = 0
    public var tint: Float = 0
    public var contrast: Float = 0
    public var lumaContrast: Float = 0
    public var saturation: Float = 0
    public var grain: Float = 0
    public var denoise: Float = 0
    public var aiDenoise: Float = 0
    public var retouch: Float = 0
    public var rotation: Int = 0
    public var straighten: Float = 0
    public var crop: CropRect?

    public init(brightness: Float = 0, warmth: Float = 0, tint: Float = 0, contrast: Float = 0, lumaContrast: Float = 0, saturation: Float = 0,
                grain: Float = 0, denoise: Float = 0, aiDenoise: Float = 0, retouch: Float = 0, rotation: Int = 0, straighten: Float = 0, crop: CropRect? = nil) {
        self.brightness = brightness
        self.warmth = warmth
        self.tint = tint
        self.contrast = contrast
        self.lumaContrast = lumaContrast
        self.saturation = saturation
        self.grain = grain
        self.denoise = denoise
        self.aiDenoise = aiDenoise
        self.retouch = retouch
        self.rotation = rotation
        self.straighten = straighten
        self.crop = crop
    }

    public static let none = Adjustments()

    /** Slider ranges shared by Auto's UI and RawBoy Desktop's assistant validation. */
    public static let strengthRange: ClosedRange<Float> = 0...100
    public static let brightnessRange: ClosedRange<Float> = -100...100
    public static let contrastRange: ClosedRange<Float> = -50...50
    public static let lumaContrastRange: ClosedRange<Float> = -50...50
    public static let warmthRange: ClosedRange<Float> = -100...100
    public static let tintRange: ClosedRange<Float> = -50...50
    public static let saturationRange: ClosedRange<Float> = -100...100
    public static let grainRange: ClosedRange<Float> = -50...50
    public static let denoiseRange: ClosedRange<Float> = -100...100
    public static let aiDenoiseRange: ClosedRange<Float> = 0...100
    public static let retouchRange: ClosedRange<Float> = 0...100
    public static let straightenRange: ClosedRange<Float> = -45...45
}

/** Combines the auto develop with a look and the user's Adjustments. */
public enum LookApplier {
    public static let defaultStrength: Float = 100

    /** Brightness ±100 = ±3 EV on top of auto exposure. */
    public static let brightnessEv: Float = 3

    /** Warmth ±100 = temperature x2 / ÷2 on top of the auto white balance (tint follows, see Warmth). */
    private static let warmthRange: Float = 2

    /** The most Denoise +100 adds to the auto luma denoise (colour denoise gets +100). */
    private static let lumaDenoiseMaxShift: Float = 60

    /**
     * (luma, colour) denoise for [p]'s auto values with the Denoise adjustment [adjust] -100..100 on top. Colour noise
     * (blotches) goes first, as it costs little detail: above 0 colour denoise rises fast (ease-out, +100 at the top) and
     * luma slowly (t², +lumaDenoiseMaxShift at the top); below 0 luma drops fast and colour slowly, both off at -100.
     * A colour denoise that follows luma (nil) gets its own value once Denoise moves.
     */
    static func denoise(_ p: DevelopParams, adjust: Float) -> (Float, Float?) {
        if adjust == 0 { return (p.denoise, p.colorDenoise) }
        let t = min(1, abs(adjust) / 100)
        let fast = 1 - (1 - t) * (1 - t)
        let slow = t * t
        let (luma, color) = adjust > 0 ? (lumaDenoiseMaxShift * slow, 100 * fast) : (-100 * fast, -100 * slow)
        return ((p.denoise + luma).clamped(0, 100), ((p.colorDenoise ?? p.denoise) + color).clamped(0, 100))
    }

    /** Recomputes base denoise for the final [exposure] and [shadows] when auto denoise is active ([noise] or [iso]). */
    private static func denoiseBase(_ p: DevelopParams, exposure: Float, shadows: Float,
                                    noise: NoiseLevel, iso: Float) -> DevelopParams {
        guard !p.displaySource && (noise.measured || iso > 0) else { return p }
        var d = p
        (d.denoise, d.colorDenoise) = AutoTone.autoDenoise(noise, iso: iso, exposure: exposure, shadows: shadows)
        return d
    }

    /**
     * [strength] 0..100 scales the LUT and every adjustment of [look] (0 = the auto
     * develop alone); [adjust] comes on top, at full strength. When [noise] or [iso] is supplied, the base denoise
     * adapts to the final exposure and shadows before [adjust.denoise] is applied on top.
     */
    public static func apply(_ base: DevelopParams, look: Look, strength: Float, adjust: Adjustments,
                             hasFace: Bool, noise: NoiseLevel = .none, iso: Float = 0) -> DevelopParams {
        let k = strength / 100
        func add(_ value: Float, _ delta: Float, _ lo: Float = -100, _ hi: Float = 100) -> Float {
            (value + delta * k).clamped(lo, hi)
        }
        var d = base
        let exposure = (base.exposure + look.exposure * k + adjust.brightness / 100 * brightnessEv).clamped(-5, 5)
        let shadows = add(base.shadows, look.shadows)
        d.exposure = exposure
        d.contrast = (base.contrast + look.contrast * k + adjust.contrast).clamped(-100, 100)
        d.lumaContrast = (base.lumaContrast + look.lumaContrast * k + adjust.lumaContrast).clamped(-100, 100)
        d.saturation = saturation(base.saturation + look.saturation * k, adjust.saturation)
        var lookDenoised = denoiseBase(base, exposure: exposure, shadows: shadows, noise: noise, iso: iso)
        // The look's own denoise on top of the auto one; display sources get none.
        if !base.displaySource && look.denoiseBoost != 0 && k > 0 {
            (lookDenoised.denoise, lookDenoised.colorDenoise) = denoise(lookDenoised, adjust: look.denoiseBoost * k)
        }
        (d.denoise, d.colorDenoise) = denoise(lookDenoised, adjust: adjust.denoise)
        d.aiDenoise = (base.aiDenoise + adjust.aiDenoise).clamped(0, 100)
        d.highlights = add(base.highlights, look.highlights)
        d.shadows = shadows
        d.blacks = add(base.blacks, look.blacks)
        d.whites = add(base.whites, look.whites)
        d.grain = (base.grain + look.grain * k + adjust.grain).clamped(0, 100)
        d.sharpening = base.displaySource ? base.sharpening : add(base.sharpening, look.sharpening, 0, 100)
        d.localContrast = add(base.localContrast, look.localContrast)
        d.bloom = add(base.bloom, look.bloom, 0)
        d.highpassContrast = add(base.highpassContrast, look.highpass)
        d.vignetteAmount = add(base.vignetteAmount, look.vignette)
        d.temperature = (base.temperature + look.warmth * k).clamped(Warmth.minKelvin, Warmth.maxKelvin)
        d.skinRetouch = hasFace ? add(base.skinRetouch, look.portraitRetouch, 0) : base.skinRetouch
        d.portraitRetouch = (base.portraitRetouch + adjust.retouch).clamped(0, 100)
        d.lut = k > 0 ? look.lutId : nil
        d.lutAmount = look.lutAmount * k
        // A film look renders the stock in place of AgX; Strength blends it with the AgX render.
        d.film = k > 0 ? look.film : nil
        d.filmAmount = 100 * k
        // A film look's grain is the stock's (AgX grain isn't rendered): Grain -50..50 scales it 0..2x.
        d.filmGrain = (look.filmGrain * (1 + adjust.grain / 50)).clamped(0, 200)
        d.halation = look.halation
        d.rotation = ((base.rotation + adjust.rotation) % 4 + 4) % 4
        var warmed = Warmth.shift(framed(d, adjust), powf(warmthRange, adjust.warmth / 100))
        if adjust.tint != 0 { warmed.tint = (warmed.tint + adjust.tint).clamped(-100, 100) }
        return warmed
    }

    /** [p] straightened and cropped by [adjust] (Auto's Crop & rotate); [p] itself when it sets neither. */
    private static func framed(_ p: DevelopParams, _ adjust: Adjustments) -> DevelopParams {
        if adjust.straighten == 0 && adjust.crop == nil { return p }
        var d = p
        if adjust.straighten != 0 { d.straighten = (p.straighten + adjust.straighten).clamped(-45, 45) }
        return adjust.crop.map { d.withCrop($0) } ?? d
    }

    /**
     * A RawBoy preset in place of a look: [base] (the auto develop) with every field the preset holds, exactly as RawBoy
     * applies it (tone mapper, film, LUT, colour, detail, retouch, lens corrections, gradient masks...), then [adjust]
     * on top as with a look. Fields the preset leaves out keep the auto develop's values; there is no Strength.
     * Denoise, Color denoise and sharpening come from the auto develop, measured on this photo (its ISO, exposure and
     * shadows), unless the preset holds the Denoise & sharpening group; the Denoise adjustment works on top either way.
     */
    public static func applyPreset(_ base: DevelopParams, preset: Preset, adjust: Adjustments,
                                   noise: NoiseLevel = .none, iso: Float = 0) -> DevelopParams {
        let p = Presets.apply(preset, base)
        var d = p
        let exposure = (p.exposure + adjust.brightness / 100 * brightnessEv).clamped(-5, 5)
        d.exposure = exposure
        d.contrast = (p.contrast + adjust.contrast).clamped(-100, 100)
        d.lumaContrast = (p.lumaContrast + adjust.lumaContrast).clamped(-100, 100)
        d.saturation = saturation(p.saturation, adjust.saturation)
        let denoiseSrc = preset.groups.contains(.denoise) ? p : denoiseBase(p, exposure: exposure, shadows: p.shadows, noise: noise, iso: iso)
        (d.denoise, d.colorDenoise) = denoise(denoiseSrc, adjust: adjust.denoise)
        d.aiDenoise = (p.aiDenoise + adjust.aiDenoise).clamped(0, 100)
        d.portraitRetouch = (p.portraitRetouch + adjust.retouch).clamped(0, 100)
        // With a film stock its grain is the one rendered, so Grain scales that one, as in Film mode.
        if p.film != nil {
            d.filmGrain = (p.filmGrain * (1 + adjust.grain / 50)).clamped(0, 200)
        } else {
            d.grain = (p.grain + adjust.grain).clamped(0, 100)
        }
        d.rotation = ((p.rotation + adjust.rotation) % 4 + 4) % 4
        var warmed = Warmth.shift(framed(d, adjust), powf(warmthRange, adjust.warmth / 100))
        if adjust.tint != 0 { warmed.tint = (warmed.tint + adjust.tint).clamped(-100, 100) }
        return warmed
    }

    /**
     * A whole develop from Pro ("Back to Auto"; web's `applyEditsDevelop`) in place of a look: [edits] exactly as Pro
     * rendered them, denoise and sharpening included, with [adjust] on top as with a preset.
     */
    public static func applyEditsDevelop(_ edits: DevelopParams, adjust: Adjustments) -> DevelopParams {
        var d = edits
        d.exposure = (edits.exposure + adjust.brightness / 100 * brightnessEv).clamped(-5, 5)
        d.contrast = (edits.contrast + adjust.contrast).clamped(-100, 100)
        d.lumaContrast = (edits.lumaContrast + adjust.lumaContrast).clamped(-100, 100)
        d.saturation = saturation(edits.saturation, adjust.saturation)
        (d.denoise, d.colorDenoise) = denoise(edits, adjust: adjust.denoise)
        d.aiDenoise = (edits.aiDenoise + adjust.aiDenoise).clamped(0, 100)
        d.portraitRetouch = (edits.portraitRetouch + adjust.retouch).clamped(0, 100)
        if edits.film != nil {
            d.filmGrain = (edits.filmGrain * (1 + adjust.grain / 50)).clamped(0, 200)
        } else {
            d.grain = (edits.grain + adjust.grain).clamped(0, 100)
        }
        d.rotation = ((edits.rotation + adjust.rotation) % 4 + 4) % 4
        var warmed = Warmth.shift(framed(d, adjust), powf(warmthRange, adjust.warmth / 100))
        if adjust.tint != 0 { warmed.tint = (warmed.tint + adjust.tint).clamped(-100, 100) }
        return warmed
    }

    /**
     * A photo's whole develop: [preset] (a RawBoy preset, see [applyPreset]) or else [look] (see [apply]), then its lens
     * preset ([Preset.isLensPreset], or nil), which changes only the lens corrections: the profile switch, distortion, chromatic aberration,
     * vignette radius and vignetting. A look's own vignette stays on top of the lens preset's vignetting; a RawBoy
     * preset's Lens group gives way to the lens preset.
     */
    public static func develop(
        _ base: DevelopParams, look: Look, strength: Float, adjust: Adjustments, hasFace: Bool,
        preset: Preset?, lensPreset: Preset?, noise: NoiseLevel = .none, iso: Float = 0
    ) -> DevelopParams {
        let developed = preset.map { applyPreset(base, preset: $0, adjust: adjust, noise: noise, iso: iso) }
            ?? apply(base, look: look, strength: strength, adjust: adjust, hasFace: hasFace, noise: noise, iso: iso)
        guard let lensPreset else { return developed }
        let lens = Presets.apply(lensPreset, base)
        let lookVignette: Float = preset != nil ? 0 : developed.vignetteAmount - base.vignetteAmount
        var d = developed
        d.lensProfile = lens.lensProfile
        d.lensDistortion = lens.lensDistortion
        d.lensAnamorphic = lens.lensAnamorphic
        d.lensFisheye = lens.lensFisheye
        d.lensFisheyeFov = lens.lensFisheyeFov
        d.lensFisheyeAuto = lens.lensFisheyeAuto
        d.lensFisheyeCircle = lens.lensFisheyeCircle
        d.lensFisheyeX = lens.lensFisheyeX
        d.lensFisheyeY = lens.lensFisheyeY
        d.lensCrop = lens.lensCrop
        d.caRed = lens.caRed
        d.caBlue = lens.caBlue
        d.vignetteAmount = (lens.vignetteAmount + lookVignette).clamped(-100, 100)
        d.vignetteMidpoint = lens.vignetteMidpoint
        return d
    }

    /**
     * Positive [adjust] adds to the auto + look saturation; negative scales it towards -100, so the slider's bottom is
     * black and white whatever the auto develop and the look added (an offset left ~30% of the colour).
     */
    private static func saturation(_ combined: Float, _ adjust: Float) -> Float {
        let c = combined.clamped(-100, 100)
        return adjust >= 0 ? (c + adjust).clamped(-100, 100) : c + (-100 - c) * min(-adjust / 100, 1)
    }

    /**
     * Warmth and tint adjustments that make [unadjusted] (the develop before adjustments) render with [kelvin] and [tint].
     */
    public static func whiteBalanceAdjust(_ unadjusted: DevelopParams, kelvin: Float, tint: Float) -> (warmth: Float, tint: Float) {
        let factor = unadjusted.temperature > 0 ? kelvin / unadjusted.temperature : 1
        guard factor > 0, factor.isFinite else { return (0, 0) }
        let warmth = Float(Int((100 * log2(factor)).rounded())).clamped(-100, 100)
        let warmed = Warmth.shift(unadjusted, powf(warmthRange, warmth / 100))
        let tintDelta = Float(Int((tint - warmed.tint).rounded())).clamped(-50, 50)
        return (warmth, tintDelta)
    }
}
