import { describe, expect, it } from 'vitest';
import {
  activeCensorLayers,
  CENSOR_DEFAULT_SIZES,
  CENSOR_DEFAULT_SOFTNESS,
  CENSOR_FLARES,
  CENSOR_LEAKS,
  CENSOR_OUTLINE_MAX,
  censorInk,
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
  bendTowards,
  newCensorLayer,
  newCensorShape,
  parseCensor,
  parseColour,
  placedStripes,
  lengthTo,
  shapeAt,
  shapeOutline,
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
import { reachableInk } from '../develop/InkColour';
import { capturePreset, PRESET_GROUPS } from '../develop/Presets';
import { packFilmLeaks, randomFilmLeak } from '../develop/FilmLeaks';
import { randomFlare } from '../develop/LensFlares';
import { packCensor } from '../gl/CensorPass';
import { CensorScatter, censorCover } from '../gl/CensorScatter';
import { BLOOM_TAIL_BANDS } from '../gl/BloomTail';
import type { PreviewImage } from '../gl/PreviewImage';
import { LensInfo } from '../lens/LensInfo';
import { LensTransform } from '../lens/LensTransform';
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

  it('goes on to a light blur below the smallest size that hides', () => {
    const src = { width: 4, height: 3, pixels: new Uint16Array(36), fullWidth: 4000, fullHeight: 3000 };
    const pack = (ry: number, size: number, effect: CensorLayer['effect'] = 'blur') => packCensor([{ ...newCensorLayer(effect), size, shapes: [shape({ rx: 0.4, ry })] }], 4000, 3000, () => null, src, IDENTITY, 1, 1)!;
    const disc = (ry: number, size: number) => pack(ry, size).param[0];
    expect(disc(0.3, 0.001)).toBeCloseTo(4, 4);
    expect(disc(0.01, 0.001)).toBeCloseTo(4, 4);
    expect(disc(0.3, 0.005999)).toBeCloseTo(112, 0);
    const sizes = Array.from({ length: 60 }, (_, i) => 0.001 * 80 ** (i / 59)).map((s) => disc(0.3, s));
    for (let i = 1; i < sizes.length; i++) expect(sizes[i]).toBeGreaterThan(sizes[i - 1]);
    // Over what another layer hides it stays as wide as one that hides.
    expect(pack(0.3, 0.001).extra[0]).toBeCloseTo(112, 3);
    expect(pack(0.3, 0.02).extra[0]).toBeCloseTo(disc(0.3, 0.02), 3);
    // Only the lens blur: the other looks keep their floor.
    expect(parseCensor([{ effect: 'blur', size: 0.0001 }, { effect: 'mosaic', size: 0.0001 }]).map((l) => l.size)).toEqual([0.001, 0.006]);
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

describe('censor stripes', () => {
  const bent = shape({ kind: 'stripe', rx: 0.2, ry: 0.05, bend: 50 });

  it('keeps its bend in edits sidecars; other shapes have none', () => {
    const l: CensorLayer = { ...newCensorLayer('wash'), shapes: [shape(), bent] };
    const back = decodeEdits(encodeEdits({ ...developParams(), censor: [l] }, developParams())!, developParams())!.censor;
    expect(back[0].shapes.map(({ id: _id, ...s }) => s)).toEqual(l.shapes.map(({ id: _id, ...s }) => s));
    const [s, e] = parseCensor([{ effect: 'blur', shapes: [{ ...bent, bend: 400 }, { ...shape(), bend: 40 }] }])[0].shapes;
    expect(s.bend).toBe(100);
    expect(e.bend).toBeUndefined();
  });

  it('is as wide at its ends as in its middle, and grows evenly', () => {
    // Half of a half circle: its ends point 45 degrees up, 0.2 along an arc of radius 0.255.
    const uv = shapeOutline(bent);
    const v = uv.filter((_, i) => i % 2 === 1);
    expect(Math.min(...v)).toBeCloseTo(-0.05, 5);
    expect(Math.max(...v)).toBeCloseTo(0.10347, 3);
    expect(Math.max(...uv.filter((_, i) => i % 2 === 0))).toBeCloseTo(0.2076, 3);
    expect(Math.min(...shapeOutline(bent, 0.03).filter((_, i) => i % 2 === 1))).toBeCloseTo(-0.08, 5);
    expect(bendTowards(bent, ...shapeAt(bent, 0.1))).toBe(50);
    expect(lengthTo(bent, ...shapeAt({ ...bent, rx: 0.3 }, 0.3))).toBeCloseTo(0.3, 5);
    expect(shapeAt({ ...bent, bend: 100 }, 0.2, 0.01)[0]).toBeCloseTo(0.4 / Math.PI - 0.01, 5);
    expect(bendTowards(bent, 0.1, -5)).toBe(-100);
    expect(bendTowards(bent, 0.01, 0.025)).toBeNull();
  });

  it('boxes the side it hangs to', () => {
    const one = coverBox({ ...newCensorLayer('blur'), shapes: [bent] }, 3000, 2000)!;
    expect(one.cx).toBeCloseTo(1500, 3);
    expect(one.cy).toBeCloseTo(1000 + ((0.10347 - 0.05) / 2) * 3000, 0);
    expect(one.hy).toBeCloseTo(((0.10347 + 0.05) / 2) * 3000, 0);
    const turned = coverBox({ ...newCensorLayer('blur'), shapes: [{ ...bent, angle: 90 }, shape({ rx: 0.01, ry: 0.01 })] }, 3000, 2000)!;
    expect(turned.hx).toBeCloseTo(one.hy, 0);
    expect(turned.cx).toBeCloseTo(1500 - (one.cy - 1000), 0);
  });

  it('starts soft enough to be a gradient, unless the softness was set by hand', () => {
    const add = (l: CensorLayer, s: CensorShape) => withCover(l, { ...l, shapes: [...l.shapes, s] });
    expect(add(newCensorLayer('mosaic'), newCensorShape('stripe')).softness).toBe(80);
    expect(add(newCensorLayer('mosaic'), newCensorShape('rect')).softness).toBe(0);
    expect(add({ ...newCensorLayer('mosaic'), softness: 12 }, newCensorShape('stripe')).softness).toBe(12);
    const two = add({ ...add(newCensorLayer('blur'), newCensorShape('stripe')), softness: 50 }, newCensorShape('stripe'));
    expect(two.softness).toBe(50);
    expect(withCensorEffect(two, 'paint').softness).toBe(80);
  });

  it('lays a streak of light along itself, and a flare on its middle', () => {
    const l: CensorLayer = { ...newCensorLayer('leak'), shapes: [bent], softness: 80 };
    const [band] = censorLeaks([l], 3000, 2000);
    expect(band).toMatchObject({ band: true, cx: 0.5, cy: 0.5, angle: 0, turn: 0 });
    // Its soft edge reaches 1.2 short radii past the outline: 0.06 of the long side.
    expect(band.w).toBeCloseTo(2 * 0.26, 5);
    expect(band.h).toBeCloseTo(2 * 0.11 * 1.5, 5);
    expect(band.variant).toBeCloseTo((100 * 0.05) / 0.11, 5);
    expect(band.amount).toBeCloseTo(100 * (Math.PI / 4 / 0.2) * 0.26, 4);
    expect(packFilmLeaks([band], 3000, 2000, new Set([band.id])).form.slice(0, 2)).toEqual(new Float32Array([14, 4]));
    expect(JSON.stringify(encodeEdits({ ...developParams(), censor: [l] }, developParams()))).not.toContain('band');
    // With a second shape it is a beam over both again.
    expect(censorLeaks([{ ...l, shapes: [bent, shape()] }], 3000, 2000)[0].band).toBeUndefined();
    const flare = (s: CensorShape) => censorFlares([{ ...newCensorLayer('flare'), flare: censorFlare('ball', 0.3), shapes: [s] }], 3000, 2000)[0].size;
    expect(flare({ ...bent, bend: 0 })).toBeCloseTo((2.5 * 0.05) / 0.13, 5);
    expect(flare(shape({ rx: 0.2 }))).toBeCloseTo(0.2 / 0.13, 5);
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
    // A straight stripe is a rectangle; a bent one covers its own middle line from end to end.
    censorCover(pack([shape({ kind: 'stripe', rx: 0.2, ry: 0.1, bend: 0 })]), 64, 48).forEach((v, i) => expect(v).toBeCloseTo(r[i], 5));
    const b = censorCover(pack([shape({ kind: 'stripe', rx: 0.3, ry: 0.05, bend: 60 })]), 64, 48);
    for (const u of [-0.28, -0.15, 0, 0.15, 0.28]) {
      const [x, down] = shapeAt(shape({ kind: 'stripe', rx: 0.3, bend: 60 }), u);
      const y = Math.floor((0.5 + (down * 4) / 3) * 48);
      expect(b[y * 64 + Math.floor((0.5 + x) * 64)]).toBe(1);
      expect(b[(y - 12) * 64 + Math.floor((0.5 + x) * 64)]).toBe(0);
    }
    // Edge softness fades out past the outline and uncovers nothing inside it.
    const soft = censorCover(packCensor([{ ...layerOf([shape({ rx: 0.2, ry: 0.1 })]), softness: 50 }], 4000, 3000, () => null, halo, IDENTITY, 1, 1)!, 64, 48);
    expect(soft.every((v, i) => v >= c[i])).toBe(true);
    expect(soft.reduce((a, b) => a + b)).toBeGreaterThan(1.5 * c.reduce((a, b) => a + b));
  });

  it('covers up to the hard edge of stripes and tape, corners and all', () => {
    for (const effect of ['bar', 'tape'] as const) {
      const over = (s: CensorShape) => censorCover(packCensor([{ ...newCensorLayer(effect), shapes: [s] }], 4000, 3000, () => null, halo, IDENTITY, 1, 1)!, 64, 48);
      const box = over(shape({ kind: 'rect', cx: 0.5, cy: 0.5, rx: 0.25, ry: 0.25 }));
      // 32 x 32 cells, each all or nothing.
      expect(box.reduce((a, b) => a + b)).toBe(32 * 32);
      expect([box[8 * 64 + 16], box[8 * 64 + 15], box[7 * 64 + 16]]).toEqual([1, 0, 0]);
      expect(over(shape({ rx: 0.25, ry: 0.25 })).every((v) => v === 0 || v === 1)).toBe(true);
    }
    // The same shape under another look is made anew.
    const scatter = new CensorScatter();
    const tail: PreviewImage = { width: 16, height: 12 * BLOOM_TAIL_BANDS, pixels: new Uint16Array(16 * 12 * BLOOM_TAIL_BANDS * 3), fullWidth: 4000, fullHeight: 3000 };
    const s = shape({ kind: 'rect', rx: 0.2, ry: 0.15 });
    const ink = packCensor([{ ...newCensorLayer('bar'), shapes: [s] }], 4000, 3000, () => null, halo, IDENTITY, 1, 1)!;
    expect(scatter.tail(pack([s]), halo, tail)).not.toBe(scatter.tail(ink, halo, tail));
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

describe('comic stripes and sticky tape', () => {
  const source: PreviewImage = { width: 4, height: 3, pixels: new Uint16Array(36), fullWidth: 4000, fullHeight: 3000 };
  const pack = (...layers: CensorLayer[]) => packCensor(layers, 4000, 3000, () => null, source, IDENTITY, 1, 1)!;

  it('have a hard edge, with stripes too', () => {
    const l = withCover(newCensorLayer('bar'), { ...newCensorLayer('bar'), shapes: [shape({ kind: 'stripe' })] });
    expect(l.softness).toBe(0);
    const tape = withCensorEffect({ ...newCensorLayer('blur'), shapes: [shape({ kind: 'stripe' })], softness: 80 }, 'tape');
    expect(tape.softness).toBe(0);
    expect(pack({ ...tape, softness: 50 }).edge[0]).toBe(0);
    expect(withCensorEffect(tape, 'wash').softness).toBe(80);
  });

  it('pack their colour, outline and tape', () => {
    const bar = { ...newCensorLayer('bar'), shapes: [shape()], ink: '#808080', outline: 50 };
    const duct = { ...newCensorLayer('tape'), shapes: [shape()], tapeKind: 'duct' as const, outline: 50 };
    const u = pack(bar, duct);
    expect([u.kind[0], u.kind[4], u.kind[6]]).toEqual([11, 12, 2]);
    expect(Array.from(u.ink.slice(0, 3))).toEqual(new Array(3).fill(Math.fround(128 / 255)));
    expect(u.ink[3]).toBeCloseTo(0.5 * CENSOR_OUTLINE_MAX * 4000);
    expect(colourHex(Array.from(u.ink.slice(4, 7)))).toBe(censorInk(duct));
    expect(u.ink[7]).toBe(0);
  });

  it('keep what they use in saved edits', () => {
    const defaults = developParams();
    const bar = { ...newCensorLayer('bar'), shapes: [shape({ kind: 'stripe', bend: 0 })], ink: '#ffd400', outline: 30 };
    const tape = { ...newCensorLayer('tape'), shapes: [shape({ kind: 'rect' })], tapeKind: 'clear' as const };
    const text = encodeEdits({ ...defaults, censor: [bar, tape] }, defaults)!;
    const [a, b] = decodeEdits(text, defaults)!.censor;
    expect([a.effect, a.ink, a.outline, b.effect, b.tapeKind, b.ink]).toEqual(['bar', '#ffd400', 30, 'tape', 'clear', null]);
    expect(censorInk(b)).toBe(censorInk(tape));
    expect(text.match(/tapeKind/g)).toHaveLength(1);
    const [odd] = parseCensor([{ effect: 'bar', ink: 'red', outline: 900, tapeKind: 'rope' }]);
    expect([odd.ink, odd.outline, odd.tapeKind, censorInk(odd)]).toEqual([null, 100, 'masking', '#ffffff']);
  });

  it('lie where they are put on the cropped and turned photo', () => {
    const p = { ...developParams(), rotation: 1, straighten: 3, cropLeft: 0.1, cropTop: 0.2, cropRight: 0.9, cropBottom: 0.7 };
    for (const params of [developParams(), p]) {
      const lens = new LensTransform(LensInfo.none(4000, 3000), params);
      const [w, h] = [lens.outputWidth, lens.outputHeight];
      const covered = (s: CensorShape, x: number, y: number): boolean => {
        const [px, py] = lens.source(x, y);
        const a = (s.angle * Math.PI) / 180;
        const [dx, dy] = [px - s.cx * 4000, py - s.cy * 3000];
        return Math.abs(Math.cos(a) * dx + Math.sin(a) * dy) <= s.rx * 4000 + 1 && Math.abs(Math.cos(a) * dy - Math.sin(a) * dx) <= s.ry * 4000 + 1;
      };
      const [across] = placedStripes('across', lens);
      expect([covered(across, 1, h / 2), covered(across, w - 1, h / 2), covered(across, w / 2, 1)]).toEqual([true, true, false]);
      const [left] = placedStripes('left', lens, 0.02);
      expect([covered(left, 1, 1), covered(left, 70, h - 1), covered(left, 90, h / 2)]).toEqual([true, true, false]);
      const frame = placedStripes('frame', lens);
      expect(frame).toHaveLength(4);
      for (const [x, y] of [[2, 2], [w - 2, 2], [2, h - 2], [w - 2, h - 2], [w / 2, 2], [2, h / 2]]) expect(frame.some((s) => covered(s, x, y))).toBe(true);
      expect(frame.some((s) => covered(s, w / 2, h / 2))).toBe(false);
    }
  });

  it('show the picked colour where AgX can make it, else the nearest it can', () => {
    const shown = (hex: string) => colourHex(reachableInk(parseColour(hex)!));
    // InkColour.swift's test has the same numbers.
    expect(['#ffffff', '#000000', '#808080', '#f0a0c0'].map(shown)).toEqual(['#ffffff', '#000000', '#808080', '#f0a0c0']);
    expect(['#ff0000', '#ffd400', '#1040c0'].map(shown)).toEqual(['#e8484a', '#e6d37b', '#2a46b5']);
  });

  it('the eyedropper picks for them through the matrices', () => {
    const grey = sceneToDisplay([0.18, 0.18, 0.18], IDENTITY, 1, 1, true);
    expect(grey[0]).toBeCloseTo(sceneToDisplay([0.18, 0.18, 0.18], IDENTITY, 1, 1)[0], 3);
    // What the shader makes of #f0a0c0 (linear Rec.2020), back to the colour.
    expect(colourHex(sceneToDisplay([1.4638, 0.2839, 0.6999], IDENTITY, 1, 1, true))).toBe('#f0a0c0');
  });
});
