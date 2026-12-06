/**
 * Auto frame colour for the Pentax / Contax 645 imprint: the complement of the picture's dominant hue, on the whole
 * spectrum, as the LED's linear RGB. Port of export/FrameColorPicker.kt (keep in step).
 */
export type Led = [number, number, number];

const BINS = 36;
const MIN_L = 0.12;
const MAX_L = 0.95;
const MIN_CHROMA = 0.02;
const MIN_SHARE = 0.03;
const MIN_CONFIDENCE = 0.015;
const CENTRE_FLOOR = 0.4;
const LED_L = 0.75;
const LED_L_BLUE = 0.8;
const LED_C = 0.17;

function toLinear(v: number): number {
  const x = Math.min(1, Math.max(0, v));
  return x <= 0.04045 ? x / 12.92 : Math.pow((x + 0.055) / 1.055, 2.4);
}

function oklab(r8: number, g8: number, b8: number): [number, number, number] {
  const r = toLinear(r8), g = toLinear(g8), b = toLinear(b8);
  const l = Math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b);
  const m = Math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b);
  const s = Math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);
  return [
    0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
    1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s,
    0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s,
  ];
}

function fromOklab(l: number, a: number, b: number): [number, number, number] {
  const l_ = l + 0.3963377774 * a + 0.2158037573 * b;
  const m_ = l - 0.1055613458 * a - 0.0638541728 * b;
  const s_ = l - 0.0894841775 * a - 1.291485548 * b;
  const l3 = l_ ** 3, m3 = m_ ** 3, s3 = s_ ** 3;
  return [
    4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3,
    -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3,
    -0.0041960863 * l3 - 0.7034186147 * m3 + 1.707614701 * s3,
  ];
}

/** The LED colour for [hueDeg] (Oklch hue): fixed lightness and chroma like the stock LEDs, gamut-clipped, max channel 1. */
export function ledColor(hueDeg: number): Led {
  const l = hueDeg >= 230 && hueDeg <= 290 ? LED_L_BLUE : LED_L;
  const h = (hueDeg * Math.PI) / 180;
  let c = LED_C;
  let lin = fromOklab(l, c * Math.cos(h), c * Math.sin(h));
  for (let tries = 0; Math.min(...lin) < 0 && tries < 40; tries++) {
    c *= 0.93;
    lin = fromOklab(l, c * Math.cos(h), c * Math.sin(h));
  }
  const [r, g, b] = lin.map((v) => Math.max(0, v));
  const m = Math.max(r, g, b, 1e-4);
  return [r / m, g / m, b / m];
}

/**
 * [rgb]: interleaved display-encoded sRGB 0..1, [width] x [height] (a small developed copy of the photo).
 * [match]: the picture's own dominant hue instead of its complement.
 * Returns the LED's linear RGB, or null when the picture has no clear colour (use the chosen one).
 */
export function pickFrameColor(rgb: ArrayLike<number>, width: number, height: number, match = false): Led | null {
  const total = width * height;
  if (total <= 0 || rgb.length < total * 3) return null;
  const hist = new Float64Array(BINS);
  let kept = 0;
  let chromaSum = 0;
  for (let y = 0; y < height; y++) {
    const dy = (y + 0.5) / height - 0.5;
    for (let x = 0; x < width; x++) {
      const i = (y * width + x) * 3;
      const [l, a, b] = oklab(rgb[i], rgb[i + 1], rgb[i + 2]);
      const c = Math.hypot(a, b);
      if (l < MIN_L || l > MAX_L || c < MIN_CHROMA) continue;
      const dx = (x + 0.5) / width - 0.5;
      const r = Math.min(1, Math.hypot(dx, dy) * 1.4142135);
      const cw = Math.cos((r * Math.PI) / 2) ** 2;
      const centre = CENTRE_FLOOR + (1 - CENTRE_FLOOR) * cw;
      let hue = (Math.atan2(b, a) * 180) / Math.PI;
      if (hue < 0) hue += 360;
      hist[Math.min(BINS - 1, Math.floor(hue / (360 / BINS)))] += c * c * centre;
      kept++;
      chromaSum += c;
    }
  }
  if (kept < total * MIN_SHARE) return null;
  const smooth = Array.from(hist, (_, i) => hist[(i + BINS - 1) % BINS] + 2 * hist[i] + hist[(i + 1) % BINS]);
  let peak = 0;
  for (let b = 1; b < BINS; b++) if (smooth[b] > smooth[peak]) peak = b;
  const all = hist.reduce((s, v) => s + v, 0);
  if (all <= 0) return null;
  let near = 0;
  for (let d = -4; d <= 4; d++) near += hist[(peak + d + BINS) % BINS];
  if ((near / all) * (chromaSum / kept) < MIN_CONFIDENCE) return null;
  const prev = smooth[(peak + BINS - 1) % BINS];
  const next = smooth[(peak + 1) % BINS];
  const denom = prev + smooth[peak] + next;
  const offset = denom > 0 ? (next - prev) / denom : 0;
  const peakHue = (peak + 0.5 + offset) * (360 / BINS);
  return ledColor((peakHue + (match ? 0 : 180)) % 360);
}
