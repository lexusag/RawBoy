import { Mat3 } from '../color/Mat3';

/**
 * The colour of Censor's comic stripes and sticky tape as AgX can show it. They are painted into the photo before the
 * develop, and AgX can't make every display colour from light: a picked pure yellow came out as peach. [reachableInk]
 * finds the nearest colour it can make, counting a wrong hue double, and censor.frag then works back from that.
 * AgX's numbers are develop.glsl's: keep them in step. InkColour.swift is the same search.
 */
type Rgb = [number, number, number];

// Rows; develop.glsl's are columns.
export const INSET = [
  [0.856627153315983, 0.0951212405381588, 0.0482516061458583],
  [0.137318972929847, 0.761241990602591, 0.101439036467562],
  [0.11189821299995, 0.0767994186031903, 0.811302368396859],
];
export const OUTSET = [
  [1.1271005818144368, -0.11060664309660323, -0.016493938717834573],
  [-0.1413297634984383, 1.157823702216272, -0.016493938717834257],
  [-0.14132976349843826, -0.11060664309660294, 1.2519364065950405],
];
const REC2020_TO_REC709 = [
  [1.6604910021, -0.5876411388, -0.0728498633],
  [-0.1245504745, 1.1328998971, -0.0083494226],
  [-0.0181507634, -0.100578898, 1.1187296614],
];
const MIN_EV = -12.47393;
const MAX_EV = 4.026069;
// compressGamut's.
const THRESHOLD = [0.8, 0.85, 0.85];
const LIMIT = [1.6, 1.1, 1.15];
const POWER = 1.2;

export const matTimes = (m: number[][], c: readonly number[]): Rgb =>
  [0, 1, 2].map((r) => m[r][0] * c[0] + m[r][1] * c[1] + m[r][2] * c[2]) as Rgb;
const inverted = (m: number[][]): number[][] => {
  const i = Mat3.inverse(m.flat());
  return [i.slice(0, 3), i.slice(3, 6), i.slice(6, 9)];
};
const curve = (x: number): number => {
  const x2 = x * x;
  const x4 = x2 * x2;
  return 15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4 - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232;
};

function uncurve(y: number): number {
  let lo = 0;
  let hi = 1;
  for (let k = 0; k < 24; k++) {
    const m = (lo + hi) / 2;
    if (curve(m) < y) lo = m;
    else hi = m;
  }
  return (lo + hi) / 2;
}
/** The scene light (log2) that develops to linear Rec.709 [lin], where that takes none below zero. */
function lightOf(lin: Rgb): Rgb {
  const d = matTimes(inverted(REC2020_TO_REC709), lin).map((v) => Math.max(v, 0) ** (1 / 2.2));
  const x = matTimes(inverted(OUTSET), d).map((v) => 2 ** (uncurve(v) * (MAX_EV - MIN_EV) + MIN_EV));
  return matTimes(inverted(INSET), x).map((v) => Math.log2(Math.max(v, 1e-3))) as Rgb;
}

/** The linear Rec.709 colour that scene light 2^[ev] (Rec.2020) develops to at the defaults. */
function developed(ev: readonly number[]): Rgb {
  const c = matTimes(INSET, ev.map((e) => 2 ** e));
  const d = matTimes(OUTSET, c.map((v) => curve(Math.min(1, Math.max(0, (Math.log2(Math.max(v, 1e-10)) - MIN_EV) / (MAX_EV - MIN_EV))))));
  const lin = matTimes(REC2020_TO_REC709, d.map((v) => Math.max(v, 0) ** 2.2));
  const top = Math.max(...lin);
  if (top <= 0) return [0, 0, 0];
  return lin.map((v, i) => {
    let away = (top - v) / top;
    if (away > THRESHOLD[i]) {
      const room = LIMIT[i] - THRESHOLD[i];
      const scale = room / (((1 - THRESHOLD[i]) / room) ** -POWER - 1) ** (1 / POWER);
      const n = (away - THRESHOLD[i]) / scale;
      away = THRESHOLD[i] + (scale * n) / (1 + n ** POWER) ** (1 / POWER);
    }
    return Math.min(1, Math.max(0, top - away * top));
  }) as Rgb;
}

/** Oklab: equal distances look about equally far apart. */
function oklab([r, g, b]: Rgb): Rgb {
  const l = Math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b);
  const m = Math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b);
  const s = Math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);
  return [
    0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
    1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s,
    0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s,
  ];
}
const linear = (v: number): number => (v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4);
const encoded = (v: number): number => (v <= 0.0031308 ? 12.92 * v : 1.055 * v ** (1 / 2.4) - 0.055);

/** Colours nearer than this (Oklab) are the same to the eye. */
const SAME = 0.005;
let last: { key: string; out: Rgb } | null = null;

/** The display colour (sRGB, 0..1) nearest to [srgb] that the develop can make of light. */
export function reachableInk(srgb: readonly [number, number, number]): Rgb {
  const key = srgb.join();
  if (last?.key === key) return last.out;
  const want = oklab(srgb.map(linear) as Rgb);
  const chroma = Math.hypot(want[1], want[2]);
  const hue = chroma > 1e-4 ? [want[1] / chroma, want[2] / chroma] : [1, 0];
  const miss = (ev: readonly number[]): number => {
    const lab = oklab(developed(ev));
    const a = lab[1] - want[1];
    const b = lab[2] - want[2];
    const across = lab[1] * hue[1] - lab[2] * hue[0];
    return (lab[0] - want[0]) ** 2 + (a * hue[0] + b * hue[1]) ** 2 + 4 * across * across;
  };
  // Exact where AgX can make the colour; else a pattern search from there, in 27 directions.
  let at: number[] = lightOf(srgb.map(linear) as Rgb);
  let best = miss(at);
  for (let step = best < SAME * SAME ? 0 : 2; step > 0.005; step /= 2) {
    for (let moved = true; moved; ) {
      moved = false;
      for (let k = 0; k < 27; k++) {
        const next = [at[0] + ((k % 3) - 1) * step, at[1] + ((Math.floor(k / 3) % 3) - 1) * step, at[2] + (Math.floor(k / 9) - 1) * step];
        const m = miss(next);
        if (m < best - 1e-9) {
          best = m;
          at = next;
          moved = true;
        }
      }
    }
  }
  const out = (best < SAME * SAME ? [...srgb] : developed(at).map(encoded)) as Rgb;
  last = { key, out };
  return out;
}
