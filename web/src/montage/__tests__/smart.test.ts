import { afterEach, describe, expect, it, vi } from 'vitest';
import { steadyGrid } from '../beats';
import { coverRect, kenBurnsOn } from '../motion';
import { planMontage, type PlanItem } from '../plan';
import { barEnergy, dHash, duplicateGroups, hamming, sharpness } from '../smart/analyse';
import { EDIT_SCHEMA, editRequest, estimateCost, localEdit, repairEdit, sharpnessLabels, type ShotInfo } from '../smart/edit';
import { cleanNote, describeWithOllama, LocalModelError, noteKey, type ShotNote } from '../smart/notes';

/** A w x h grey picture from f(x, y). */
const picture = (w: number, h: number, f: (x: number, y: number) => number) => {
  const g = new Float32Array(w * h);
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) g[y * w + x] = f(x, y);
  return g;
};

describe('analyse', () => {
  const scene = (x: number, y: number) => 128 + 80 * Math.sin(x / 9) * Math.cos(y / 13) + (x > 120 ? 40 : 0);
  it('hashes the same picture the same after exposure and size changes, a different one far away', () => {
    const a = dHash(picture(256, 192, scene), 256, 192);
    const brighter = dHash(picture(256, 192, (x, y) => scene(x, y) * 0.8 + 20), 256, 192);
    const smaller = dHash(picture(128, 96, (x, y) => scene(x * 2, y * 2)), 128, 96);
    const other = dHash(picture(256, 192, (x, y) => 128 + 80 * Math.cos(x / 5 + y / 7)), 256, 192);
    expect(a).toHaveLength(16);
    expect(hamming(a, brighter)).toBe(0);
    expect(hamming(a, smaller)).toBeLessThanOrEqual(6);
    expect(hamming(a, other)).toBeGreaterThan(16);
  });
  it('groups near-duplicates, keeping first-seen numbering', () => {
    expect(duplicateGroups(['00000000000000ff', 'ffffffffffffff00', '00000000000000fe', null, 'ffffffffffffff01'])).toEqual([0, 1, 0, 2, 1]);
  });
  it('reads a blurred picture as much less sharp', () => {
    const sharp = picture(128, 128, (x, y) => ((x >> 3) + (y >> 3)) % 2 ? 220 : 30);
    const blurred = new Float32Array(sharp.length);
    for (let y = 0; y < 128; y++)
      for (let x = 0; x < 128; x++) {
        let s = 0, n = 0;
        for (let dy = -3; dy <= 3; dy++) for (let dx = -3; dx <= 3; dx++) {
          const xx = Math.min(127, Math.max(0, x + dx)), yy = Math.min(127, Math.max(0, y + dy));
          s += sharp[yy * 128 + xx]; n++;
        }
        blurred[y * 128 + x] = s / n;
      }
    expect(sharpness(blurred, 128, 128)).toBeLessThan(0.2 * sharpness(sharp, 128, 128));
  });
  it('measures loudness per bar, 0 for the quietest and 1 for the loudest', () => {
    const sr = 8000, grid = steadyGrid(120, 8); // bars of 2 s
    const x = new Float32Array(8 * sr);
    for (let i = 0; i < x.length; i++) x[i] = Math.sin(i / 3) * (i < 4 * sr ? 0.1 : 0.8);
    const bars = barEnergy([x], sr, grid, 8);
    expect(bars.map((b) => b.start)).toEqual([0, 2, 4, 6]);
    expect(bars[0].energy).toBeCloseTo(0, 3);
    expect(bars[3].energy).toBeCloseTo(1, 3);
  });
});

describe('notes', () => {
  it('cleans whatever the model answered', () => {
    const n = cleanNote({ summary: '  model  in robe\nlaughing ', shot: 'portrait', people: 2.4, mood: 'playful', quality: 9, subject: { x: 40, y: 0.3 } });
    expect(n).toEqual({ summary: 'model in robe laughing', shot: 'medium', people: 2, mood: 'playful', quality: 5, subject: { x: 0.4, y: 0.3 } });
    expect(cleanNote(null).quality).toBe(3);
  });
  it('keys the cache by file and model', () => {
    expect(noteKey({ name: 'a.jpg', size: 10, lastModified: 5 }, 'm')).toBe('montage.note.v1|m|a.jpg|10|5');
  });
  afterEach(() => vi.unstubAllGlobals());
  it('asks Ollama with the picture and the schema, and explains failures', async () => {
    const fetchMock = vi.fn(async () => new Response(JSON.stringify({ message: { content: '{"summary":"stylist fixing hair","shot":"close","people":2,"mood":"calm","quality":4,"subject":{"x":0.6,"y":0.4}}' } })));
    vi.stubGlobal('fetch', fetchMock);
    const n = await describeWithOllama('http://localhost:11434/', 'qwen3-vl:8b', 'AAAA');
    expect(n.shot).toBe('close');
    const [url, init] = fetchMock.mock.calls[0] as unknown as [string, RequestInit];
    expect(url).toBe('http://localhost:11434/api/chat');
    const body = JSON.parse(init.body as string);
    expect(body.messages[0].images).toEqual(['AAAA']);
    expect(body.format.required).toContain('subject');
    vi.stubGlobal('fetch', vi.fn(async () => new Response('model not found', { status: 404 })));
    await expect(describeWithOllama('http://x', 'nope', 'AAAA')).rejects.toThrow(/ollama pull nope/);
    vi.stubGlobal('fetch', vi.fn(async () => { throw new TypeError('Failed to fetch'); }));
    await expect(describeWithOllama('http://x', 'm', 'AAAA')).rejects.toBeInstanceOf(LocalModelError);
  });
});

const note = (o: Partial<ShotNote> = {}): ShotNote => ({ summary: 'model posing', shot: 'medium', people: 1, mood: 'calm', quality: 3, subject: { x: 0.5, y: 0.4 }, hash: '0', sharpness: 100, ...o });
const shot = (o: Partial<ShotNote> = {}, date: string | null = '2026:12:10 14:00:00'): ShotInfo => ({ kind: 'photo', date, width: 4000, height: 6000, note: note(o) });

describe('edit', () => {
  it('repairs an edit: unknown and repeated ids out, beats rounded, unknown kinds replaced', () => {
    const e = repairEdit({ title: ' Studio  day ', notes: 'x', shots: [
      { id: 2, beats: 3, transition: 'wipe', move: 'zoom' },
      { id: 2, beats: 4, transition: 'fade', move: 'in' },
      { id: 9, beats: 4, transition: 'cut', move: 'in' },
      { id: 1, beats: 16, transition: 'fade', move: 'out' },
    ] }, 3);
    expect(e.title).toBe('Studio day');
    expect(e.shots).toEqual([
      { id: 2, beats: 4, transition: 'cut', move: 'in' }, // the first shot always comes in on a cut
      { id: 1, beats: 8, transition: 'fade', move: 'out' },
    ]);
    expect(() => repairEdit({ shots: [{ id: 7 }] }, 3)).toThrow();
  });
  it('labels soft photos against the batch', () => {
    expect(sharpnessLabels([shot({ sharpness: 100 }), shot({ sharpness: 120 }), shot({ sharpness: 10 })])).toEqual(['sharp', 'sharp', 'soft']);
  });
  it('edits by rules: misses and soft shots out, best of each duplicate group, keepers longer, fades at scene changes', () => {
    const shots = [
      shot({ quality: 3, shot: 'wide' }, '2026:12:10 14:00:00'),
      shot({ quality: 4 }, '2026:12:10 14:01:00'), // group 1, the better one
      shot({ quality: 3 }, '2026:12:10 14:01:02'), // group 1
      shot({ quality: 1 }, '2026:12:10 14:02:00'), // a miss
      shot({ quality: 3, sharpness: 5 }, '2026:12:10 14:03:00'), // soft
      shot({ quality: 5, shot: 'close' }, '2026:12:10 15:00:00'), // a keeper, an hour later
      shot({ quality: 3, shot: 'detail' }, '2026:12:10 15:01:00'),
    ];
    const e = localEdit(shots, [0, 1, 1, 2, 3, 4, 5], 4, null);
    expect(e.shots.map((s) => s.id)).toEqual([1, 2, 6, 7]);
    expect(e.shots.map((s) => s.beats)).toEqual([4, 4, 8, 2]);
    expect(e.shots.map((s) => s.transition)).toEqual(['cut', 'cut', 'fade', 'cut']);
    expect(e.shots.map((s) => s.move)).toEqual(['in', 'in', 'out', 'still']);
    expect(e.notes).toMatch(/3 left out/);
  });
  it('drops the weakest shots until the edit fits the music', () => {
    const shots = Array.from({ length: 20 }, (_, i) => shot({ quality: (i % 3) + 2, hash: String(i) }));
    const e = localEdit(shots, shots.map((_, i) => i), 4, { bpm: 120, duration: 20, bars: [] });
    const seconds = e.shots.reduce((t, s) => t + s.beats, 0) * 0.5;
    expect(seconds).toBeLessThanOrEqual(18);
    expect(e.shots.every((s) => shots[s.id - 1].note.quality >= 3)).toBe(true);
  });
  it('tells Claude about the shots in words only: no file names, one line each, the music by bar', () => {
    const t = editRequest([shot({ summary: 'make-up artist at work' }), { ...shot(), kind: 'clip', duration: 6.5 }], [0, 0], 4, { bpm: 120, duration: 90, bars: [{ start: 0, energy: 0 }, { start: 2, energy: 1 }] }, 'calm reel');
    expect(t).toContain('Brief: calm reel');
    expect(t).toContain('#1 photo, portrait, 14:00 | medium, 1 person, calm, quality 3, sharp | duplicate group 1 | make-up artist at work');
    expect(t).toContain('#2 clip 6.5 s');
    expect(t).toContain('0.0:0 2.0:9');
    expect(t).not.toMatch(/\.jpe?g|\.arw/i);
    expect(estimateCost(t, 2)).toBeGreaterThan(0.05);
    expect(estimateCost(t, 2)).toBeLessThan(0.2);
  });
  it('has a schema structured outputs accept: closed objects, every field required', () => {
    expect(EDIT_SCHEMA.additionalProperties).toBe(false);
    expect(EDIT_SCHEMA.properties.shots.items.additionalProperties).toBe(false);
    expect(EDIT_SCHEMA.properties.shots.items.required).toHaveLength(4);
  });
});

describe('planner with a smart edit', () => {
  it('uses the edit\'s beats, transitions and moves, and leaves the plain plan alone without them', () => {
    const grid = steadyGrid(120, 120);
    const items: PlanItem[] = [
      { kind: 'photo', width: 6000, height: 4000, beats: 8, move: 'in', focus: { x: 0.8, y: 0.3 } },
      { kind: 'photo', width: 6000, height: 4000, beats: 2, transition: 'fade', move: 'out', focus: { x: 0.2, y: 0.6 } },
      { kind: 'photo', width: 6000, height: 4000, beats: 1, transition: 'cut', move: 'still' },
    ];
    const p = planMontage(items, grid, { pace: 'medium', style: 'cuts', width: 1920, height: 1080 });
    const cuts = p.segments.slice(1).map((s) => s.start + s.transition.duration / 2);
    expect(cuts[0]).toBeCloseTo(4, 6); // 8 beats
    expect(cuts[1] - cuts[0]).toBeCloseTo(1, 6); // 2 beats
    expect(p.segments[1].transition.kind).toBe('fade');
    expect(p.segments[2].transition.kind).toBe('cut');
    // In: ends tight, around the subject on the right.
    const m0 = p.segments[0].motion!;
    expect(m0.to.w).toBeLessThan(m0.from.w);
    expect(m0.to.x + m0.to.w / 2).toBeGreaterThan(0.55); // as far right as a 1.15 zoom allows
    expect(p.segments[1].motion!.from.w).toBeLessThan(p.segments[1].motion!.to.w);
    const plain = planMontage(items.map(({ kind, width, height }) => ({ kind, width, height })), grid, { pace: 'medium', style: 'cuts', width: 1920, height: 1080 });
    expect(plain.segments.slice(1).map((s) => s.start)).toEqual([2, 4]);
  });
  it('pans a portrait in a landscape frame onto the subject', () => {
    const m = kenBurnsOn(4000, 6000, 1920, 1080, { x: 0.5, y: 0.85 }, 'in');
    const c = coverRect(4000, 6000, 1920, 1080);
    expect(m.to.y).toBeGreaterThan(m.from.y);
    for (const r of [m.from, m.to]) {
      expect(r.y).toBeGreaterThanOrEqual(0);
      expect(r.y + r.h).toBeLessThanOrEqual(1 + 1e-9);
      expect(r.w).toBeLessThanOrEqual(c.w + 1e-9);
    }
  });
});
