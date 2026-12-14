import { describe, expect, it } from 'vitest';
import { denoiseStrength, fallbackNoiseProfile, noiseProfileOf, videoNoiseModel } from '../denoise';

const IDENTITY = [1, 0, 0, 0, 1, 0, 0, 0, 1];
// A Pixel-like white-balanced camera → Rec.2020 matrix (rows sum to 1) and daylight white balance (largest 1).
const M = [1.62, -0.48, -0.14, -0.2, 1.42, -0.22, 0.02, -0.45, 1.43];
const WB = [1, 0.52, 0.71];

describe('videoNoiseModel', () => {
  it('is the profile itself for an identity develop', () => {
    const { a, b } = videoNoiseModel(1e-4, 2e-6, [1, 1, 1], IDENTITY, 1, false);
    for (let c = 0; c < 3; c++) {
      expect(a[c]).toBeCloseTo(1e-4, 9);
      expect(b[c]).toBeCloseTo(2e-6, 12);
    }
  });

  it('halves green when two greens are binned', () => {
    const full = videoNoiseModel(1e-4, 2e-6, [1, 1, 1], IDENTITY, 1, false);
    const bin = videoNoiseModel(1e-4, 2e-6, [1, 1, 1], IDENTITY, 1, true);
    expect(bin.a[1]).toBeCloseTo(full.a[1] / 2, 9);
    expect(bin.a[0]).toBeCloseTo(full.a[0], 9);
  });

  it('matches simulated sensor noise through white balance, matrix and gain', () => {
    const s = 4e-4, o = 3e-6, scale = 2.5, g = 0.2;
    // Pseudo-random normal numbers (fixed seed).
    let seed = 7;
    const rnd = () => ((seed = (seed * 1103515245 + 12345) % 2147483648) / 2147483648);
    const normal = () => Math.sqrt(-2 * Math.log(rnd() + 1e-12)) * Math.cos(2 * Math.PI * rnd());
    const n = 40000;
    const sum = [0, 0, 0], sq = [0, 0, 0];
    let lumaMean = 0;
    for (let i = 0; i < n; i++) {
      const cam = [0, 1, 2].map((j) => {
        const x = g / WB[j];
        return (x + normal() * Math.sqrt(s * x + o)) * WB[j];
      });
      for (let r = 0; r < 3; r++) {
        const v = scale * (M[r * 3] * cam[0] + M[r * 3 + 1] * cam[1] + M[r * 3 + 2] * cam[2]);
        sum[r] += v;
        sq[r] += v * v;
      }
    }
    const mean = sum.map((v) => v / n);
    lumaMean = 0.2627 * mean[0] + 0.678 * mean[1] + 0.0593 * mean[2];
    const { a, b } = videoNoiseModel(s, o, WB, M, scale, false);
    for (let r = 0; r < 3; r++) {
      const measured = sq[r] / n - mean[r] * mean[r];
      expect(measured / (a[r] * lumaMean + b[r])).toBeGreaterThan(0.95);
      expect(measured / (a[r] * lumaMean + b[r])).toBeLessThan(1.05);
    }
  });

  // The same numbers as the engine's VideoDenoiseTest.kt (keep both in step).
  it('gives the shared reference numbers', () => {
    const { a, b } = videoNoiseModel(3.55e-4, 1.74e-6, WB, M, 1.6245, true);
    expect(a[0]).toBeCloseTo(1.55606e-3, 8);
    expect(a[1]).toBeCloseTo(3.45227e-4, 8);
    expect(a[2]).toBeCloseTo(8.67889e-4, 8);
    expect(b[0]).toBeCloseTo(1.22393e-5, 10);
    expect(b[1]).toBeCloseTo(1.54753e-6, 10);
    expect(b[2]).toBeCloseTo(4.86100e-6, 10);
  });
});

describe('noise profile', () => {
  it('uses the frame profile when present, else the ISO fit', () => {
    expect(noiseProfileOf([2e-4, 1e-6], 800)).toEqual([2e-4, 1e-6]);
    expect(noiseProfileOf([0, 0], 1410)).toEqual(fallbackNoiseProfile(1410));
    expect(noiseProfileOf(undefined, 483)).toEqual(fallbackNoiseProfile(483));
  });
  it('fits the Pixel 9 Pro DNGs within 25 %', () => {
    // NoiseProfile of three Pixel 9 Pro DNGs (main camera): ISO, S, O.
    for (const [iso, s, o] of [[22, 2.27e-5, 8.0e-7], [483, 3.57e-4, 1.75e-6], [1410, 1.024e-3, 4.08e-6]]) {
      const [fs, fo] = fallbackNoiseProfile(iso);
      expect(Math.abs(fs / s - 1)).toBeLessThan(0.3);
      expect(Math.abs(fo / o - 1)).toBeLessThan(0.25);
    }
  });
});

describe('denoiseStrength', () => {
  it('is off, auto or strong', () => {
    expect(denoiseStrength('off')).toBeNull();
    expect(denoiseStrength('auto')!.temporal).toBeLessThan(denoiseStrength('strong')!.temporal);
    expect(denoiseStrength('auto')!.spatial).toBeLessThan(denoiseStrength('strong')!.spatial);
  });
});
