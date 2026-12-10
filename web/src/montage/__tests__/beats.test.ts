import { describe, expect, it } from 'vitest';
import { detectBeats, steadyGrid } from '../beats';

/** A synthetic song: a kick (decaying 60 Hz burst) on every beat at [bpm], a hi-hat (noise) between, quiet hum under it. */
function song(bpm: number, seconds: number, hats = 0.15, sr = 48000, offset = 0.37, accentEvery = 4) {
  const x = new Float32Array(Math.round(seconds * sr));
  let seed = 7;
  const noise = () => ((seed = (seed * 1103515245 + 12345) & 0x7fffffff) / 0x7fffffff) * 2 - 1;
  for (let i = 0; i < x.length; i++) x[i] = 0.05 * Math.sin((2 * Math.PI * 110 * i) / sr);
  const beat = 60 / bpm;
  let k = 0;
  for (let t = offset; t < seconds; t += beat, k++) {
    const amp = k % accentEvery === 0 ? 1 : 0.6;
    const s0 = Math.round(t * sr);
    for (let i = 0; i < sr * 0.15 && s0 + i < x.length; i++) x[s0 + i] += amp * Math.exp(-i / (sr * 0.03)) * Math.sin((2 * Math.PI * 60 * i) / sr);
    const h0 = Math.round((t + beat / 2) * sr);
    for (let i = 0; i < sr * 0.04 && h0 + i < x.length; i++) x[h0 + i] += hats * Math.exp(-i / (sr * 0.008)) * noise();
  }
  return x;
}

describe('beats', () => {
  for (const [bpm, hats] of [[90, 0.15], [120, 0.15], [128, 0.15], [150, 0.15], [100, 0], [140, 0], [80, 0.3]]) {
    it(`finds ${bpm} BPM and its beats (hi-hats ${hats})`, () => {
      const g = detectBeats([song(bpm, 30, hats)], 48000);
      // Hi-hats as loud as the kick make double time an equally good reading: then every beat is still found.
      const octave = hats >= 0.3 ? Math.round(g.bpm / bpm) : 1;
      expect(Math.abs(g.bpm - bpm * octave)).toBeLessThan(2);
      // Every true beat between 2 s and 28 s has a found beat within 30 ms.
      const period = 60 / bpm;
      for (let t = 0.37; t < 28; t += period) {
        if (t < 2) continue;
        const near = g.beats.reduce((m, b) => Math.min(m, Math.abs(b - t)), Infinity);
        expect(near).toBeLessThan(0.03);
      }
    });
  }
  it('finds the accented downbeat', () => {
    const g = detectBeats([song(120, 30)], 48000);
    // The first beat (k = 0) is accented: the downbeat phase is the beat nearest 0.37 s, modulo 4.
    const first = g.beats.findIndex((b) => Math.abs(b - 0.37) < 0.03);
    expect(first).toBeGreaterThanOrEqual(0);
    expect((((g.beats.findIndex((b) => Math.abs(b - (0.37 + 4 * 0.5)) < 0.03) - g.downbeat) % 4) + 4) % 4).toBe(0);
  });
  it('falls back to 120 BPM on silence', () => {
    expect(detectBeats([new Float32Array(48000 * 5)], 48000).bpm).toBeCloseTo(120, 6);
    expect(detectBeats([new Float32Array(100)], 48000).bpm).toBeCloseTo(120, 6);
  });
  it('makes a steady grid', () => {
    const g = steadyGrid(120, 2);
    expect(g.beats).toEqual([0, 0.5, 1, 1.5]);
  });
});
