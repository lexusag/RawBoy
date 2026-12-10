import { describe, expect, it } from 'vitest';
import { steadyGrid } from '../beats';
import { coverRect, rectAt } from '../motion';
import { activeAt, beatsPerShot, planMontage, type PlanItem } from '../plan';
import { frameSpan, musicGain, photoLoadSide } from '../timing';

const photos = (n: number, w = 6000, h = 4000): PlanItem[] => Array.from({ length: n }, () => ({ kind: 'photo' as const, width: w, height: h }));

describe('plan', () => {
  it('picks a power of two of beats near the pace', () => {
    expect(beatsPerShot(120, 'fast')).toBe(2); // 1.2 s at 0.5 s a beat
    expect(beatsPerShot(120, 'medium')).toBe(4);
    expect(beatsPerShot(120, 'slow')).toBe(8);
    expect(beatsPerShot(60, 'fast')).toBe(1);
  });
  it('cuts on the beat, long shots on bar lines', () => {
    const grid = { ...steadyGrid(120, 120, 0.25), downbeat: 1 };
    const plan = planMontage(photos(6), grid, { pace: 'medium', style: 'cuts', width: 1920, height: 1080 });
    expect(plan.segments).toHaveLength(6);
    for (const s of plan.segments.slice(1)) {
      const i = grid.beats.findIndex((b) => Math.abs(b - s.start) < 1e-9);
      expect(i).toBeGreaterThanOrEqual(0);
      expect((i - grid.downbeat) % 4).toBe(0);
    }
    // Back to back with no gaps or overlaps on cuts.
    for (let i = 1; i < plan.segments.length; i++) expect(plan.segments[i].start).toBeCloseTo(plan.segments[i - 1].end, 9);
    expect(plan.duration).toBeCloseTo(plan.segments[5].end, 9);
  });
  it('overlaps shots by their crossfades, centred on the cut', () => {
    const grid = steadyGrid(100, 120);
    const plan = planMontage(photos(4), grid, { pace: 'medium', style: 'smooth', width: 1920, height: 1080 });
    for (let i = 1; i < 4; i++) {
      const a = plan.segments[i - 1], b = plan.segments[i];
      expect(b.transition.kind).toBe('fade');
      expect(a.end - b.start).toBeCloseTo(b.transition.duration, 9);
      expect(activeAt(plan, b.start + b.transition.duration / 2)).toEqual([a, b]);
    }
  });
  it('keeps clips within their length and takes their middle', () => {
    const items: PlanItem[] = [{ kind: 'photo', width: 3, height: 2 }, { kind: 'clip', width: 1920, height: 1080, duration: 3 }, { kind: 'photo', width: 3, height: 2 }];
    const plan = planMontage(items, steadyGrid(120, 60), { pace: 'slow', style: 'cuts', width: 1920, height: 1080 });
    const c = plan.segments[1];
    expect(c.end - c.start).toBeLessThanOrEqual(3 + 1e-9);
    expect(c.clipFrom).toBeCloseTo((3 - (c.end - c.start)) / 2, 9);
    expect(c.motion).toBeUndefined();
  });
  it('is the same for the same seed', () => {
    const o = { pace: 'medium' as const, style: 'mixed' as const, width: 1080, height: 1920 };
    expect(planMontage(photos(12), steadyGrid(120, 120), { ...o, seed: 5 })).toEqual(planMontage(photos(12), steadyGrid(120, 120), { ...o, seed: 5 }));
  });
});

describe('motion', () => {
  it('covers the frame from inside the photo', () => {
    expect(coverRect(6000, 4000, 1920, 1080)).toEqual({ x: 0, y: expect.closeTo((1 - (1.5 / (16 / 9))) / 2, 9), w: 1, h: expect.closeTo(1.5 / (16 / 9), 9) });
    const plan = planMontage([...photos(20), ...photos(20, 4000, 6000)], steadyGrid(120, 300), { pace: 'medium', style: 'mixed', width: 1920, height: 1080, seed: 3 });
    for (const s of plan.segments) for (const p of [0, 0.3, 1]) {
      const r = rectAt(s.motion!, p);
      expect(r.x).toBeGreaterThanOrEqual(-1e-9);
      expect(r.y).toBeGreaterThanOrEqual(-1e-9);
      expect(r.x + r.w).toBeLessThanOrEqual(1 + 1e-9);
      expect(r.y + r.h).toBeLessThanOrEqual(1 + 1e-9);
      // Output aspect, in photo pixels.
      const item = s.item < 20 ? [6000, 4000] : [4000, 6000];
      expect((r.w * item[0]) / (r.h * item[1])).toBeCloseTo(16 / 9, 6);
    }
  });
  it('loads a photo big enough for its tightest rect', () => {
    const plan = planMontage(photos(3), steadyGrid(120, 60), { pace: 'medium', style: 'cuts', width: 1920, height: 1080, seed: 2 });
    for (const s of plan.segments) {
      const side = photoLoadSide(s, plan);
      const w = Math.min(s.motion!.from.w, s.motion!.to.w);
      expect(side * w).toBeGreaterThanOrEqual(1920 - 1); // landscape photo: long side = width
    }
  });
});

describe('timing', () => {
  it('spans the frames activeAt draws', () => {
    const plan = planMontage(photos(5), steadyGrid(97, 60), { pace: 'fast', style: 'smooth', width: 640, height: 360 });
    const fps = 30;
    for (const s of plan.segments) {
      const [a, b] = frameSpan(s, fps);
      for (let k = Math.max(0, a - 2); k < b + 2; k++) expect(activeAt(plan, k / fps).includes(s)).toBe(k >= a && k < b);
    }
  });
  it('fades the music out', () => {
    expect(musicGain(0, 10, 2)).toBe(1);
    expect(musicGain(9, 10, 2)).toBeCloseTo(0.25, 9);
    expect(musicGain(10, 10, 2)).toBe(0);
  });
});
