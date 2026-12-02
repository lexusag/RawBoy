import { describe, expect, it } from 'vitest';
import { analyzePortrait, composeRetouchMap } from '../retouch/PortraitRetouch';

/**
 * Pins Portrait retouch's output on a small synthetic portrait (no randomness, no trigonometry, so every port builds the
 * same input bit for bit). Android's PortraitRetouchParityTest.kt holds the same input and these numbers: a change to
 * the web's maths that moves them needs the same change in PortraitRetouch.kt/.swift and the numbers updated in both.
 */
function half(f: number): number {
  const b = new DataView(new ArrayBuffer(4));
  b.setFloat32(0, f);
  const bits = b.getUint32(0);
  const sign = (bits >>> 16) & 0x8000;
  const exp = ((bits >>> 23) & 0xff) - 127 + 15;
  const mant = (bits & 0x007fffff) >>> 13;
  if (exp <= 0) return sign;
  if (exp >= 31) return sign | 0x7c00;
  return sign | (exp << 10) | mant;
}

export function parityInput() {
  const w = 160, h = 200;
  const px = new Uint16Array(w * h * 3);
  const mask = new Float32Array(w * h);
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
    const n = ((Math.imul(x, 73856093) ^ Math.imul(y, 19349663)) & 1023) / 1023 * 0.02;
    let r = 0.30 + n, g = 0.20 + n, b = 0.15 + n;
    const d2 = (x - 70) * (x - 70) + (y - 90) * (y - 90);
    if (d2 <= 9) { r *= 0.6; g *= 0.55; b *= 0.6; }
    const d3 = (x - 95) * (x - 95) + (y - 120) * (y - 120);
    if (d3 <= 64) { r *= 1.25; g *= 0.85; }
    const d4 = (x - 80) * (x - 80) + (y - 60) * (y - 60);
    if (d4 <= 25) { r *= 2.2; g *= 2.4; b *= 2.5; }
    const o = (y * w + x) * 3;
    px[o] = half(r); px[o + 1] = half(g); px[o + 2] = half(b);
    const dx = x - 80, dy = y - 100;
    mask[y * w + x] = dx * dx * 6400 + dy * dy * 3136 <= 3136 * 6400 ? 1 : 0;
  }
  const mesh = new Float32Array(478 * 2);
  for (let i = 0; i < 478; i++) {
    mesh[i * 2] = 0.25 + (0.5 * ((i * 37) % 100)) / 100;
    mesh[i * 2 + 1] = 0.2 + (0.6 * ((i * 61) % 100)) / 100;
  }
  const preview = { width: w, height: h, pixels: px, fullWidth: w * 2, fullHeight: h * 2 };
  const skin = { width: w, height: h, data: mask, sigmaPx: 12, hasSkin: true, faceDiameterPx: 192, face: mask, faces: [mesh] };
  return { preview, skin };
}

/** Sample points (preview pixels) whose log2 R, G, B gains are compared. */
export const PARITY_POINTS = [[70, 90], [95, 120], [80, 60], [60, 80], [100, 140], [70, 93], [84, 62], [77, 58]];

/** Each case: slider weights (blemishes, skin even, redness, under-eyes, lines, shine), summed |gain| per channel, gains at the points. */
export const PARITY_CASES: { name: string; weights: number[]; abs: number[]; pts: number[] }[] = [
  { name: 'blemishes', weights: [60, 0, 0, 0, 0, 0], abs: [3.972889, 3.637195, 2.529062],
    pts: [0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.226948, 0.234985, 0.185975, -0.001415, -0.001354, -0.001243, 0.000000, 0.000000, 0.000000] },
  { name: 'skinEven', weights: [0, 60, 0, 0, 0, 0], abs: [35.204742, 35.202658, 35.199395],
    pts: [0.000754, 0.000754, 0.000754, 0.004251, 0.004250, 0.004251, -0.001444, -0.001444, -0.001444, 0.002989, 0.002989, 0.002988, -0.001495, -0.001495, -0.001496, 0.019654, 0.019653, 0.019651, -0.044615, -0.044612, -0.044608, -0.020995, -0.020994, -0.020992] },
  { name: 'redness', weights: [0, 0, 60, 0, 0, 0], abs: [38.039216, 23.893583, 27.822006],
    pts: [-0.005162, 0.007237, -0.056689, -0.064210, 0.052590, 0.001403, -0.004208, 0.001303, 0.013523, -0.000874, 0.000385, 0.001831, 0.000968, -0.000481, -0.001051, -0.004744, 0.004682, -0.023874, -0.002873, 0.000849, 0.009923, -0.000116, -0.000472, 0.007543] },
  { name: 'underEye', weights: [0, 0, 0, 60, 0, 0], abs: [38.245264, 39.520479, 36.816667],
    pts: [0.374264, 0.374601, 0.325440, -0.016217, 0.024653, 0.005374, -0.000227, 0.000121, -0.000005, 0.000801, 0.000930, 0.000881, 0.000113, -0.000010, -0.000806, 0.163512, 0.165244, 0.143160, -0.000156, 0.000083, -0.000003, 0.000000, 0.000000, 0.000000] },
  { name: 'lines', weights: [0, 0, 0, 0, 60, 0], abs: [2.412994, 2.412848, 2.412605],
    pts: [0.040939, 0.040937, 0.040933, 0.003234, 0.003233, 0.003233, 0.000000, 0.000000, 0.000000, 0.000844, 0.000844, 0.000843, 0.000000, 0.000000, 0.000000, 0.044868, 0.044865, 0.044861, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000] },
  { name: 'shine', weights: [0, 0, 0, 0, 0, 60], abs: [8.560991, 8.530439, 8.242706],
    pts: [0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, -0.087813, -0.085723, -0.080549, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, -0.097291, -0.094854, -0.089046, -0.129844, -0.131438, -0.129529] },
  { name: 'all', weights: [80, 50, 40, 70, 30, 90], abs: [94.078196, 103.881118, 100.553710],
    pts: [0.454516, 0.462427, 0.367394, -0.056652, 0.068326, 0.012368, -0.136121, -0.128741, -0.112669, 0.003265, 0.004255, 0.005160, -0.000469, -0.001579, -0.002887, 0.529550, 0.547031, 0.445084, -0.187259, -0.180554, -0.165319, -0.212331, -0.215019, -0.206485] },
];

describe('Portrait retouch parity fixture', () => {
  it('composes the pinned gains on the synthetic portrait', () => {
    const { preview, skin } = parityInput();
    const basis = analyzePortrait(preview, skin)!;
    expect(basis.mapW).toBe(160);
    expect(basis.mapH).toBe(200);
    for (const c of PARITY_CASES) {
      const [blemishes, skinEven, redness, underEye, lines, shine] = c.weights;
      const m = composeRetouchMap(basis, { blemishes, skinEven, redness, underEye, lines, shine });
      const abs = [0, 0, 0];
      for (let i = 0; i < m.data.length; i += 4) for (let k = 0; k < 3; k++) abs[k] += Math.abs(m.data[i + 1 + k]);
      abs.forEach((v, k) => expect(v, `${c.name} abs ${k}`).toBeCloseTo(c.abs[k], 4));
      PARITY_POINTS.forEach(([x, y], p) => {
        const i = (y * m.width + x) * 4;
        for (let k = 0; k < 3; k++) expect(m.data[i + 1 + k], `${c.name} (${x}, ${y}) ${k}`).toBeCloseTo(c.pts[p * 3 + k], 5);
      });
    }
  });
});
