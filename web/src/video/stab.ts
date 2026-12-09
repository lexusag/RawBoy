/**
 * Picture-based stabilisation for the web video export. The browser has no gyroscope data for a clip (the Android
 * apps stabilise from the `.motion` file recorded beside it), so this measures how the picture itself moves between
 * frames, smooths that path and shifts each frame back onto it, with a fixed zoom-in so the shift never shows the
 * edge. It corrects translation only (hand shake, not roll or rolling shutter) and has no accelerometer to level the
 * horizon; a long deliberate pan is followed because the smoothed path may never leave the crop's margin.
 */

/** The picture is shown at this zoom (1 / 1.1 of the frame stays visible) so there is margin to shift into. */
export const STAB_ZOOM = 1.1;
/** Width in pixels of the grey copies the motion is measured on. */
export const ANALYSIS_WIDTH = 192;
/** Seconds of smoothing (Gaussian sigma): shake faster than this is removed, slower moves are kept. */
export const SMOOTH_SECONDS = 0.5;

export interface Shift { dx: number; dy: number }

/** Share of the frame the zoom leaves free on each side. */
export const stabMargin = (zoom = STAB_ZOOM) => (1 - 1 / zoom) / 2;

/** Grey copy (0..255) of RGBA pixels. */
export function toGrey(rgba: Uint8ClampedArray | Uint8Array, w: number, h: number): Uint8Array {
  const g = new Uint8Array(w * h);
  for (let i = 0, j = 0; i < g.length; i++, j += 4) g[i] = (rgba[j] * 77 + rgba[j + 1] * 150 + rgba[j + 2] * 29) >> 8;
  return g;
}

/**
 * How far the content of [b] has moved from where it was in [a], in pixels of the copies: b(x, y) = a(x - dx, y - dy).
 * Sum of absolute differences over the middle of the frame for every whole-pixel shift within ±[range], then a
 * parabola through the best and its neighbours for the fraction.
 */
export function estimateShift(a: Uint8Array, b: Uint8Array, w: number, h: number, range = 8): Shift {
  const x0 = range, x1 = w - range, y0 = range, y1 = h - range;
  if (x1 <= x0 || y1 <= y0) return { dx: 0, dy: 0 };
  const n = 2 * range + 1;
  const cost = new Float64Array(n * n);
  for (let sy = -range; sy <= range; sy++) {
    for (let sx = -range; sx <= range; sx++) {
      let sum = 0;
      for (let y = y0; y < y1; y++) {
        const ra = y * w, rb = (y + sy) * w + sx;
        for (let x = x0; x < x1; x++) sum += Math.abs(a[ra + x] - b[rb + x]);
      }
      cost[(sy + range) * n + sx + range] = sum / ((x1 - x0) * (y1 - y0));
    }
  }
  let best = 0;
  for (let i = 1; i < cost.length; i++) if (cost[i] < cost[best]) best = i;
  const bx = (best % n) - range, by = Math.floor(best / n) - range;
  const at = (x: number, y: number) => cost[(y + range) * n + x + range];
  const sub = (m: number, c: number, p: number) => {
    const d = m - 2 * c + p;
    return d > 1e-9 ? Math.max(-0.5, Math.min(0.5, (m - p) / (2 * d))) : 0;
  };
  const fx = Math.abs(bx) < range ? sub(at(bx - 1, by), at(bx, by), at(bx + 1, by)) : 0;
  const fy = Math.abs(by) < range ? sub(at(bx, by - 1), at(bx, by), at(bx, by + 1)) : 0;
  return { dx: bx + fx, dy: by + fy };
}

/** Gaussian smoothing of [path], the ends held by repeating the first and last value. */
export function smoothPath(path: ArrayLike<number>, sigma: number): Float64Array {
  const n = path.length;
  const out = new Float64Array(n);
  if (n === 0) return out;
  const radius = Math.max(1, Math.ceil(sigma * 3));
  const weights = new Float64Array(2 * radius + 1);
  let total = 0;
  for (let k = -radius; k <= radius; k++) total += (weights[k + radius] = Math.exp(-(k * k) / (2 * sigma * sigma)));
  for (let i = 0; i < n; i++) {
    let s = 0;
    for (let k = -radius; k <= radius; k++) s += weights[k + radius] * path[Math.min(n - 1, Math.max(0, i + k))];
    out[i] = s / total;
  }
  return out;
}

/**
 * The shift to draw each frame with, in fractions of the frame (the shader's `uStab.xy`). [shifts][i] is the motion
 * from frame i-1 to i (the first is ignored). The correction is smoothed path minus real path, held inside the margin
 * the zoom leaves (a deliberate pan therefore carries on at the edge of it instead of showing black).
 */
export function corrections(shifts: Shift[], fps: number, w: number, h: number, zoom = STAB_ZOOM, seconds = SMOOTH_SECONDS): { x: Float32Array; y: Float32Array } {
  const n = shifts.length;
  const px = new Float64Array(n), py = new Float64Array(n);
  for (let i = 1; i < n; i++) {
    px[i] = px[i - 1] + shifts[i].dx;
    py[i] = py[i - 1] + shifts[i].dy;
  }
  const sigma = Math.max(1, seconds * fps);
  const sx = smoothPath(px, sigma), sy = smoothPath(py, sigma);
  const m = stabMargin(zoom);
  const x = new Float32Array(n), y = new Float32Array(n);
  for (let i = 0; i < n; i++) {
    // Content sits at P; it should sit at S, so the picture is moved by S - P, i.e. the sampler looks at P - S.
    x[i] = Math.max(-m, Math.min(m, (px[i] - sx[i]) / w));
    y[i] = Math.max(-m, Math.min(m, (py[i] - sy[i]) / h));
  }
  return { x, y };
}

/** Analysis copy size for a picture of [w] x [h]: [ANALYSIS_WIDTH] wide, same aspect. */
export function analysisSize(w: number, h: number): [number, number] {
  return [ANALYSIS_WIDTH, Math.max(16, Math.round((ANALYSIS_WIDTH * h) / Math.max(1, w)))];
}

/** Accumulates frames' grey copies into shifts as they arrive, then turns them into corrections. */
export class StabAnalyzer {
  readonly shifts: Shift[] = [];
  private last: Uint8Array | null = null;
  constructor(readonly w: number, readonly h: number) {}
  add(grey: Uint8Array) {
    this.shifts.push(this.last ? estimateShift(this.last, grey, this.w, this.h) : { dx: 0, dy: 0 });
    this.last = grey;
  }
  finish(fps: number) {
    return corrections(this.shifts, fps, this.w, this.h);
  }
}
