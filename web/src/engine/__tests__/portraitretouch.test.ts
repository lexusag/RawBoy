import { describe, expect, it } from 'vitest';
import { developParams } from '../develop/DevelopParams';
import type { PreviewImage } from '../gl/PreviewImage';
import {
  ZERO_RETOUCH_WEIGHTS,
  analyzePortrait,
  buildRetouchMap,
  composeRetouchMap,
  fromLab,
  gauss,
  minFilter,
  skinFixForParams,
  skinFixOf,
  toLab,
} from '../retouch/PortraitRetouch';
import type { SkinMask } from '../retouch/SkinMask';
import { floatToHalf } from '../util/half';

const W = 400;
const H = 400;
const FACE = 300; // face width in pixels: landmarks spread over it

/** Even skin-coloured image (linear Rec.2020) with [spots]: (x, y, radius, brightness factor, its red channel's if other). */
function image(spots: [number, number, number, number, number?][]): PreviewImage {
  const pixels = new Uint16Array(W * H * 3);
  for (let y = 0; y < H; y++) {
    for (let x = 0; x < W; x++) {
      let f = 1;
      let red = 1;
      for (const [sx, sy, r, k, kr = k] of spots) if ((x - sx) ** 2 + (y - sy) ** 2 <= r * r) [f, red] = [k, kr];
      const i = (y * W + x) * 3;
      pixels[i] = floatToHalf(0.3 * red);
      pixels[i + 1] = floatToHalf(0.2 * f);
      pixels[i + 2] = floatToHalf(0.15 * f);
    }
  }
  return { width: W, height: H, pixels, fullWidth: W, fullHeight: H };
}

/** Skin everywhere, one face whose 478 landmarks spread over FACE pixels (only their extent matters here). */
function skin(): SkinMask {
  const face = new Float32Array(478 * 2);
  for (let i = 0; i < 478; i++) {
    face[i * 2] = (50 + (FACE * i) / 477) / W;
    face[i * 2 + 1] = 0.05; // regions (under-eyes, lines) up at the top edge, away from the spots
  }
  const data = new Float32Array(100 * 100).fill(1);
  return { width: 100, height: 100, data, sigmaPx: 4, hasSkin: true, faceDiameterPx: FACE, face: data, faces: [face] };
}

const gainAt = (m: { width: number; data: Float32Array }, x: number, y: number, ch = 2) => m.data[(y * m.width + x) * 4 + ch];

describe('PortraitRetouch', () => {
  const PIMPLE: [number, number, number, number, number] = [200, 250, 2, 0.78, 0.97]; // a little darker, and red

  it('heals a pimple by half at 40 and leaves even skin alone', () => {
    const map = buildRetouchMap(image([PIMPLE]), skin(), 40)!;
    expect(map.width).toBe(W);
    const gone = Math.log2(1 / 0.78); // what green lacks
    expect(gainAt(map, 200, 250)).toBeGreaterThan(0.3 * gone);
    expect(gainAt(map, 200, 250)).toBeLessThan(0.7 * gone);
    expect(Math.abs(gainAt(map, 100, 300))).toBeLessThan(0.01);
    expect(map.data[(300 * W + 100) * 4]).toBeCloseTo(1, 3); // the skin mask rides along in r
  });

  it('heals a pimple completely with Blemishes at 100', () => {
    const map = buildRetouchMap(image([PIMPLE]), skin(), { ...ZERO_RETOUCH_WEIGHTS, blemishes: 100 })!;
    const green = 0.2 * 0.78 * 2 ** gainAt(map, 200, 250);
    const red = 0.3 * 0.97 * 2 ** gainAt(map, 200, 250, 1);
    expect(green / 0.2).toBeGreaterThan(0.93);
    expect(green / 0.2).toBeLessThan(1.05);
    expect(red / 0.3).toBeGreaterThan(0.93);
    expect(red / 0.3).toBeLessThan(1.05);
  });

  it('keeps moles: very dark ones, and dark brown ones', () => {
    for (const [r, k] of [[3, 0.2], [3, 0.6], [2, 0.6]]) {
      const map = buildRetouchMap(image([[200, 250, r, k]]), skin(), { ...ZERO_RETOUCH_WEIGHTS, blemishes: 100 })!;
      expect(gainAt(map, 200, 250), `radius ${r}, ${k}`).toBeLessThan(0.1);
    }
  });

  it('heals more at higher strength', () => {
    const img = image([PIMPLE]);
    expect(gainAt(buildRetouchMap(img, skin(), 80)!, 200, 250)).toBeGreaterThan(gainAt(buildRetouchMap(img, skin(), 20)!, 200, 250));
  });

  it('reduces a red cheek blotch with the independent Redness slider without altering neutral skin', () => {
    const pixels = new Uint16Array(W * H * 3);
    for (let y = 0; y < H; y++) {
      for (let x = 0; x < W; x++) {
        const d2 = (x - 200) ** 2 + (y - 250) ** 2;
        const blotch = Math.exp(-d2 / (2 * 14 * 14));
        const i = (y * W + x) * 3;
        pixels[i] = floatToHalf(0.3 + 0.08 * blotch);
        pixels[i + 1] = floatToHalf(0.2 - 0.03 * blotch);
        pixels[i + 2] = floatToHalf(0.15 - 0.02 * blotch);
      }
    }
    const img: PreviewImage = { width: W, height: H, pixels, fullWidth: W, fullHeight: H };
    const basis = analyzePortrait(img, skin())!;
    const redOnly = composeRetouchMap(basis, { ...ZERO_RETOUCH_WEIGHTS, redness: 80 });
    const zeroMap = composeRetouchMap(basis, ZERO_RETOUCH_WEIGHTS);
    // Red channel gain at blotch center must be negative (less red) relative to green gain, while neutral skin stays 0.
    const rGain = gainAt(redOnly, 200, 250, 1);
    const gGain = gainAt(redOnly, 200, 250, 2);
    expect(rGain).toBeLessThan(gGain - 0.04);
    expect(Math.abs(gainAt(redOnly, 80, 300, 1))).toBeLessThan(0.01);
    expect(gainAt(zeroMap, 200, 250, 1)).toBe(0);
  });

  it('knocks down oily specular shine while restoring surrounding skin chroma', () => {
    const pixels = new Uint16Array(W * H * 3);
    for (let y = 0; y < H; y++) {
      for (let x = 0; x < W; x++) {
        const d2 = (x - 200) ** 2 + (y - 240) ** 2;
        const glare = Math.exp(-d2 / (2 * 9 * 9));
        const i = (y * W + x) * 3;
        // Neutral white specular glare added on top of warm skin -> brighter and desaturated
        pixels[i] = floatToHalf(0.3 + 0.25 * glare);
        pixels[i + 1] = floatToHalf(0.2 + 0.25 * glare);
        pixels[i + 2] = floatToHalf(0.15 + 0.25 * glare);
      }
    }
    const img: PreviewImage = { width: W, height: H, pixels, fullWidth: W, fullHeight: H };
    const map = buildRetouchMap(img, skin(), { ...ZERO_RETOUCH_WEIGHTS, shine: 80 })!;
    // All channels pulled down, with blue pulled down more than red so skin warmth returns
    expect(gainAt(map, 200, 240, 2)).toBeLessThan(-0.15);
    expect(gainAt(map, 200, 240, 3)).toBeLessThan(gainAt(map, 200, 240, 1));
    expect(Math.abs(gainAt(map, 90, 240, 2))).toBeLessThan(0.01);
  });

  it('follows head roll for under-eye dark-circle lifting (90° tilted face)', () => {
    // Construct a 90° clockwise-tilted face: eyes stacked vertically along Y (right eye at y=140, left at y=260),
    // chin to the LEFT of the eyes (x=100 vs eyes x=220 -> face "down" vector points along -X!).
    const face = new Float32Array(478 * 2);
    for (let i = 0; i < 478; i++) {
      face[i * 2] = 200 / W;
      face[i * 2 + 1] = 200 / H;
    }
    const setPt = (idx: number, x: number, y: number) => {
      face[idx * 2] = x / W;
      face[idx * 2 + 1] = y / H;
    };
    const rLid = [33, 7, 163, 144, 145, 153, 154, 155, 133];
    const lLid = [263, 249, 390, 373, 374, 380, 381, 382, 362];
    rLid.forEach((id, k) => setPt(id, 220, 135 + k * 4));
    lLid.forEach((id, k) => setPt(id, 220, 265 - k * 4));
    setPt(9, 245, 200); // glabella (forehead side, +X)
    setPt(152, 100, 200); // chin (-X)
    setPt(234, 200, 80); // cheeks spanning 240 px vertically
    setPt(454, 200, 320);

    // Put dark under-eye shading along the true face-down (-X) side of the right lower lid at (200, 151)
    const pixels = new Uint16Array(W * H * 3);
    for (let y = 0; y < H; y++) {
      for (let x = 0; x < W; x++) {
        const dark = Math.exp(-(((x - 200) / 10) ** 2 + ((y - 151) / 14) ** 2));
        const f = 1 - 0.35 * dark;
        const i = (y * W + x) * 3;
        pixels[i] = floatToHalf(0.3 * f);
        pixels[i + 1] = floatToHalf(0.2 * f);
        pixels[i + 2] = floatToHalf(0.15 * f);
      }
    }
    const img: PreviewImage = { width: W, height: H, pixels, fullWidth: W, fullHeight: H };
    const data = new Float32Array(100 * 100).fill(1);
    const tiltedSkin: SkinMask = { width: 100, height: 100, data, sigmaPx: 4, hasSkin: true, faceDiameterPx: 240, face: data, faces: [face] };
    const map = buildRetouchMap(img, tiltedSkin, { ...ZERO_RETOUCH_WEIGHTS, underEye: 80 })!;
    expect(gainAt(map, 200, 151, 2)).toBeGreaterThan(0.08);
  });

  it('is off without strength or skin and supports modular skinFixForParams', () => {
    expect(buildRetouchMap(image([]), skin(), 0)).toBeNull();
    expect(buildRetouchMap(image([]), { ...skin(), hasSkin: false }, 40)).toBeNull();
    expect(skinFixOf(0, null)).toBe(0);
    expect(skinFixOf(60, { width: 1, height: 1, data: new Float32Array(4), strength: 40 })).toBeCloseTo(1.5);
    const modMap = { width: 1, height: 1, data: new Float32Array(4), strength: 100 };
    expect(skinFixForParams(developParams(), modMap)).toBe(0);
    expect(skinFixForParams(developParams({ retouchRedness: 45 }), modMap)).toBe(1);
    // Master slider only, map made at a stronger mask layer's strength: the global slider scales it, as before.
    const layerMap = { width: 1, height: 1, data: new Float32Array(4), strength: 80 };
    expect(skinFixForParams(developParams({ portraitRetouch: 40 }), layerMap)).toBeCloseTo(0.5);
    expect(skinFixForParams(developParams({ portraitRetouch: 40 }), { ...layerMap, strength: 40 })).toBe(1);
  });

  it('has helpers that agree with their definitions', () => {
    const [r, g, b] = fromLab(...toLab(0.3, 0.2, 0.15));
    expect([r, g, b].map((v) => +v.toFixed(4))).toEqual([0.3, 0.2, 0.15]);
    const impulse = new Float32Array(61 * 61);
    impulse[30 * 61 + 30] = 1;
    for (const s of [1.5, 6]) {
      const g2 = gauss(impulse, 61, 61, s);
      expect(g2.reduce((a, v) => a + v, 0)).toBeCloseTo(1, 4);
      // Variance along x matches sigma² within the box approximation.
      let v = 0;
      for (let y = 0; y < 61; y++) for (let x = 0; x < 61; x++) v += g2[y * 61 + x] * (x - 30) ** 2;
      expect(Math.sqrt(v)).toBeCloseTo(s, 0);
    }
    const bin = new Float32Array(9 * 9).fill(1);
    bin[4 * 9 + 4] = 0;
    const er = minFilter(bin, 9, 9, 1);
    expect(er[3 * 9 + 3]).toBe(0);
    expect(er[2 * 9 + 2]).toBe(1);
  });
});
