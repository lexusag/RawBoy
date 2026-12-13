import { describe, expect, it } from 'vitest';
import { floatToHalf, halfToFloat } from '../util/half';
import { blendHalfRgb, computeAutoGain, feather1D, linearToSrgb, reflectIndex, srgbToLinear, tileStarts } from './AiDenoiser';

describe('AiDenoiser helpers', () => {
  it('tileStarts covers the full span with at least overlap px between tiles', () => {
    expect(tileStarts(400, 512, 48)).toEqual([0]);
    expect(tileStarts(512, 512, 48)).toEqual([0]);
    for (const size of [513, 1000, 1365, 2048, 2560]) {
      const starts = tileStarts(size, 512, 48);
      expect(starts[0]).toBe(0);
      expect(starts[starts.length - 1] + 512).toBe(size);
      for (let i = 1; i < starts.length; i++) {
        const overlap = starts[i - 1] + 512 - starts[i];
        expect(overlap).toBeGreaterThanOrEqual(48);
      }
    }
  });

  it('feather1D keeps outer edges at 1 and ramps smoothly across overlaps', () => {
    const w = feather1D(512, 48, true, false);
    expect(w[0]).toBeCloseTo(0.5 / 48, 5);
    expect(w[48]).toBe(1);
    expect(w[511]).toBe(1);
  });

  it('reflectIndex stays in bounds for small images', () => {
    expect(reflectIndex(0, 1)).toBe(0);
    expect(reflectIndex(5, 1)).toBe(0);
    expect(reflectIndex(-1, 4)).toBe(1);
    expect(reflectIndex(4, 4)).toBe(2);
    expect(reflectIndex(5, 4)).toBe(1);
  });

  it('linearToSrgb and srgbToLinear round-trip across [0, 1]', () => {
    for (const v of [0, 0.001, 0.0031308, 0.05, 0.18, 0.5, 0.9, 1]) {
      expect(srgbToLinear(linearToSrgb(v))).toBeCloseTo(v, 5);
    }
  });

  it('computeAutoGain lifts dark linear scenes and clamps to [1, 16]', () => {
    const dark = new Float32Array(300).fill(0.018);
    expect(computeAutoGain(dark)).toBeCloseTo(10, 2);
    const veryDark = new Float32Array(300).fill(0.001);
    expect(computeAutoGain(veryDark)).toBe(16);
    const bright = new Float32Array(300).fill(0.5);
    expect(computeAutoGain(bright)).toBe(1);
  });

  it('blendHalfRgb interpolates linearly in half-float space', () => {
    const a = new Uint16Array([floatToHalf(0.2), floatToHalf(0.4), floatToHalf(0.6)]);
    const b = new Uint16Array([floatToHalf(0.8), floatToHalf(0.4), floatToHalf(0.0)]);
    expect(blendHalfRgb(a, b, 0)).toBe(a);
    expect(blendHalfRgb(a, b, 100)).toBe(b);
    const mid = blendHalfRgb(a, b, 50);
    expect(halfToFloat(mid[0])).toBeCloseTo(0.5, 2);
    expect(halfToFloat(mid[1])).toBeCloseTo(0.4, 2);
    expect(halfToFloat(mid[2])).toBeCloseTo(0.3, 2);
  });
});
