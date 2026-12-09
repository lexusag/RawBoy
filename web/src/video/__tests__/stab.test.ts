import { describe, expect, it } from 'vitest';
import { STAB_ZOOM, StabAnalyzer, corrections, estimateShift, smoothPath, stabMargin } from '../stab';

/** A smooth, textured grey picture, sampled at a (fractional) offset. */
const W = 96, H = 64;
const pic = (ox: number, oy: number) => {
  const g = new Uint8Array(W * H);
  for (let y = 0; y < H; y++) for (let x = 0; x < W; x++) {
    const u = x - ox, v = y - oy;
    g[y * W + x] = Math.round(128 + 60 * Math.sin(u * 0.31) * Math.cos(v * 0.23) + 40 * Math.sin((u + v) * 0.11));
  }
  return g;
};

describe('stab', () => {
  it('measures whole-pixel and fractional shifts', () => {
    const w = estimateShift(pic(0, 0), pic(3, -2), W, H);
    expect(w.dx).toBeCloseTo(3, 1);
    expect(w.dy).toBeCloseTo(-2, 1);
    const s = estimateShift(pic(0, 0), pic(1.5, 0.5), W, H);
    expect(s.dx).toBeCloseTo(1.5, 0);
    expect(s.dy).toBeCloseTo(0.5, 0);
  });
  it('smooths a path and keeps a constant one', () => {
    for (const v of smoothPath([5, 5, 5, 5], 1)) expect(v).toBeCloseTo(5, 9);
    const s = smoothPath([0, 10, 0, 10, 0, 10, 0, 10, 0], 2);
    expect(Math.max(...s) - Math.min(...s)).toBeLessThan(5);
  });
  it('cancels shake and leaves a steady camera alone', () => {
    const still = Array.from({ length: 30 }, () => ({ dx: 0, dy: 0 }));
    expect(Array.from(corrections(still, 30, 100, 100).x).every((v) => v === 0)).toBe(true);
    // Alternating ±1 px jitter: the real path wobbles, the correction pulls it back by about the wobble.
    const shake = Array.from({ length: 60 }, (_, i) => ({ dx: i === 0 ? 0 : i % 2 ? 1 : -1, dy: 0 }));
    const c = corrections(shake, 30, 100, 100);
    expect(Math.abs(c.x[30])).toBeGreaterThan(0.003);
  });
  it('never asks for more than the zoom leaves free', () => {
    const pan = Array.from({ length: 120 }, () => ({ dx: 4, dy: -4 }));
    const m = stabMargin(STAB_ZOOM);
    const c = corrections(pan, 30, 100, 100);
    for (const v of [...c.x, ...c.y]) expect(Math.abs(v)).toBeLessThanOrEqual(m + 1e-6);
  });
  it('the analyzer ignores the first frame and follows the rest', () => {
    const a = new StabAnalyzer(W, H);
    a.add(pic(0, 0));
    a.add(pic(2, 1));
    expect(a.shifts[0]).toEqual({ dx: 0, dy: 0 });
    expect(a.shifts[1].dx).toBeCloseTo(2, 1);
    expect(a.shifts[1].dy).toBeCloseTo(1, 1);
    expect(a.finish(30).x.length).toBe(2);
  });
});
