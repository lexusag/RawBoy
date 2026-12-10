import { mono, type BeatGrid } from '../beats';
import { beatAt } from '../plan';

/**
 * What the smart edit measures on this computer, with no model: near-duplicates (a 64-bit difference hash), sharpness
 * (variance of a Laplacian) and how loud each bar of the music is. Pure, on grey pixels and PCM, so it is tested
 * without a browser.
 */

/** Grey levels (0..255) of RGBA pixels. */
export function greyOf(rgba: Uint8ClampedArray, w: number, h: number): Float32Array {
  const g = new Float32Array(w * h);
  for (let i = 0; i < w * h; i++) g[i] = 0.299 * rgba[i * 4] + 0.587 * rgba[i * 4 + 1] + 0.114 * rgba[i * 4 + 2];
  return g;
}

/** Area-averaged grey value of the cell (x0, y0)-(x1, y1) of [g]. */
function cell(g: Float32Array, w: number, x0: number, y0: number, x1: number, y1: number): number {
  let s = 0, n = 0;
  for (let y = Math.floor(y0); y < Math.max(Math.floor(y0) + 1, Math.floor(y1)); y++)
    for (let x = Math.floor(x0); x < Math.max(Math.floor(x0) + 1, Math.floor(x1)); x++) { s += g[y * w + x]; n++; }
  return s / n;
}

/**
 * Difference hash: the picture shrunk to 9 x 8, one bit per horizontal neighbour pair (left brighter). Survives
 * small shifts, exposure and resizing, so two frames of the same pose differ by a few bits. 16 hex digits.
 */
export function dHash(g: Float32Array, w: number, h: number): string {
  const v: number[] = [];
  for (let y = 0; y < 8; y++)
    for (let x = 0; x < 9; x++) v.push(cell(g, w, (x * w) / 9, (y * h) / 8, ((x + 1) * w) / 9, ((y + 1) * h) / 8));
  let hex = '';
  for (let y = 0; y < 8; y++) {
    let byte = 0;
    for (let x = 0; x < 8; x++) byte = (byte << 1) | (v[y * 9 + x] > v[y * 9 + x + 1] ? 1 : 0);
    hex += byte.toString(16).padStart(2, '0');
  }
  return hex;
}

/** Bits that differ between two [dHash]es. */
export function hamming(a: string, b: string): number {
  let d = 0;
  for (let i = 0; i < a.length; i += 2) {
    let x = parseInt(a.slice(i, i + 2), 16) ^ parseInt(b.slice(i, i + 2), 16);
    while (x) { d += x & 1; x >>= 1; }
  }
  return d;
}

/** Hashes within this many bits are the same picture, give or take a blink. */
export const DUPLICATE_BITS = 10;

/**
 * Groups of near-duplicates: shots whose hashes are within [maxBits] of a shot already in the group, in order.
 * Returns each shot's group number; a shot alone has a group of its own.
 */
export function duplicateGroups(hashes: (string | null)[], maxBits = DUPLICATE_BITS): number[] {
  const group = hashes.map((_, i) => i);
  const find = (i: number): number => (group[i] === i ? i : (group[i] = find(group[i])));
  for (let i = 0; i < hashes.length; i++)
    for (let j = 0; j < i; j++) {
      const a = hashes[i], b = hashes[j];
      if (a && b && hamming(a, b) <= maxBits) group[find(i)] = find(j);
    }
  // Renumber 0, 1, 2… in order of first appearance.
  const ids = new Map<number, number>();
  return hashes.map((_, i) => {
    const r = find(i);
    if (!ids.has(r)) ids.set(r, ids.size);
    return ids.get(r)!;
  });
}

/**
 * Sharpness: variance of the 4-neighbour Laplacian over the picture (grey 0..255). Compare it only between pictures
 * measured at the same size; a soft or shaken shot reads several times lower than a sharp one of the same scene.
 */
export function sharpness(g: Float32Array, w: number, h: number): number {
  let s = 0, s2 = 0, n = 0;
  for (let y = 1; y < h - 1; y++)
    for (let x = 1; x < w - 1; x++) {
      const i = y * w + x;
      const l = g[i - 1] + g[i + 1] + g[i - w] + g[i + w] - 4 * g[i];
      s += l; s2 += l * l; n++;
    }
  return n ? s2 / n - (s / n) ** 2 : 0;
}

/** One bar of the music: when it starts and how loud it is (0 = the quietest bar, 1 = the loudest). */
export interface Bar { start: number; energy: number }

/** Loudness per bar of [grid] (4 beats from its downbeat), from the RMS of the mono mix. */
export function barEnergy(channels: Float32Array[], sampleRate: number, grid: BeatGrid, duration: number): Bar[] {
  const x = mono(channels);
  const bars: Bar[] = [];
  const rms: number[] = [];
  for (let b = grid.downbeat; beatAt(grid, b) < duration; b += 4) {
    const t0 = beatAt(grid, b), t1 = Math.min(duration, beatAt(grid, b + 4));
    const i0 = Math.max(0, Math.floor(t0 * sampleRate)), i1 = Math.min(x.length, Math.floor(t1 * sampleRate));
    let e = 0;
    for (let i = i0; i < i1; i++) e += x[i] * x[i];
    bars.push({ start: t0, energy: 0 });
    rms.push(Math.sqrt(e / Math.max(1, i1 - i0)));
  }
  const lo = Math.min(...rms), hi = Math.max(...rms);
  rms.forEach((r, i) => (bars[i].energy = hi > lo ? (r - lo) / (hi - lo) : 0.5));
  return bars;
}
