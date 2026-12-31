import { NO_NOISE, autoDenoise, type NoiseLevel } from '../analysis/AutoTone';
import { Warmth } from '../analysis/Warmth';
import type { DevelopParams } from '../../develop/DevelopParams';
import { applyPreset, replacesLook, type Preset } from '../../develop/Presets';
import { lutIdOf, type Look } from './Look';
import { withCrop, type CropRect } from '../../develop/CropMath';

/**
 * The user's controls on top of the auto develop and the look; all 0 = as suggested. [brightness] -100..100 shifts
 * exposure; [warmth] -100..100 warms or cools; [tint] -50..50 (+ = magenta), [contrast] -50..50, [lumaContrast] -50..50 (contrast on luminance only, colour saturation holds), [saturation]
 * -100..100 and [grain] -50..50 are added to the slider values the auto develop and the look arrive at, except negative
 * [saturation], which moves the saturation they arrive at towards -100 (-100 = black and white). [denoise] -100..100
 * shifts the auto luma and colour denoise, colour first (see denoiseWith). [retouch] 0..100 adds Portrait retouch
 * (PortraitRetouch; 40 = about Reblum Natural 40) to what the look, preset or edits hold.
 * [rotation] is clockwise quarter turns (0..3) on top of the photo's own orientation. [straighten] (degrees, -45..45)
 * adds to the develop's straighten angle and [crop] (fractions of the rotated + straightened frame, null = the whole
 * frame) replaces its crop: Auto's Crop & rotate.
 */
export interface Adjustments {
  brightness: number;
  warmth: number;
  tint: number;
  contrast: number;
  lumaContrast: number;
  saturation: number;
  grain: number;
  denoise: number;
  aiDenoise: number;
  retouch: number;
  rotation: number;
  straighten: number;
  crop: CropRect | null;
}

export const NO_ADJUSTMENTS: Adjustments = { brightness: 0, warmth: 0, tint: 0, contrast: 0, lumaContrast: 0, saturation: 0, grain: 0, denoise: 0, aiDenoise: 0, retouch: 0, rotation: 0, straighten: 0, crop: null };

function sameCrop(a: CropRect | null, b: CropRect | null): boolean {
  if (!a || !b) return a === b;
  return a.left === b.left && a.top === b.top && a.right === b.right && a.bottom === b.bottom;
}

/** [p] straightened and cropped by [adjust] (Auto's Crop & rotate); [p] itself when it sets neither. */
function framed(p: DevelopParams, adjust: Adjustments): DevelopParams {
  if (adjust.straighten === 0 && !adjust.crop) return p;
  const straightened = adjust.straighten === 0 ? p : { ...p, straighten: Math.min(45, Math.max(-45, p.straighten + adjust.straighten)) };
  return adjust.crop ? withCrop(straightened, adjust.crop) : straightened;
}

export function sameAdjustments(a: Adjustments, b: Adjustments): boolean {
  return a.brightness === b.brightness && a.warmth === b.warmth && a.tint === b.tint
    && a.contrast === b.contrast && a.lumaContrast === b.lumaContrast && a.saturation === b.saturation && a.grain === b.grain && a.denoise === b.denoise
    && a.aiDenoise === b.aiDenoise && a.retouch === b.retouch && a.rotation === b.rotation && a.straighten === b.straighten && sameCrop(a.crop, b.crop);
}

/** Combines the auto develop with a look and the user's [Adjustments] (port of LookApplier.kt). */
export const DEFAULT_STRENGTH = 100;
/** Brightness ±100 = ±3 EV on top of auto exposure. */
const BRIGHTNESS_EV = 3;
/** Warmth ±100 = temperature x2 / ÷2 on top of the auto white balance (tint follows). */
const WARMTH_RANGE = 2;
/** The most Denoise +100 adds to the auto luma denoise (colour denoise gets +100). */
const LUMA_DENOISE_MAX_SHIFT = 60;

/**
 * [luma, colour] denoise for [p]'s auto values with the Denoise adjustment [adjust] -100..100 on top. Colour noise
 * (blotches) goes first, as it costs little detail: above 0 colour denoise rises fast (ease-out, +100 at the top) and
 * luma slowly (t², +LUMA_DENOISE_MAX_SHIFT at the top); below 0 luma drops fast and colour slowly, both off at -100.
 * A colour denoise that follows luma (null) gets its own value once Denoise moves.
 */
export function denoiseWith(p: DevelopParams, adjust: number): [number, number | null] {
  if (adjust === 0) return [p.denoise, p.colorDenoise];
  const t = Math.min(1, Math.abs(adjust) / 100);
  const fast = 1 - (1 - t) * (1 - t);
  const slow = t * t;
  const [luma, color] = adjust > 0 ? [LUMA_DENOISE_MAX_SHIFT * slow, 100 * fast] : [-100 * fast, -100 * slow];
  const clamp = (v: number) => Math.min(100, Math.max(0, v));
  return [clamp(p.denoise + luma), clamp((p.colorDenoise ?? p.denoise) + color)];
}

/**
 * Positive [adjust] adds to the auto + look saturation; negative scales it towards -100, so the slider's bottom is
 * black and white whatever the auto develop and the look added (an offset left ~30% of the colour).
 */
function saturation(combined: number, adjust: number): number {
  const c = Math.min(100, Math.max(-100, combined));
  if (adjust >= 0) return Math.min(100, c + adjust);
  return c + (-100 - c) * Math.min(1, -adjust / 100);
}

/** Recomputes base denoise for the final [exposure] and [shadows] when auto denoise is active ([noise] or [iso]). */
function denoiseBase(p: DevelopParams, exposure: number, shadows: number, noise: NoiseLevel, iso: number): DevelopParams {
  if (p.displaySource || (noise.luma <= 0 && iso <= 0)) return p;
  const [denoise, colorDenoise] = autoDenoise(noise, iso, exposure, shadows);
  return { ...p, denoise, colorDenoise };
}

/** [p] with a look's own denoise on top of the auto one; display sources get none. */
function boosted(p: DevelopParams, boost: number): DevelopParams {
  if (p.displaySource || boost === 0) return p;
  const [denoise, colorDenoise] = denoiseWith(p, boost);
  return { ...p, denoise, colorDenoise };
}

/**
 * [strength] 0..100 scales the LUT and every adjustment of [look] (0 = the auto develop alone); [adjust] comes on
 * top, at full strength. When [noise] or [iso] is supplied, the base denoise adapts to the final exposure and shadows
 * before [adjust.denoise] is applied on top.
 */
export function applyLook(
  base: DevelopParams, look: Look, strength: number, adjust: Adjustments, hasFace: boolean,
  noise: NoiseLevel = NO_NOISE, iso = 0,
): DevelopParams {
  const k = strength / 100;
  const clamp = (v: number, min: number, max: number) => Math.min(max, Math.max(min, v));
  const add = (value: number, delta: number, min = -100, max = 100) => clamp(value + delta * k, min, max);
  const exposure = clamp(base.exposure + look.exposure * k + (adjust.brightness / 100) * BRIGHTNESS_EV, -5, 5);
  const shadows = add(base.shadows, look.shadows);
  const lookDenoised = boosted(denoiseBase(base, exposure, shadows, noise, iso), look.denoiseBoost * k);
  const [denoise, colorDenoise] = denoiseWith(lookDenoised, adjust.denoise);
  const developed: DevelopParams = {
    ...base,
    exposure,
    contrast: clamp(base.contrast + look.contrast * k + adjust.contrast, -100, 100),
    lumaContrast: clamp(base.lumaContrast + look.lumaContrast * k + adjust.lumaContrast, -100, 100),
    saturation: saturation(base.saturation + look.saturation * k, adjust.saturation),
    denoise,
    colorDenoise,
    aiDenoise: clamp((base.aiDenoise ?? 0) + adjust.aiDenoise, 0, 100),
    highlights: add(base.highlights, look.highlights),
    shadows,
    blacks: add(base.blacks, look.blacks),
    whites: add(base.whites, look.whites),
    grain: clamp(base.grain + look.grain * k + adjust.grain, 0, 100),
    sharpening: base.displaySource ? base.sharpening : add(base.sharpening, look.sharpening, 0, 100),
    localContrast: add(base.localContrast, look.localContrast),
    bloom: add(base.bloom, look.bloom, 0),
    highpassContrast: add(base.highpassContrast, look.highpass),
    vignetteAmount: add(base.vignetteAmount, look.vignette),
    temperature: Math.min(Warmth.MAX_KELVIN, Math.max(Warmth.MIN_KELVIN, base.temperature + look.warmth * k)),
    skinRetouch: hasFace ? add(base.skinRetouch, look.portraitRetouch, 0) : base.skinRetouch,
    portraitRetouch: clamp(base.portraitRetouch + adjust.retouch, 0, 100),
    lut: k > 0 ? lutIdOf(look) : null,
    lutAmount: look.lutAmount * k,
    // A film look renders the stock in place of AgX; Strength blends it with the AgX render.
    film: k > 0 ? look.film : null,
    filmAmount: 100 * k,
    // A film look's grain is the stock's (AgX grain isn't rendered): Grain -50..50 scales it 0..2x.
    filmGrain: clamp(look.filmGrain * (1 + adjust.grain / 50), 0, 200),
    halation: look.halation,
    rotation: (((base.rotation + adjust.rotation) % 4) + 4) % 4,
  };
  const warmed = Warmth.shift(framed(developed, adjust), WARMTH_RANGE ** (adjust.warmth / 100));
  return adjust.tint === 0 ? warmed : { ...warmed, tint: clamp(warmed.tint + adjust.tint, -100, 100) };
}

/**
 * A RawBoy preset in place of a look: [base] (the auto develop) with every field the preset holds, exactly as RawBoy
 * applies it (tone mapper, film, LUT, colour, detail, retouch, lens corrections, gradient masks...), then [adjust] on
 * top as with a look. Fields the preset leaves out keep the auto develop's values; there is no Strength.
 * Denoise, Color denoise and sharpening come from the auto develop, measured on this photo (its ISO, exposure and
 * shadows), unless the preset holds the Denoise & sharpening group; the Denoise adjustment works on top either way.
 */
export function applyPresetDevelop(
  base: DevelopParams, preset: Preset, adjust: Adjustments,
  noise: NoiseLevel = NO_NOISE, iso = 0,
): DevelopParams {
  const hasDenoise = preset.groups.includes('denoise');
  return adjustDevelop(applyPreset(preset, base), adjust, hasDenoise ? NO_NOISE : noise, hasDenoise ? 0 : iso);
}

/**
 * A partial RawBoy preset (see replacesLook) on top of a look: [look] at [strength] as applyLook develops it, then only
 * the fields of the preset's groups, then [adjust]. Denoise and sharpening stay the auto develop's unless the preset
 * holds the Denoise & sharpening group.
 */
export function applyPresetOnLook(
  base: DevelopParams, look: Look, strength: number, adjust: Adjustments, hasFace: boolean, preset: Preset,
  noise: NoiseLevel = NO_NOISE, iso = 0,
): DevelopParams {
  const hasDenoise = preset.groups.includes('denoise');
  return adjustDevelop(
    applyPreset(preset, applyLook(base, look, strength, NO_ADJUSTMENTS, hasFace)),
    adjust,
    hasDenoise ? NO_NOISE : noise,
    hasDenoise ? 0 : iso,
    hasDenoise ? 0 : look.denoiseBoost * (strength / 100),
  );
}

/**
 * A whole develop from the RawBoy tab (web: "Back to Auto") in place of a look: [edits] exactly as RawBoy rendered them,
 * denoise and sharpening included, with [adjust] on top as with a preset.
 */
export function applyEditsDevelop(edits: DevelopParams, adjust: Adjustments): DevelopParams {
  return adjustDevelop(edits, adjust);
}

/** [p] with [adjust] on top. [boost] is the denoise of the look under [p], put back when the auto one is recomputed. */
function adjustDevelop(
  p: DevelopParams, adjust: Adjustments, noise: NoiseLevel = NO_NOISE, iso = 0, boost = 0,
): DevelopParams {
  const clamp = (v: number, min: number, max: number) => Math.min(max, Math.max(min, v));
  const exposure = clamp(p.exposure + (adjust.brightness / 100) * BRIGHTNESS_EV, -5, 5);
  const measured = denoiseBase(p, exposure, p.shadows, noise, iso);
  const [denoise, colorDenoise] = denoiseWith(measured === p ? p : boosted(measured, boost), adjust.denoise);
  const developed: DevelopParams = {
    ...p,
    exposure,
    contrast: clamp(p.contrast + adjust.contrast, -100, 100),
    lumaContrast: clamp(p.lumaContrast + adjust.lumaContrast, -100, 100),
    saturation: saturation(p.saturation, adjust.saturation),
    denoise,
    colorDenoise,
    aiDenoise: clamp((p.aiDenoise ?? 0) + adjust.aiDenoise, 0, 100),
    // With a film stock its grain is the one rendered, so Grain scales that one, as in Film mode.
    grain: p.film != null ? p.grain : clamp(p.grain + adjust.grain, 0, 100),
    filmGrain: p.film != null ? clamp(p.filmGrain * (1 + adjust.grain / 50), 0, 200) : p.filmGrain,
    portraitRetouch: clamp(p.portraitRetouch + adjust.retouch, 0, 100),
    rotation: (((p.rotation + adjust.rotation) % 4) + 4) % 4,
  };
  const warmed = Warmth.shift(framed(developed, adjust), WARMTH_RANGE ** (adjust.warmth / 100));
  return adjust.tint === 0 ? warmed : { ...warmed, tint: clamp(warmed.tint + adjust.tint, -100, 100) };
}

/**
 * A photo's whole develop: preset (a RawBoy preset with the Light group, see applyPresetDevelop) or else look (see
 * applyLook) with a partial preset's groups on top (applyPresetOnLook), then its lens preset (isLensPreset, or null),
 * which changes only the lens corrections: the profile switch, distortion, chromatic aberration, vignette radius and vignetting. A look's own vignette stays on top of the lens preset's vignetting; a RawBoy preset's Lens
 * group gives way to the lens preset.
 */
export function developAuto(
  base: DevelopParams,
  look: Look,
  strength: number,
  adjust: Adjustments,
  hasFace: boolean,
  preset: Preset | null,
  lensPreset: Preset | null,
  noise: NoiseLevel = NO_NOISE,
  iso = 0,
): DevelopParams {
  const whole = preset != null && replacesLook(preset);
  const developed = !preset ? applyLook(base, look, strength, adjust, hasFace, noise, iso)
    : whole ? applyPresetDevelop(base, preset, adjust, noise, iso)
    : applyPresetOnLook(base, look, strength, adjust, hasFace, preset, noise, iso);
  if (!lensPreset) return developed;
  const lens = applyPreset(lensPreset, base);
  const lookVignette = whole || preset?.groups.includes('lens') ? 0 : developed.vignetteAmount - base.vignetteAmount;
  return {
    ...developed,
    lensProfile: lens.lensProfile,
    lensDistortion: lens.lensDistortion,
    lensAnamorphic: lens.lensAnamorphic,
    lensFisheye: lens.lensFisheye,
    lensFisheyeFov: lens.lensFisheyeFov,
    lensFisheyeAuto: lens.lensFisheyeAuto,
    lensFisheyeCircle: lens.lensFisheyeCircle,
    lensFisheyeX: lens.lensFisheyeX,
    lensFisheyeY: lens.lensFisheyeY,
    lensCrop: lens.lensCrop,
    caRed: lens.caRed,
    caBlue: lens.caBlue,
    vignetteAmount: Math.min(100, Math.max(-100, lens.vignetteAmount + lookVignette)),
    vignetteMidpoint: lens.vignetteMidpoint,
  };
}

/**
 * Warmth and tint adjustments that make [unadjusted] (the develop before adjustments) render with [kelvin] and [tint].
 */
export function whiteBalanceAdjust(unadjusted: DevelopParams, kelvin: number, tint: number): Pick<Adjustments, 'warmth' | 'tint'> {
  const factor = unadjusted.temperature > 0 ? kelvin / unadjusted.temperature : 1;
  if (!(factor > 0) || !Number.isFinite(factor)) return { warmth: 0, tint: 0 };
  const warmth = Math.min(100, Math.max(-100, Math.round(100 * Math.log2(factor))));
  const warmed = Warmth.shift(unadjusted, WARMTH_RANGE ** (warmth / 100));
  const tintDelta = Math.min(50, Math.max(-50, Math.round(tint - warmed.tint)));
  return { warmth, tint: tintDelta };
}
