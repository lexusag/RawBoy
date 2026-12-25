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
    if (x === 60 && y === 80) { r *= 0.97; g *= 0.75; b *= 0.78; } // a pimple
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
  { name: 'blemishes', weights: [60, 0, 0, 0, 0, 0], abs: [2.990961, 3.559837, 3.894502],
    pts: [0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.060218, 0.231155, 0.193391, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, -0.072172, -0.068029, -0.061073, 0.000000, 0.000000, 0.000000] },
  { name: 'skinEven', weights: [0, 60, 0, 0, 0, 0], abs: [147.107856, 147.098926, 147.084642],
    pts: [0.036333, 0.036331, 0.036327, 0.022926, 0.022924, 0.022922, 0.001284, 0.001284, 0.001283, 0.081809, 0.081803, 0.081796, -0.007359, -0.007358, -0.007358, 0.149766, 0.149758, 0.149744, -0.061653, -0.061649, -0.061644, -0.044541, -0.044538, -0.044534] },
  { name: 'redness', weights: [0, 0, 60, 0, 0, 0], abs: [24.016877, 13.424599, 28.979867],
    pts: [-0.000866, 0.002082, -0.021346, -0.009750, 0.007912, 0.004784, -0.002688, 0.001031, 0.005778, -0.001907, 0.000394, 0.015007, 0.000760, -0.000347, -0.001284, -0.003925, 0.004476, -0.028248, -0.003858, 0.001393, 0.009615, 0.002004, -0.000982, -0.000777] },
  { name: 'underEye', weights: [0, 0, 0, 60, 0, 0], abs: [44.416818, 47.009441, 44.903624],
    pts: [0.310611, 0.340408, 0.271886, -0.045777, 0.065809, 0.016531, -0.012708, -0.012975, -0.012222, 0.021724, 0.029569, 0.029415, 0.000536, -0.001589, -0.001393, 0.239834, 0.262816, 0.239779, -0.008762, -0.009038, -0.008688, -0.008544, -0.008943, -0.008841] },
  { name: 'lines', weights: [0, 0, 0, 0, 60, 0], abs: [8.175873, 8.175390, 8.174637],
    pts: [0.044876, 0.044873, 0.044869, 0.009005, 0.009004, 0.009004, 0.000000, 0.000000, 0.000000, 0.116588, 0.116581, 0.116570, 0.000000, 0.000000, 0.000000, 0.086966, 0.086961, 0.086953, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000] },
  { name: 'shine', weights: [0, 0, 0, 0, 0, 60], abs: [9.809795, 9.781208, 9.507895],
    pts: [0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, -0.096709, -0.094648, -0.089727, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, -0.100930, -0.098509, -0.092848, -0.136362, -0.137990, -0.136260] },
  { name: 'all', weights: [80, 50, 40, 70, 30, 90], abs: [185.342134, 204.348377, 212.501741],
    pts: [0.414984, 0.450680, 0.358348, -0.036094, 0.104678, 0.046051, -0.160712, -0.155322, -0.143656, 0.133286, 0.364095, 0.318029, -0.004997, -0.008219, -0.008614, 0.446481, 0.477018, 0.431799, -0.366029, -0.349867, -0.319473, -0.250214, -0.255336, -0.252405] },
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
