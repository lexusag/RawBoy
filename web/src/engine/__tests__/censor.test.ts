import { describe, expect, it } from 'vitest';
import {
  activeCensorLayers,
  CENSOR_DEFAULT_SIZES,
  CENSOR_DEFAULT_SOFTNESS,
  CENSOR_FLARES,
  CENSOR_LEAKS,
  censorFlare,
  censorFlares,
  censorLeak,
  censorLeaks,
  coverBox,
  coverRadius,
  facingCover,
  colourHex,
  MAX_CENSOR_LAYERS,
  MAX_CENSOR_SHAPES,
  newCensorLayer,
  parseCensor,
  parseColour,
  withCensorEffect,
  withCover,
  type CensorLayer,
  type CensorShape,
  type CensorStroke,
} from '../develop/Censor';
import { agxCurve, sceneToDisplay } from '../develop/CensorColour';
import { CensorRaster } from '../develop/CensorRaster';
import { developParams } from '../develop/DevelopParams';
import { decodeEdits, encodeEdits } from '../develop/Edits';
import { capturePreset, PRESET_GROUPS } from '../develop/Presets';
import { randomFilmLeak } from '../develop/FilmLeaks';
import { randomFlare } from '../develop/LensFlares';
import { packCensor } from '../gl/CensorPass';
import { CensorScatter, censorCover } from '../gl/CensorScatter';
import { BLOOM_TAIL_BANDS } from '../gl/BloomTail';
import type { PreviewImage } from '../gl/PreviewImage';
import { floatToHalf } from '../util/half';

const stroke = (points: number[], extra: Partial<CensorStroke> = {}): CensorStroke => ({
  id: `s${points.join('-')}`,
  erase: false,
  radius: 0.05,
  hardness: 80,
  points,
  ...extra,
});
const shape = (extra: Partial<CensorShape> = {}): CensorShape => ({ id: 'e', kind: 'ellipse', cx: 0.5, cy: 0.5, rx: 0.1, ry: 0.05, angle: 0, ...extra });
const at = (r: CensorRaster, x: number, y: number) => {
  const i = (Math.round(y * (r.height - 1)) * r.width + Math.round(x * (r.width - 1))) * 4;
  return Array.from(r.mask.slice(i, i + 4));
};
const IDENTITY = new Float32Array([1, 0, 0, 0, 1, 0, 0, 0, 1]);

describe('censor brush raster', () => {
  it('covers along the spline and nowhere far from it', () => {
    const r = new CensorRaster(200, 100);
    r.sync([stroke([0.2, 0.5, 0.5, 0.5, 0.8, 0.5])]);
    expect(at(r, 0.35, 0.5)[0]).toBe(255);
    expect(at(r, 0.8, 0.5)[0]).toBe(255);
    expect(at(r, 0.5, 0.05)[0]).toBe(0);
    expect(at(r, 0.05, 0.5)[0]).toBe(0);
  });

  it('draws the same when a stroke grows point by point as in one go', () => {
    const pts = [0.1, 0.2, 0.25, 0.35, 0.4, 0.3, 0.55, 0.6, 0.7, 0.55, 0.85, 0.8];
    const whole = new CensorRaster(160, 120);
    whole.sync([stroke([0.9, 0.1]), { ...stroke(pts), id: 'grow' }]);
    const grown = new CensorRaster(160, 120);
    for (let n = 2; n <= pts.length; n += 2) grown.sync([stroke([0.9, 0.1]), { ...stroke(pts.slice(0, n)), id: 'grow' }]);
    let diff = 0;
    for (let i = 0; i < whole.mask.length; i++) diff = Math.max(diff, Math.abs(whole.mask[i] - grown.mask[i]));
    expect(diff).toBeLessThanOrEqual(1);
  });

  it('leaves earlier strokes whole where a growing stroke turns back', () => {
    // An L that ends inside the box of its first leg and its second, over a stroke that fills that corner.
    const under = stroke([0.2, 0.2, 0.8, 0.2, 0.8, 0.8, 0.2, 0.8, 0.5, 0.5], { radius: 0.08 });
    const pts = [0.2, 0.3, 0.3, 0.3, 0.4, 0.3, 0.55, 0.3, 0.7, 0.35, 0.7, 0.5, 0.7, 0.65, 0.7, 0.8, 0.5, 0.75, 0.35, 0.65, 0.25, 0.5];
    const erase = (n: number) => ({ ...stroke(pts.slice(0, n), { radius: 0.02, erase: true }), id: 'grow' });
    const whole = new CensorRaster(160, 120);
    whole.sync([under, erase(pts.length)]);
    const grown = new CensorRaster(160, 120);
    for (let n = 2; n <= pts.length; n += 2) grown.sync([under, erase(n)]);
    let diff = 0;
    for (let i = 0; i < whole.mask.length; i++) diff = Math.max(diff, Math.abs(whole.mask[i] - grown.mask[i]));
    expect(diff).toBeLessThanOrEqual(1);
  });

  it('is deterministic and reports what changed', () => {
    const a = new CensorRaster(100, 100);
    const b = new CensorRaster(100, 100);
    const s = [stroke([0.3, 0.3, 0.6, 0.7])];
    a.sync(s);
    b.sync(s);
    expect(a.mask).toEqual(b.mask);
    const v = a.version;
    expect(a.pendingRect(v)).toBeNull();
    a.sync([...s, stroke([0.9, 0.9])]);
    const rect = a.pendingRect(v);
    expect(rect).not.toBeNull();
    if (rect && rect !== 'all') expect(rect.x).toBeGreaterThan(50);
  });

  it('erases what was painted before, not what comes after', () => {
    const r = new CensorRaster(100, 100);
    const paint = stroke([0.5, 0.5], { radius: 0.1 });
    const erase = stroke([0.5, 0.5], { erase: true, radius: 0.04, id: 'e' });
    r.sync([paint, erase]);
    expect(at(r, 0.5, 0.5)[0]).toBe(0);
    expect(at(r, 0.5, 0.5)[1]).toBe(255);
    expect(at(r, 0.56, 0.5)[0]).toBeGreaterThan(200);
    r.sync([paint, erase, { ...stroke([0.5, 0.5], { radius: 0.1 }), id: 'again' }]);
    expect(at(r, 0.5, 0.5)[0]).toBe(255);
  });

  it('keeps a picked colour, and an Auto stroke takes it back', () => {
    const r = new CensorRaster(100, 100);
    r.sync([stroke([0.5, 0.5], { colour: '#ff0000', colourMix: 100 })]);
    const i = (50 * 100 + 50) * 4;
    expect(Array.from(r.colour.slice(i, i + 4))).toEqual([255, 0, 0, 255]);
    r.sync([stroke([0.5, 0.5], { colour: '#ff0000', colourMix: 100 }), stroke([0.5, 0.5], { id: 'auto' })]);
    expect(r.colour[i + 3]).toBe(0);
  });

  it('pen widths thin the stroke', () => {
    const r = new CensorRaster(200, 100);
    r.sync([stroke([0.2, 0.5, 0.8, 0.5], { widths: [1, 0.3] })]);
    // radius 0.05 of 200 px = 10 px at full pressure, 3 px at the light end.
    expect(at(r, 0.2, 0.5 + 8 / 99)[0]).toBeGreaterThan(0);
    expect(at(r, 0.8, 0.5 + 8 / 99)[0]).toBe(0);
  });
});

describe('censor layers', () => {
  const layer = (change: Partial<CensorLayer>): CensorLayer => ({ ...newCensorLayer('mosaic'), strokes: [stroke([0.5, 0.5])], ...change });

  it('round-trips through edits sidecars, never carried in presets', () => {
    const defaults = developParams();
    const l = layer({ shapes: [shape({ kind: 'rect', cx: 0.2 }), shape({ cx: 0.4, cy: 0.6, angle: 30 })], strokes: [stroke([0.123456789, 0.5, 0.6, 0.7], { widths: [0.5, 1], colour: '#AABBCC', colourMix: 40 })] });
    const params = { ...defaults, censor: [l] };
    const text = encodeEdits(params, defaults)!;
    const back = decodeEdits(text, defaults)!.censor;
    expect(back).toHaveLength(1);
    expect(back[0].effect).toBe('mosaic');
    // The first ellipse is written where RawBoy before shapes looks for it.
    const written = JSON.parse(text).values.censor[0];
    expect(written.ellipse).toMatchObject({ cx: 0.4, cy: 0.6, rx: 0.1, ry: 0.05, angle: 30 });
    expect(written.shapes).toHaveLength(1);
    const bare = (s: CensorShape) => ({ ...s, id: '' });
    expect(back[0].shapes.map(bare)).toEqual([l.shapes[1], l.shapes[0]].map(bare));
    expect(back[0].strokes[0].points[0]).toBeCloseTo(0.12346, 6);
    expect(back[0].strokes[0].widths).toEqual([0.5, 1]);
    expect(back[0].strokes[0].colour).toBe('#aabbcc');
    expect(back[0].strokes[0].colourMix).toBe(40);
    const preset = capturePreset('All', params, PRESET_GROUPS.map((g) => g.key));
    expect(JSON.stringify(preset)).not.toContain('censor');
  });

  it('cleans what it parses', () => {
    const parsed = parseCensor([{ effect: 'nope', size: 9, strength: -3, strokes: [{ points: [0.1, 0.2, 0.3], radius: 7, colour: 'red' }] }, 5, null]);
    expect(parsed).toHaveLength(1);
    expect(parsed[0].effect).toBe('paint');
    expect(parsed[0].strength).toBe(0);
    expect(parsed[0].strokes[0].points).toEqual([0.1, 0.2]);
    expect(parsed[0].strokes[0].colour).toBeUndefined();
    expect(parseCensor(Array.from({ length: 9 }, () => ({})))).toHaveLength(MAX_CENSOR_LAYERS);
  });

  it('opens layers saved with one ellipse', () => {
    const [l] = parseCensor([{ effect: 'mosaic', ellipse: { cx: 0.3, cy: 0.4, rx: 0.1, ry: 0.05, angle: 12 }, strokes: [] }]);
    expect(l.shapes).toEqual([{ id: l.shapes[0].id, kind: 'ellipse', cx: 0.3, cy: 0.4, rx: 0.1, ry: 0.05, angle: 12 }]);
    const many = parseCensor([{ effect: 'blur', shapes: Array.from({ length: 20 }, () => shape()) }]);
    expect(many[0].shapes).toHaveLength(MAX_CENSOR_SHAPES);
  });

  it('keeps a light look and its settings', () => {
    const defaults = developParams();
    const leak = { ...newCensorLayer('leak'), shapes: [shape()], light: censorLeak('streak', 0.4) };
    const flare = { ...newCensorLayer('flare'), shapes: [shape()], flare: censorFlare('rays', 0.6) };
    const blur = { ...newCensorLayer('blur'), shapes: [shape()], blades: 7 };
    const back = decodeEdits(encodeEdits({ ...defaults, censor: [leak, flare, blur] }, defaults)!, defaults)!.censor;
    expect(back.map((l) => l.effect)).toEqual(['leak', 'flare', 'blur']);
    expect({ ...back[0].light, id: '' }).toEqual({ ...leak.light, id: '' });
    expect(back[1].flare?.type).toBe('rays');
    expect(back[1].flare?.seed).toBeCloseTo(flare.flare.seed, 5);
    expect(back[2].blades).toBe(7);
  });

  it('boxes what a layer covers and lays its light over it', () => {
    const one = layer({ strokes: [], shapes: [shape({ angle: 90 })] });
    expect(coverBox(one, 4000, 2000)).toEqual({ cx: 2000, cy: 1000, hx: 400, hy: 200, angle: Math.PI / 2 });
    expect(coverRadius(one)).toBe(0.05);
    const both = layer({ shapes: [shape({ cx: 0.2 })], strokes: [stroke([0.8, 0.5])] });
    const b = coverBox(both, 4000, 2000)!;
    expect(b.cx - b.hx).toBeCloseTo(400, 6);
    expect(b.cx + b.hx).toBeCloseTo(3400, 6);
    expect(coverBox(layer({ strokes: [stroke([0.5, 0.5], { erase: true })] }), 100, 100)).toBeNull();
    for (const t of CENSOR_LEAKS) {
      const l = { ...newCensorLayer('leak'), shapes: [shape()], light: censorLeak(t, 0.3) };
      const [f] = censorLeaks([l], 4000, 2000);
      // The leak reaches past the cover all round.
      expect(f.w * 4000).toBeGreaterThan(400);
      expect(f.h * 2000).toBeGreaterThan(200);
      expect(censorLeaks([{ ...l, enabled: false }], 4000, 2000)).toHaveLength(0);
    }
    for (const t of CENSOR_FLARES) {
      const l = { ...newCensorLayer('flare'), strength: 50, shapes: [shape()], flare: censorFlare(t, 0.3) };
      const [f] = censorFlares([l], 4000, 2000);
      expect(f.intensity).toBeCloseTo(l.flare.intensity / 2, 6);
      if (t !== 'aperture') expect([f.x, f.y]).toEqual([0.5, 0.5]);
    }
  });

  it('shoots a streak in from the photo\'s edge and past the cover', () => {
    for (let i = 0; i < 40; i++) {
      const angle = censorLeak('streak', i / 40).angle;
      expect(Math.min(Math.abs(angle), 180 - Math.abs(angle))).toBeLessThanOrEqual(25);
    }
    const bare = { ...newCensorLayer('leak'), light: { ...censorLeak('streak', 0.3), angle: 0 } };
    const left = withCover(bare, { ...bare, shapes: [shape({ cx: 0.3 })] });
    const right = withCover(bare, { ...bare, shapes: [shape({ cx: 0.7 })] });
    // It comes from the nearer side, and only the first cover turns it.
    expect([left.light?.angle, right.light?.angle]).toEqual([0, 180]);
    expect(withCover(left, { ...left, shapes: [shape({ cx: 0.9 })] }).light?.angle).toBe(0);
    expect(facingCover({ ...left, effect: 'blur', shapes: [shape({ cx: 0.9 })] }).light?.angle).toBe(0);
    const [f] = censorLeaks([left], 4000, 2000);
    // Its light starts 0.6 half lengths before the box's middle: at the photo's edge; it ends well past the cover.
    expect((f.cx - 0.6 * (f.w / 2)) * 4000).toBeCloseTo(0, 6);
    expect((f.cx + f.w / 2) * 4000).toBeGreaterThan(1600 * 1.3);
  });

  it('gives each look its own edge softness and leaves saved edits as they were', () => {
    expect(newCensorLayer('blur').softness).toBe(CENSOR_DEFAULT_SOFTNESS.blur);
    expect(withCensorEffect(newCensorLayer('blur'), 'mosaic').softness).toBe(0);
    expect(withCensorEffect(newCensorLayer('mosaic'), 'wash')).toMatchObject({ softness: 60, name: 'Soft colour' });
    const defaults = developParams();
    const wash = { ...newCensorLayer('wash'), softness: 35, shapes: [shape()] };
    const [back] = decodeEdits(encodeEdits({ ...defaults, censor: [wash] }, defaults)!, defaults)!.censor;
    expect([back.effect, back.softness]).toEqual(['wash', 35]);
    expect(parseCensor([{ effect: 'blur' }])[0].softness).toBe(0);
  });

  it('draws only enabled, covering, strong layers', () => {
    const layers = [layer({}), layer({ enabled: false }), layer({ strength: 0 }), layer({ strokes: [] })];
    expect(activeCensorLayers(layers)).toHaveLength(1);
  });

  it('opens retired effects as current ones and switches to an effect with its own size', () => {
    const parsed = parseCensor([{ effect: 'ink', strokes: [] }, { effect: 'heal', strokes: [] }, { effect: 'hatching', contrast: 30, keepColour: 140 }]);
    expect(parsed.map((l) => l.effect)).toEqual(['glass', 'paint', 'hatching']);
    expect(parsed[2].contrast).toBe(30);
    expect(parsed[2].keepColour).toBe(100);
    const oil = withCensorEffect(newCensorLayer('mosaic'), 'paint');
    expect(oil.size).toBe(CENSOR_DEFAULT_SIZES.paint);
    expect(oil.name).toBe('Oil paint');
  });

  it('blurs a small cover by its size and a large one as a lens does', () => {
    const src = { width: 4, height: 3, pixels: new Uint16Array(36), fullWidth: 4000, fullHeight: 3000 };
    const disc = (ry: number, size: number) => packCensor([{ ...newCensorLayer('blur'), size, shapes: [shape({ rx: 0.4, ry })] }], 4000, 3000, () => null, src, IDENTITY, 1, 1)!;
    expect(disc(0.01, 0.006).param[0]).toBeCloseTo(36, 3);
    expect(disc(0.3, 0.006).param[0]).toBeCloseTo(112, 3);
    expect(disc(0.3, CENSOR_DEFAULT_SIZES.blur).param[0]).toBeCloseTo(189.63, 1);
    expect(disc(0.3, 0.08).param[0]).toBeCloseTo(320, 3);
    expect(disc(0.3, 0.02).edge[0]).toBeCloseTo(0.75, 6);
  });

  it('packs sizes in full-resolution pixels', () => {
    const src = { width: 4, height: 3, pixels: new Uint16Array(36), fullWidth: 4000, fullHeight: 3000 };
    const u = packCensor([layer({ size: 0.02, shapes: [shape({ angle: 90 }), shape({ kind: 'rect' })] })], 4000, 3000, () => null, src, IDENTITY, 1, 1)!;
    expect(u.count).toBe(1);
    expect(u.param[0]).toBeCloseTo(80, 4);
    expect(Array.from(u.shape.slice(0, 4))).toEqual([2000, 1500, 400, 200]);
    expect(Array.from(u.param.slice(2, 4))).toEqual([0, 2]);
    expect([u.turn[3], u.turn[7]]).toEqual([0, 1]);
    // The covers are averaged over their short radius.
    expect(u.kind[1]).toBeCloseTo(200, 3);
    expect(u.turn[0]).toBeCloseTo(0, 6);
    const glass = packCensor([layer({ glassColour: 40, contrast: 20, keepColour: 80 })], 4000, 3000, () => null, src, IDENTITY, 1, 1)!;
    expect(Array.from(glass.extra.slice(0, 3))).toEqual([0.4, 0.2, 0.8].map(Math.fround));
    expect(packCensor([layer({})], 4000, 3000, () => null, null, IDENTITY, 1, 1)).toBeNull();
  });
});

describe('light that hides what is under it', () => {
  const src = { width: 4, height: 3, pixels: new Uint16Array(36), fullWidth: 4000, fullHeight: 3000 };
  it('goes to the censor pass without a censor layer', () => {
    const leak = { ...randomFilmLeak('blob', 1.5, 0.2), hide: true };
    const flare = { ...randomFlare('ball', 1.5, 0.2), hide: true };
    const pack = (leaks: (typeof leak)[], flares: (typeof flare)[]) => packCensor([], 4000, 3000, () => null, src, IDENTITY, 1, 1, { leaks, flares });
    expect(pack([{ ...leak, hide: false }], [])).toBeNull();
    const u = pack([leak], [flare])!;
    expect([u.count, u.hideLeaks.count, u.hideFlares.count]).toEqual([0, 1, 1]);
  });
});

describe('light scattered from under a cover', () => {
  // A lamp in the middle of a dark photo.
  const photo = (w: number, h: number): PreviewImage => {
    const pixels = new Uint16Array(w * h * 3);
    for (let y = h / 2 - 2; y < h / 2 + 2; y++) for (let x = w / 2 - 2; x < w / 2 + 2; x++) for (let c = 0; c < 3; c++) pixels[(y * w + x) * 3 + c] = floatToHalf(20);
    return { width: w, height: h, pixels, fullWidth: 4000, fullHeight: 3000 };
  };
  const halo = photo(64, 48);
  const pack = (shapes: CensorShape[]) => packCensor([layerOf(shapes)], 4000, 3000, () => null, halo, IDENTITY, 1, 1)!;
  const layerOf = (shapes: CensorShape[]): CensorLayer => ({ ...newCensorLayer('mosaic'), shapes });

  it('counts the cover as the shader does', () => {
    const c = censorCover(pack([shape({ rx: 0.2, ry: 0.1 })]), 64, 48);
    expect(c[24 * 64 + 32]).toBe(1);
    expect(c[24 * 64 + 2]).toBe(0);
    const r = censorCover(pack([shape({ kind: 'rect', rx: 0.2, ry: 0.1 })]), 64, 48);
    expect(r.reduce((a, b) => a + b)).toBeGreaterThan(c.reduce((a, b) => a + b));
    // Edge softness fades out past the outline and uncovers nothing inside it.
    const soft = censorCover(packCensor([{ ...layerOf([shape({ rx: 0.2, ry: 0.1 })]), softness: 50 }], 4000, 3000, () => null, halo, IDENTITY, 1, 1)!, 64, 48);
    expect(soft.every((v, i) => v >= c[i])).toBe(true);
    expect(soft.reduce((a, b) => a + b)).toBeGreaterThan(1.5 * c.reduce((a, b) => a + b));
  });

  it('leaves a covered lamp out of the bloom tail', () => {
    const scatter = new CensorScatter();
    const tail: PreviewImage = { width: 16, height: 12 * BLOOM_TAIL_BANDS, pixels: new Uint16Array(16 * 12 * BLOOM_TAIL_BANDS * 3).fill(floatToHalf(1)), fullWidth: 4000, fullHeight: 3000 };
    const covered = scatter.tail(pack([shape({ rx: 0.2, ry: 0.15 })]), halo, tail);
    expect([covered.width, covered.height]).toEqual([tail.width, tail.height]);
    expect(Math.max(...covered.pixels)).toBe(0);
    const beside = scatter.tail(pack([shape({ cx: 0.1, rx: 0.05, ry: 0.05 })]), halo, tail);
    expect(Math.max(...beside.pixels)).toBeGreaterThan(0);
    expect(scatter.tail(pack([shape({ cx: 0.1, rx: 0.05, ry: 0.05 })]), halo, tail)).toBe(beside);
  });
});

describe('censor colours', () => {
  it('reads and writes hex', () => {
    expect(parseColour('#ff8000')).toEqual([1, 128 / 255, 0]);
    expect(parseColour('ff8000')).toBeNull();
    expect(colourHex([1, 0.5, 0])).toBe('#ff8000');
  });

  it('the eyedropper is the inverse of the shader: grey at middle grey', () => {
    // AgX's pivot: scene 0.18 * 2^-? lands on display ~0.5 on the curve; equal channels stay neutral.
    const d = sceneToDisplay([0.18, 0.18, 0.18], IDENTITY, 1, 1);
    expect(Math.abs(d[0] - d[1])).toBeLessThan(0.01);
    expect(Math.abs(d[1] - d[2])).toBeLessThan(0.01);
    expect(d[0]).toBeGreaterThan(0.2);
    expect(d[0]).toBeLessThan(0.8);
    expect(sceneToDisplay([0.5, 0.5, 0.5], IDENTITY, 1, 1)[0]).toBeGreaterThan(d[0]);
    expect(agxCurve(0)).toBeLessThan(0.01);
    expect(agxCurve(1)).toBeGreaterThan(0.95);
  });
});
