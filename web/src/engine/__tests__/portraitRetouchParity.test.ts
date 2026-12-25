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
  { name: 'blemishes', weights: [60, 0, 0, 0, 0, 0], abs: [1.389836, 1.590686, 1.541519],
    pts: [0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.060218, 0.231155, 0.193391, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000] },
  { name: 'skinEven', weights: [0, 60, 0, 0, 0, 0], abs: [136.633321, 136.625081, 136.612012],
    pts: [0.048255, 0.048253, 0.048248, 0.019408, 0.019407, 0.019405, -0.003145, -0.003145, -0.003145, 0.068333, 0.068329, 0.068323, -0.006443, -0.006443, -0.006443, 0.141557, 0.141549, 0.141536, -0.087151, -0.087145, -0.087137, -0.064583, -0.064579, -0.064573] },
  { name: 'redness', weights: [0, 0, 60, 0, 0, 0], abs: [36.458276, 20.628569, 43.161464],
    pts: [-0.001532, 0.003505, -0.035514, -0.019464, 0.015859, 0.007431, -0.004275, 0.001616, 0.009483, -0.002791, 0.000538, 0.022461, 0.001312, -0.000609, -0.002076, -0.006259, 0.006857, -0.041395, -0.006103, 0.002182, 0.015452, 0.002883, -0.001472, -0.000275] },
  { name: 'underEye', weights: [0, 0, 0, 60, 0, 0], abs: [46.044036, 49.458049, 43.245968],
    pts: [0.324525, 0.331818, 0.278693, -0.031499, 0.050675, 0.012204, 0.000651, 0.001673, 0.001305, -0.001411, 0.039316, 0.021401, 0.000203, -0.000019, -0.001449, 0.216409, 0.227553, 0.183138, -0.000819, 0.000437, -0.000015, 0.000000, 0.000000, 0.000000] },
  { name: 'lines', weights: [0, 0, 0, 0, 60, 0], abs: [7.172547, 7.172126, 7.171476],
    pts: [0.043565, 0.043563, 0.043558, 0.009005, 0.009004, 0.009004, 0.000000, 0.000000, 0.000000, 0.117474, 0.117467, 0.117456, 0.000000, 0.000000, 0.000000, 0.084606, 0.084601, 0.084593, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000] },
  { name: 'shine', weights: [0, 0, 0, 0, 0, 60], abs: [8.560991, 8.530440, 8.242706],
    pts: [0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, -0.087813, -0.085723, -0.080549, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, -0.097291, -0.094854, -0.089046, -0.129844, -0.131438, -0.129529] },
  { name: 'all', weights: [80, 50, 40, 70, 30, 90], abs: [168.763314, 194.691608, 202.853843],
    pts: [0.439698, 0.451061, 0.366951, -0.028957, 0.089450, 0.039844, -0.136577, -0.128124, -0.115331, 0.103945, 0.371008, 0.307831, -0.004257, -0.005797, -0.008447, 0.409179, 0.429550, 0.350609, -0.226017, -0.214827, -0.196999, -0.246548, -0.252091, -0.248307] },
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
