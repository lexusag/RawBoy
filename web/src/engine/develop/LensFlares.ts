import { mulberry32 } from './FilmLeaks';
import { newId } from './Masks';

/**
 * Lens flares (Pro): the light a lens scatters when a lamp or the sun shines into it, generated and laid over the
 * finished picture (shaders/lens_flare.glsl). They have a tab of their own in the Light tool beside Light leaks and
 * Effects, and some of them are one of the Censor's looks (Censor.ts).
 *
 * A flare is placed by its light: x, y in fractions of the decoded image (so it follows crop, rotation and lens
 * corrections, and may lie outside the frame), angle (degrees, clockwise) where its ghosts, streak or rays go, size as a
 * fraction of the image's long side. Everything random in it (blades, ghosts, orbs) comes from seed, the same on every
 * platform. intensity 0..100 (60 = as designed), softness 0..100, hue 0..360 and tint 0..100: how far the flare's own
 * colours go to that hue. hide: what lies under its bright parts is replaced by a smooth average of the photo first
 * (CensorPass), so nothing shows through.
 *
 * Flares belong to one photo's content: not carried over and never in presets; edits sidecars keep them.
 */
export type FlareType =
  | 'star' | 'ghosts' | 'hoop' | 'veil' | 'streak' | 'rainbow' | 'aperture' | 'orbs' | 'ball' | 'crescents' | 'dots' | 'rays';

export interface LensFlare {
  id: string;
  enabled: boolean;
  type: FlareType;
  x: number;
  y: number;
  angle: number;
  size: number;
  intensity: number;
  softness: number;
  hue: number;
  tint: number;
  seed: number;
  hide: boolean;
}

/** Order matches the LF_* constants in lens_flare.glsl. */
export const FLARE_TYPES: readonly FlareType[] = [
  'star', 'ghosts', 'hoop', 'veil', 'streak', 'rainbow', 'aperture', 'orbs', 'ball', 'crescents', 'dots', 'rays',
];

export const FLARE_LABELS: Record<FlareType, string> = {
  star: 'Sun star',
  ghosts: 'Ghost chain',
  hoop: 'Hoop',
  veil: 'Veiling glare',
  streak: 'Streak',
  rainbow: 'Rainbow arc',
  aperture: 'Aperture ghost',
  orbs: 'Dirty lens',
  ball: 'Sun ball',
  crescents: 'Crescents',
  dots: 'Sensor dots',
  rays: 'Light rays',
};

/** Uniform arrays in the shader are this long. */
export const MAX_FLARES = 4;
export const FLARE_SIZE_MIN = 0.05;
export const FLARE_SIZE_MAX = 3;
export const FLARE_DEFAULT_SIZE = 0.67;
export const FLARE_DEFAULT_INTENSITY = 60;
export const FLARE_DEFAULT_SOFTNESS = 25;
export const FLARE_DEFAULT_HUE = 30;

/** Types whose look depends on the direction (the others are the same all round). */
export const flareHasDirection = (t: FlareType): boolean => t !== 'veil' && t !== 'ball' && t !== 'orbs';

/** The direction from the light at image fractions ([x], [y]) through the photo's middle, degrees: where a real lens throws its ghosts. */
export function flareAngle(x: number, y: number, aspect: number): number {
  const dx = (0.5 - x) * aspect;
  const dy = 0.5 - y;
  return Math.hypot(dx, dy) < 1e-3 ? 0 : (Math.atan2(dy, dx) * 180) / Math.PI;
}

const TYPE_WEIGHTS: readonly (readonly [FlareType, number])[] = [
  ['star', 12], ['ghosts', 16], ['hoop', 6], ['veil', 12], ['streak', 10], ['rainbow', 6],
  ['aperture', 8], ['orbs', 8], ['ball', 8], ['crescents', 5], ['dots', 3], ['rays', 6],
];

/**
 * A random flare of [type] (or a weighted random type) on a photo of [aspect] (width / height) from [seed] (0..1): the
 * light near a corner or an edge, its ghosts through the photo's middle.
 */
export function randomFlare(type: FlareType | undefined, aspect: number, seed: number): LensFlare {
  const r = mulberry32(Math.floor(seed * 4294967296));
  let t: FlareType = type ?? 'star';
  const roll = r() * TYPE_WEIGHTS.reduce((s, [, w]) => s + w, 0);
  if (!type) {
    let x = roll;
    for (const [k, w] of TYPE_WEIGHTS) {
      if ((x -= w) < 0) {
        t = k;
        break;
      }
    }
  }
  const across = r();
  const x = across < 0.5 ? 0.08 + 0.24 * r() : 0.68 + 0.24 * r();
  const y = 0.06 + 0.32 * r();
  return {
    id: newId(),
    enabled: true,
    type: t,
    x,
    y,
    angle: Math.round(flareAngle(x, y, aspect) + (r() - 0.5) * (t === 'streak' ? 0 : 16)),
    size: FLARE_DEFAULT_SIZE * (0.85 + 0.5 * r()),
    intensity: FLARE_DEFAULT_INTENSITY,
    softness: Math.round(10 + 40 * r()),
    hue: FLARE_DEFAULT_HUE,
    tint: 0,
    seed: r(),
    hide: false,
  };
}

/** The same flare in the same place with other blades, ghosts and rays. */
export const newFlareVariation = (f: LensFlare, seed: number): LensFlare => ({ ...f, seed });

export const flareIsIdentity = (f: LensFlare): boolean => !f.enabled || f.intensity <= 0;

const num = (v: unknown, min: number, max: number): number | null =>
  typeof v === 'number' && Number.isFinite(v) ? Math.min(max, Math.max(min, v)) : null;

/** A flare from untrusted JSON with a fresh id, or null when it isn't one. Ranges are clamped. */
export function parseFlare(o: unknown): LensFlare | null {
  if (!o || typeof o !== 'object') return null;
  const s = o as Record<string, unknown>;
  if (!FLARE_TYPES.includes(s.type as FlareType)) return null;
  const [x, y] = [num(s.x, -2, 3), num(s.y, -2, 3)];
  if (x == null || y == null) return null;
  return {
    id: newId(),
    enabled: typeof s.enabled === 'boolean' ? s.enabled : true,
    type: s.type as FlareType,
    x,
    y,
    angle: num(s.angle, -360, 360) ?? 0,
    size: num(s.size, FLARE_SIZE_MIN, FLARE_SIZE_MAX) ?? FLARE_DEFAULT_SIZE,
    intensity: num(s.intensity, 0, 100) ?? FLARE_DEFAULT_INTENSITY,
    softness: num(s.softness, 0, 100) ?? FLARE_DEFAULT_SOFTNESS,
    hue: num(s.hue, 0, 360) ?? FLARE_DEFAULT_HUE,
    tint: num(s.tint, 0, 100) ?? 0,
    seed: num(s.seed, 0, 1) ?? 0,
    hide: s.hide === true,
  };
}

/** Flares from untrusted JSON: invalid ones are dropped, at most MAX_FLARES kept. */
export const parseFlares = (v: unknown): LensFlare[] =>
  (Array.isArray(v) ? v : []).map(parseFlare).filter((f): f is LensFlare => f != null).slice(0, MAX_FLARES);

/** The colour of [hue] (degrees) as exposure ratios: saturated, never quite zero, so strong light still burns to white. */
export function flareTint(hue: number): [number, number, number] {
  const h = (((hue % 360) + 360) % 360) / 60;
  const f = (n: number) => {
    const k = (n + h) % 6;
    return 1 - 0.88 * Math.max(0, Math.min(k, 4 - k, 1));
  };
  return [f(5), f(3), f(1)];
}

/** CSS colour of a hue, for the Colour slider and swatches. */
export const flareCss = (hue: number): string => `rgb(${flareTint(hue).map((v) => Math.round(v * 255)).join(', ')})`;

/** Brightness slider -> light: as designed at 60, 2.8 times that at 100. */
export const flareGain = (intensity: number): number => (Math.min(100, Math.max(0, intensity)) / FLARE_DEFAULT_INTENSITY) ** 2;

/** Flares packed for lens_flare.glsl. */
export interface FlareUniforms {
  count: number;
  at: Float32Array; // MAX_FLARES x vec4 each
  form: Float32Array;
  tint: Float32Array;
  look: Float32Array;
}

const emptyFlares = (count = 0): FlareUniforms => ({
  count,
  at: new Float32Array(MAX_FLARES * 4),
  form: new Float32Array(MAX_FLARES * 4),
  tint: new Float32Array(MAX_FLARES * 4),
  look: new Float32Array(MAX_FLARES * 4),
});

export const NO_FLARES: FlareUniforms = emptyFlares();

/** The uniforms of lens_flare.glsl for [flares] on an image of width × height pixels. */
export function packFlares(flares: readonly LensFlare[], width: number, height: number): FlareUniforms {
  const on = flares.filter((f) => !flareIsIdentity(f)).slice(0, MAX_FLARES);
  if (!on.length) return NO_FLARES;
  const u = emptyFlares(on.length);
  const long = Math.max(width, height);
  on.forEach((f, i) => {
    const o = i * 4;
    const a = (f.angle * Math.PI) / 180;
    u.at.set([f.x * width, f.y * height, 1 / Math.max(1, f.size * long), FLARE_TYPES.indexOf(f.type)], o);
    u.form.set([Math.cos(a), Math.sin(a), f.seed, f.softness / 100], o);
    u.tint.set([...flareTint(f.hue), f.tint / 100], o);
    u.look.set([flareGain(f.intensity), 0, 0, 0], o);
  });
  return u;
}
