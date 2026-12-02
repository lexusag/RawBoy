import { newId } from './Masks';

/**
 * How a healing/retouch stroke repairs pixels inside its mask:
 * - 'heal': seamless Poisson cloning in log-RGB (preserves donor texture + local shading while matching boundary tone);
 * - 'clone': direct feathered linear-RGB copy from source (edge-safe near eyelids, jawlines, collars, horizons);
 * - 'spot': high-pass donor texture + smooth harmonic tone fill (best for isolated blemishes on uniform skin).
 */
export type HealMode = 'heal' | 'clone' | 'spot';

export const HEAL_MODES: readonly HealMode[] = ['heal', 'clone', 'spot'];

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
const MAX_HEAL_DABS = 3000;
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
const parseMode = (v: unknown): HealMode => (v === 'clone' || v === 'spot' || v === 'heal' ? v : DEFAULT_HEAL_MODE);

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

const modeCode = (m: HealMode): number => (m === 'clone' ? 1 : m === 'spot' ? 2 : 0);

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

/**
 * Legacy disk-list packer kept for fallback when running against an older prebuilt WASM binary without syncHeal.
 */
export function healStrokes(spots: readonly HealSpot[], width: number, height: number): Float32Array {
  const long = Math.max(width, height);
  const polylines = spots.map((s) => {
    const pts: [number, number][] = [[s.x * width, s.y * height]];
    for (let i = 0; i + 1 < s.path.length; i += 2) pts.push([s.path[i] * width, s.path[i + 1] * height]);
    return pts;
  });
  const length = (pts: [number, number][]) => pts.reduce((sum, p, i) => (i ? sum + Math.hypot(p[0] - pts[i - 1][0], p[1] - pts[i - 1][1]) : 0), 0);
  let spacing = 1 / 3;
  const count = (k: number) => spots.reduce((sum, s, i) => sum + 1 + Math.ceil(length(polylines[i]) / Math.max(1, Math.max(2, s.radius * long) * k)), 0);
  while (count(spacing) > MAX_HEAL_DABS) spacing *= 1.5;
  const out: number[] = [];
  spots.forEach((s, i) => {
    const r = Math.max(2, s.radius * long);
    const step = Math.max(1, r * spacing);
    const pts = polylines[i];
    const dx = s.source ? (s.source[0] - s.x) * width : 0;
    const dy = s.source ? (s.source[1] - s.y) * height : 0;
    const dab = (x: number, y: number) => out.push(x, y, r, s.source ? x + dx : -1, s.source ? y + dy : 0, s.feather / 100);
    dab(pts[0][0], pts[0][1]);
    let toNext = step; // distance along the path to the next disk
    for (let k = 1; k < pts.length; k++) {
      const [x0, y0] = pts[k - 1];
      const len = Math.hypot(pts[k][0] - x0, pts[k][1] - y0);
      let d = toNext;
      for (; d <= len; d += step) dab(x0 + ((pts[k][0] - x0) * d) / len, y0 + ((pts[k][1] - y0) * d) / len);
      toNext = d - len;
    }
    // The stroke's end gets a disk too.
    if (pts.length > 1) dab(pts[pts.length - 1][0], pts[pts.length - 1][1]);
  });
  return Float32Array.from(out);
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
