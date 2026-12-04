import { newId } from './Masks';

/**
 * How a healing/retouch stroke repairs pixels inside its mask:
 * - 'heal': seamless Poisson cloning in log-RGB (preserves donor texture + local shading while matching boundary tone);
 * - 'clone': direct feathered linear-RGB copy from source (edge-safe near eyelids, jawlines, collars, horizons);
 * - 'spot': high-pass donor texture + smooth harmonic tone fill (best for isolated blemishes on uniform skin);
 * - 'relief': flattens a raised bump's highlight and shadow (side light), keeping its colour and finest grain; no donor,
 *   since bumps come in patches where the skin next to one is as bumpy. What Find bumps adds.
 */
export type HealMode = 'heal' | 'clone' | 'spot' | 'relief';

export const HEAL_MODES: readonly HealMode[] = ['heal', 'clone', 'spot', 'relief'];

/**
 * Healing / clone brush (Pro): strokes painted over dust, blemishes, stray hairs and unwanted objects.
 * A click is a disk, a drag a continuous polyline capsule solved as a single unified domain in full-resolution
 * linear Rec.2020 pixels (see engine/src/main/cpp/blemish.cpp).
 *
 * (x, y) and [path] (flat x, y pairs after the first) are image fractions (display orientation, before crop/lens).
 * [radius] is a fraction of the image's long side.
 * [source] is the donor anchor corresponding to (x, y) (the whole stroke keeps the same offset), or null for smart
 * automatic donor search.
 * [feather] 0..100 controls edge softness; [opacity] 0..100 controls blend strength over the original image.
 *
 * Spots belong to one photo's content: they reset for each new photo and presets don't keep them (edits sidecars do).
 */
export interface HealSpot {
  id: string;
  x: number;
  y: number;
  radius: number;
  source: readonly [number, number] | null;
  feather: number;
  opacity: number;
  mode: HealMode;
  /** The stroke's points after the first (flat x, y image fractions); empty for a single click. */
  path: readonly number[];
}

/** Maximum retouch strokes per photo (incremental healing keeps large counts fast). */
export const MAX_HEAL_SPOTS = 512;
/** Points per stroke (a longer drag stops adding). */
export const MAX_HEAL_POINTS = 1500;
/** The brush radius range, fractions of the image's long side (0.04% of 6000 px = 2.4 px, 5% = 300 px; engine floors at 2 px). */
export const HEAL_RADIUS_MIN = 0.0004;
export const HEAL_RADIUS_MAX = 0.05;
export const DEFAULT_HEAL_FEATHER = 75;
export const DEFAULT_HEAL_OPACITY = 100;
export const DEFAULT_HEAL_MODE: HealMode = 'heal';

export const newHealSpot = (
  x: number,
  y: number,
  radius: number,
  source: readonly [number, number] | null,
  feather = DEFAULT_HEAL_FEATHER,
  opacity = DEFAULT_HEAL_OPACITY,
  mode: HealMode = DEFAULT_HEAL_MODE,
): HealSpot => ({ id: newId(), x, y, radius, source, feather, opacity, mode, path: [] });

const finite = (v: unknown): v is number => typeof v === 'number' && Number.isFinite(v);
const clamp = (v: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, v));
const parseMode = (v: unknown): HealMode =>
  v === 'clone' || v === 'spot' || v === 'heal' || v === 'relief' ? v : DEFAULT_HEAL_MODE;

/** Spots from untrusted JSON: invalid ones are dropped, at most MAX_HEAL_SPOTS kept, values brought into range. */
export function parseHealSpots(v: unknown): HealSpot[] {
  const out: HealSpot[] = [];
  for (const raw of Array.isArray(v) ? v : []) {
    if (!raw || typeof raw !== 'object') continue;
    const s = raw as Record<string, unknown>;
    if (!finite(s.x) || !finite(s.y) || !finite(s.radius)) continue;
    const src =
      Array.isArray(s.source) && finite(s.source[0]) && finite(s.source[1])
        ? ([clamp(s.source[0], 0, 1), clamp(s.source[1], 0, 1)] as const)
        : null;
    out.push({
      id: newId(),
      x: clamp(s.x, 0, 1),
      y: clamp(s.y, 0, 1),
      radius: clamp(s.radius, HEAL_RADIUS_MIN, HEAL_RADIUS_MAX),
      source: src,
      feather: finite(s.feather) ? clamp(s.feather, 0, 100) : DEFAULT_HEAL_FEATHER,
      opacity: finite(s.opacity) ? clamp(s.opacity, 0, 100) : DEFAULT_HEAL_OPACITY,
      mode: parseMode(s.mode),
      path: Array.isArray(s.path)
        ? s.path
            .slice(0, MAX_HEAL_POINTS * 2)
            .map((p) => (finite(p) ? clamp(p, 0, 1) : 0))
            .slice(0, Math.floor(s.path.length / 2) * 2)
        : [],
    });
    if (out.length >= MAX_HEAL_SPOTS) break;
  }
  return out;
}

const modeCode = (m: HealMode): number => (m === 'clone' ? 1 : m === 'spot' ? 2 : m === 'relief' ? 3 : 0);

/**
 * Packs unified polyline strokes for rawboy::syncHealing / rawboy::unpackPolyStrokes:
 *   per stroke: [pointCount, radiusPx, hasSource(1/0), srcX, srcY, feather01, opacity01, modeCode, x0, y0, x1, y1, ...]
 */
export function packHealStrokes(spots: readonly HealSpot[], width: number, height: number): Float32Array {
  const long = Math.max(width, height);
  let total = 0;
  for (const s of spots) total += 8 + 2 + Math.floor(s.path.length / 2) * 2;
  const out = new Float32Array(total);
  let o = 0;
  for (const s of spots) {
    const extraPts = Math.floor(s.path.length / 2);
    const nPts = 1 + extraPts;
    out[o++] = nPts;
    out[o++] = Math.max(2, s.radius * long);
    out[o++] = s.source ? 1 : 0;
    out[o++] = s.source ? s.source[0] * width : 0;
    out[o++] = s.source ? s.source[1] * height : 0;
    out[o++] = clamp(s.feather, 0, 100) / 100;
    out[o++] = clamp(s.opacity, 0, 100) / 100;
    out[o++] = modeCode(s.mode);
    out[o++] = s.x * width;
    out[o++] = s.y * height;
    for (let i = 0; i < extraPts * 2; i += 2) {
      out[o++] = s.path[i] * width;
      out[o++] = s.path[i + 1] * height;
    }
  }
  return out;
}

/** A key that changes whenever the healing the spots ask for does (ids don't count). */
export const healKey = (spots: readonly HealSpot[]): string =>
  spots
    .map(
      (s) =>
        `${s.mode[0]}:${s.x.toFixed(5)},${s.y.toFixed(5)},${s.radius.toFixed(5)},${s.source ? `${s.source[0].toFixed(5)},${s.source[1].toFixed(5)}` : '-'},${Math.round(s.feather)},${Math.round(s.opacity)}` +
        (s.path.length ? `,${s.path.length}:${s.path.map((v) => v.toFixed(4)).join(' ')}` : ''),
    )
    .join(';');

/** Bump score Find bumps keeps: Blemish removal's threshold at 100 (scores are local significance, z). */
export const BUMP_MIN_SCORE = 3;

/** The score a find keeps at [sensitivity] 0..100: Blemish removal's scale (100 = 3, the faintest; 0 = 5). */
export const findMinScore = (sensitivity: number): number => 5 - (2 * Math.min(100, Math.max(0, sensitivity))) / 100;

/**
 * Heal spots for rawboy::detectBlemishes' finds ((x, y, radius, score) quadruples, a negative radius = a shadowed
 * bump): bumps scoring at least [minScore.bumps] as Bump (relief) spots, dark or red spots scoring at least
 * [minScore.spots] as Spot spots (either absent = none of that kind), in image fractions. Finds within the radius of
 * one of [existing] are skipped, so finding again adds only new ones.
 */
export function foundHealSpots(
  spots: Float32Array,
  width: number,
  height: number,
  existing: readonly HealSpot[],
  minScore: { bumps?: number; spots?: number },
): HealSpot[] {
  const long = Math.max(width, height);
  const out: HealSpot[] = [];
  const taken = [...existing];
  for (let i = 0; i + 3 < spots.length; i += 4) {
    const r = spots[i + 2];
    const bump = r < 0;
    const min = bump ? minScore.bumps : minScore.spots;
    if (min == null || spots[i + 3] < min) continue;
    // The same disc rawboy::syncHealing heals a detected blemish with.
    const radius = clamp(Math.max(3, 2 * Math.abs(r)) / long, HEAL_RADIUS_MIN, HEAL_RADIUS_MAX);
    const x = spots[i] / width;
    const y = spots[i + 1] / height;
    const near = taken.some((s) => Math.hypot((s.x - x) * width, (s.y - y) * height) < Math.max(s.radius, radius) * long);
    if (near) continue;
    const spot = newHealSpot(x, y, radius, null, 80, DEFAULT_HEAL_OPACITY, bump ? 'relief' : 'spot');
    out.push(spot);
    taken.push(spot);
    if (existing.length + out.length >= MAX_HEAL_SPOTS) break;
  }
  return out;
}

/** Find bumps: [foundHealSpots] for shadowed bumps only. */
export const bumpHealSpots = (
  spots: Float32Array,
  width: number,
  height: number,
  existing: readonly HealSpot[],
  minScore = BUMP_MIN_SCORE,
): HealSpot[] => foundHealSpots(spots, width, height, existing, { bumps: minScore });
