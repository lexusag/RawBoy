import type { DevelopParams } from '../develop/DevelopParams';
import type { PreviewImage } from '../gl/PreviewImage';
import { halfToFloat } from '../util/half';
import type { SkinMask } from './SkinMask';

/**
 * Independent Portrait Retouch controls (each 0..100).
 * Composed in real time (< 5 ms) from a single cached per-photo [PortraitBasis], with zero threshold snapping
 * and zero extra GPU texture units (packed into unit 6 RGBA16F uSkinMask: R = skin mask, GBA = log2 RGB gains).
 */
export interface PortraitWeights {
  /** Small dark/red/light skin blemishes (preserves micro-pores, sharp moles, and tattoo ink). */
  blemishes: number;
  /** Mid-scale luminance evening (Dodge & Burn), preserving pores and macro 3D facial form. */
  skinEven: number;
  /** Dedicated CIE Lab a* / b* chromatic evening: clears redness, magenta cheeks, and blotchy colour. */
  redness: number;
  /** Dark-circle softening + subtle cool-tint neutralization below the lower eyelids (head-roll aware). */
  underEye: number;
  /** Softening of anatomical lines (glabella, forehead, nasolabial, crow's feet, marionette; head-roll aware). */
  lines: number;
  /** Oily specular hot-spot reduction on forehead/nose/cheeks with surrounding skin chroma restoration. */
  shine: number;
}

export const ZERO_RETOUCH_WEIGHTS: Readonly<PortraitWeights> = Object.freeze({
  blemishes: 0,
  skinEven: 0,
  redness: 0,
  underEye: 0,
  lines: 0,
  shine: 0,
});

/** Each slider's share of the one Retouch slider (Auto, masks). At 40 they add up to what Reblum's Natural 40 takes off. */
const MASTER = { blemishes: 1.25, skinEven: 0.9, redness: 1.1, underEye: 0.3, lines: 0.6 };

export function retouchWeightsFromMaster(strength: number): PortraitWeights {
  const s = Math.min(100, Math.max(0, strength));
  return {
    blemishes: Math.min(100, s * MASTER.blemishes),
    skinEven: s * MASTER.skinEven,
    redness: s * MASTER.redness,
    underEye: s * MASTER.underEye,
    lines: s * MASTER.lines,
    shine: 0,
  };
}

/** Effective modular weights from [p] (combines legacy/Auto master `portraitRetouch` with independent Pro sliders). */
export function retouchWeightsOf(p: DevelopParams): PortraitWeights {
  const m = Math.min(100, Math.max(0, p.portraitRetouch ?? 0));
  const c = (v: number) => Math.min(100, Math.max(0, v));
  return {
    blemishes: c(m * MASTER.blemishes + (p.retouchBlemishes ?? 0)),
    skinEven: c(m * MASTER.skinEven + (p.retouchSkinEven ?? 0)),
    redness: c(m * MASTER.redness + (p.retouchRedness ?? 0)),
    underEye: c(m * MASTER.underEye + (p.retouchUnderEye ?? 0)),
    lines: c(m * MASTER.lines + (p.retouchLines ?? 0)),
    shine: c(p.retouchShine ?? 0),
  };
}

export function anyRetouchWeight(w: PortraitWeights): boolean {
  return w.blemishes > 0 || w.skinEven > 0 || w.redness > 0 || w.underEye > 0 || w.lines > 0 || w.shine > 0;
}

export function retouchWeightsKey(w: PortraitWeights): string {
  return `${Math.round(w.blemishes)},${Math.round(w.skinEven)},${Math.round(w.redness)},${Math.round(w.underEye)},${Math.round(w.lines)},${Math.round(w.shine)}`;
}

/**
 * Packed GPU retouch map uploaded into unit 6 (RGBA16F uSkinMask).
 * r = skin mask, g/b/a = log2 linear Rec.2020 R/G/B gains.
 */
export interface RetouchMap {
  width: number;
  height: number;
  data: Float32Array;
  /** Effective reference strength (100 for composed modular maps; >0 for legacy skinFixOf scaling). */
  strength: number;
}

/**
 * Cached per-photo multi-band portrait analysis. Built once per photo (off the main thread), then linearly
 * composed via [composeRetouchMap] in < 5 ms whenever any Portrait slider moves.
 */
export interface PortraitBasis {
  mapW: number;
  mapH: number;
  x0: number;
  y0: number;
  w: number;
  h: number;
  /** Full-map resized skin probability (mapW * mapH). */
  fullMask: Float32Array;
  /** Exposure normalization scale k used for Lab conversion. */
  k: number;
  /** Scene linear Rec.2020 RGB inside box (w * h * 3). */
  scene: Float32Array;
  /** Exposure-normalized linear sRGB inside box (w * h * 3). */
  lin: Float32Array;
  /** Skin interior core * mole/ink protection weight inside box (w * h). */
  coreKeep: Float32Array;
  // Orthogonal full-strength (100) deltas in (log2 L, Lab a*, Lab b*) inside the skin bounding box:
  /** Where the spots are (0..1, soft edge) and how clearly each stands out (0 faint .. 1 obvious). */
  spotMask: Float32Array;
  spotRank: Float32Array;
  spotL: Float32Array;
  spotA: Float32Array;
  spotB: Float32Array;
  evenL: Float32Array;
  redA: Float32Array;
  redB: Float32Array;
  underEyeL: Float32Array;
  underEyeA: Float32Array;
  underEyeB: Float32Array;
  linesL: Float32Array;
  shineL: Float32Array;
  shineA: Float32Array;
  shineB: Float32Array;
}

/** Detail bands: band k lies between Gaussians of these sigmas (fractions of the face width). */
const BANDS = [0.0025, 0.0055, 0.012, 0.024, 0.048, 0.09];
/**
 * What Skin even takes of each band at 100 (half on body skin): mostly 0.25-1.2% of the face, hardly any of its shape. What
 * is finer than the first band (pores, fine hair, grain) always stays.
 */
const EVEN_GAIN = [0.8, 0.8, 0.4, 0.14, 0.03];
/** The same for Redness, in colour bands between Gaussians of these sigmas (fractions of the face width). */
const COLOUR_BANDS = [0.0025, 0.006, 0.028, 0.06];
const COLOUR_GAIN = [1, 0.4, 0.15];
/** What Under-eyes takes of the dark side of the two finest bands at 100: creases. */
const CREASE_GAIN = [0.35, 0.5];
/** How far Under-eyes brings hollows, bulges and colour to the cheek's at 100, and how wide it looks for the cheek (face widths). */
const BAG_HOLLOW = 0.7;
const BAG_BULGE = 0.35;
const BAG_COLOUR = 0.7;
const BAG_REACH = 0.06;
/** Spot sizes Blemishes looks for (inner and outer Gaussian, fractions of the face width). */
const SPOT_SCALES = [[0.0022, 0.0085], [0.0045, 0.018]];
/** A spot stands out by this many local spreads; at SPOT_OBVIOUS it is healed first. */
const SPOT_MIN = 2.6;
const SPOT_OBVIOUS = 5;
/** Larger spots (side of a square, of the face width) and ones longer than this times their width are left alone. */
const SPOT_MAX_SIZE = 0.02;
const SPOT_MAX_LENGTH = 3;
/** Higher work resolution (1000 px per face vs old 600 px) keeps spots & fine details crisp at 100%. */
const MAX_FACE_PX = 1000;

// MediaPipe 478-point face mesh indices.
const RIGHT_LOWER_LID = [33, 7, 163, 144, 145, 153, 154, 155, 133];
const LEFT_LOWER_LID = [263, 249, 390, 373, 374, 380, 381, 382, 362];

/** Where [PortraitBasis.coreKeep] is no more than this nothing is retouched, so nothing is worked out. */
const KEEP_MIN = 1e-4;

const smoothstep = (a: number, b: number, x: number) => {
  const t = Math.min(1, Math.max(0, (x - a) / (b - a)));
  return t * t * (3 - 2 * t);
};

/**
 * Stage 1: Computes the cached orthogonal [PortraitBasis] for [preview] + [skin].
 * Expensive multi-scale blurs run ONCE here; slider drags only call [composeRetouchMap].
 */
export function analyzePortrait(preview: PreviewImage, skin: SkinMask): PortraitBasis | null {
  if (!skin.hasSkin) return null;
  const faces = skin.faces ?? [];
  let fwPreview = 0;
  for (const f of faces) {
    fwPreview = Math.max(fwPreview, faceExtentPx(f, preview.width, preview.height));
  }
  if (fwPreview <= 0) fwPreview = (skin.faceDiameterPx * preview.width) / preview.fullWidth;
  if (!(fwPreview > 8)) return null;

  const step = Math.max(1, Math.ceil(fwPreview / MAX_FACE_PX));
  const fw = fwPreview / step;
  const fullW = Math.floor(preview.width / step);
  const fullH = Math.floor(preview.height / step);
  const box = skinBox(skin, fullW, fullH, 0.3 * fw);
  if (!box) return null;
  const [x0, y0, w, h] = box;
  const n = w * h;

  const scene = new Float32Array(n * 3);
  downscale(preview, step, x0, y0, w, h, scene);
  const mask = resizeRegion(skin.data, skin.width, skin.height, fullW, fullH, x0, y0, w, h);

  let logSum = 0;
  let wSum = 0;
  for (let i = 0; i < n; i++) {
    const y = 0.2627 * scene[i * 3] + 0.678 * scene[i * 3 + 1] + 0.0593 * scene[i * 3 + 2];
    const m = mask[i] > 0.5 ? 1 : 0;
    logSum += m * Math.log(Math.max(y, 1e-6));
    wSum += m;
  }
  if (wSum < 16) return null;

  const k = 0.35 / Math.exp(logSum / wSum);
  const lin = new Float32Array(n * 3);
  const L = new Float32Array(n);
  const A = new Float32Array(n);
  const B = new Float32Array(n);
  for (let i = 0; i < n; i++) {
    const r = scene[i * 3] * k;
    const g = scene[i * 3 + 1] * k;
    const b = scene[i * 3 + 2] * k;
    const lr = Math.max(0, 1.6605 * r - 0.5876 * g - 0.0728 * b);
    const lg = Math.max(0, -0.1246 * r + 1.1329 * g - 0.0083 * b);
    const lb = Math.max(0, -0.0182 * r - 0.1006 * g + 1.1187 * b);
    lin[i * 3] = lr;
    lin[i * 3 + 1] = lg;
    lin[i * 3 + 2] = lb;
    L[i] = Math.log2(0.2126 * lr + 0.7152 * lg + 0.0722 * lb + 1e-3);
    const lab = toLab(lr, lg, lb);
    A[i] = lab[1];
    B[i] = lab[2];
  }

  const S = new Float32Array(n);
  for (let i = 0; i < n; i++) S[i] = smoothstep(0.35, 0.75, mask[i]);
  const Sm = S.map((v) => Math.max(v, 1e-3));
  const blur = new Blur(w, h, Sm);

  const bl = BANDS.map((b) => blur.masked(L, b * fw));
  const d = bl.slice(0, -1).map((v, j) => sub(v, bl[j + 1]));
  const spread = d.map((x, j) => {
    const sq = blur.masked(x, 4 * BANDS[j] * fw, true);
    for (let i = 0; i < n; i++) sq[i] = Math.sqrt(Math.max(0, sq[i])) + 0.012;
    return sq;
  });

  const faceConf = skin.face ? resizeRegion(skin.face, skin.width, skin.height, fullW, fullH, x0, y0, w, h) : S;
  const isFace = gauss(faceConf, w, h, 0.02 * fw).map((v) => Math.min(1, Math.max(0, v)));
  const solid = S.map((v) => (v > 0.5 ? 1 : 0));
  const inner = gauss(minFilter(solid, w, h, Math.trunc((Math.trunc(0.06 * fw) | 1) / 2)), w, h, 0.03 * fw);

  // Per-face head-roll-aware anatomical masks (each face uses its own orientation and width!).
  const underEye = new Float32Array(n);
  const cheek = new Float32Array(n);
  const lines = new Float32Array(n);
  for (const f of faces) {
    const pt = (i: number): [number, number] => [f[i * 2] * fullW - x0, f[i * 2 + 1] * fullH - y0];
    const frame = faceFrameFromMesh(pt, faceExtentPx(f, fullW, fullH));
    maxInto(underEye, belowEyesMask(pt, frame, 0.032, 0.14, w, h));
    maxInto(cheek, belowEyesMask(pt, frame, 0.15, 0.25, w, h));
    maxInto(lines, linesMaskRotated(pt, frame, w, h));
  }

  // Protection mask: preserve sharp dark moles and non-skin-hue tattoo ink.
  const aWide = blur.masked(A, COLOUR_BANDS[3] * fw);
  const aFine = gauss(A, w, h, 0.004 * fw);
  const moleRaw = new Float32Array(n);
  for (let i = 0; i < n; i++) moleRaw[i] = smoothstep(0.5, 0.85, -(bl[0][i] - bl[2][i]));
  const mole = gauss(moleRaw, w, h, 0.006 * fw);
  const core = gauss(minFilter(S, w, h, Math.trunc((Math.max(3, Math.trunc(0.018 * fw)) | 1) / 2)), w, h, 0.01 * fw);
  const coreKeep = new Float32Array(n);
  for (let i = 0; i < n; i++) {
    const ink = smoothstep(3.0, 8.0, aWide[i] - aFine[i]);
    const keep = (1 - ink) * (1 - Math.min(1, Math.max(0, mole[i] * 2)));
    coreKeep[i] = Math.min(1, Math.max(0, core[i])) * keep;
  }

  // Lines and edges, against round spots and texture: an outline of an arm, a crease, a strap, a strand of hair
  const fine = structure(blur.masked(L, 0.004 * fw), w, h, 0.012 * fw);
  const wide = structure(bl[2], w, h, 0.03 * fw);

  // 1. Blemishes: dark, red or raised spots that stand out of the skin around them, looked for at two sizes. Each one is
  // taken as a whole and filled from the skin around it, except moles; how clearly it stands out says how early the
  // slider reaches it.
  const spotHit = new Float32Array(n);
  for (const [f0, f1] of SPOT_SCALES) {
    const D = sub(blur.masked(L, f0 * fw), blur.masked(L, f1 * fw));
    const DA = sub(blur.masked(A, f0 * fw), blur.masked(A, f1 * fw));
    const spD = blur.masked(D, 6.5 * f1 * fw, true);
    const spA = blur.masked(DA, 9.5 * f1 * fw, true);
    for (let i = 0; i < n; i++) {
      if (S[i] < 0.5) continue;
      const z = D[i] / (Math.sqrt(Math.max(0, spD[i])) + 0.01);
      const zr = DA[i] / (Math.sqrt(Math.max(0, spA[i])) + 0.3);
      const round = 1 - smoothstep(0.65, 0.92, fine.coherence[i]);
      spotHit[i] = Math.max(spotHit[i], Math.max(-z, zr, 0.87 * z) * round);
    }
  }
  const spots = findSpots(spotHit, w, h, fw);
  const [spotL, spotA, spotB] = fillFromAround([L, A, B], spots.found, S, w, h, fw);
  const { mask: spotMask, rank: spotRank } = chooseSpots(spots, spotL, spotA, S, isFace, w, h, fw);

  // 2. Skin even: every detail band loses a share of its unevenness. What stands far out of its surroundings (features,
  // the edge of a hard shadow) is form and stays.
  const evenL = new Float32Array(n);
  for (let i = 0; i < n; i++) {
    if (coreKeep[i] <= KEEP_MIN) continue;
    const pattern = smoothstep(0.1, 0.22, Math.min(spread[0][i], spread[1][i])); // fishnet, stubble, hair: not skin
    const calmFine = (1 - smoothstep(0.4, 0.75, fine.coherence[i]) * smoothstep(0.1, 0.3, fine.amount[i])) * (1 - pattern);
    const calmWide = (1 - smoothstep(0.4, 0.75, wide.coherence[i]) * smoothstep(0.1, 0.3, wide.amount[i])) * (1 - pattern);
    let sum = 0;
    for (let j = 0; j < d.length; j++) {
      const x = d[j][i];
      const a = Math.abs(x);
      const calm = (1 - smoothstep(2.2, 4.5, a / spread[j][i])) * (1 - smoothstep(0.15, 0.45, a)) * (j < 2 ? calmFine : calmWide);
      const inside = j < 2 ? 0.35 + 0.65 * inner[i] : inner[i];
      sum -= x * calm * inside * EVEN_GAIN[j];
    }
    evenL[i] = sum * (0.5 + 0.5 * isFace[i]);
  }

  // 3. Redness / colour: patches of colour go, the broad colour of a face (blush, contour, a warm light) stays
  const aBand = COLOUR_BANDS.map((f, j) => (j < 3 ? blur.masked(A, f * fw) : aWide));
  const bBand = COLOUR_BANDS.map((f) => blur.masked(B, f * fw));
  const bWide = bBand[3];
  const devA = sub(aBand[0], aWide);
  const devB = sub(bBand[0], bWide);
  const spDevA = blur.masked(devA, 0.1 * fw, true);
  const spDevB = blur.masked(devB, 0.1 * fw, true);
  const redA = new Float32Array(n);
  const redB = new Float32Array(n);
  for (let i = 0; i < n; i++) {
    if (coreKeep[i] <= KEEP_MIN) continue;
    const za = Math.abs(devA[i]) / (Math.sqrt(Math.max(0, spDevA[i])) + 1.2);
    const zb = Math.abs(devB[i]) / (Math.sqrt(Math.max(0, spDevB[i])) + 1.2);
    const inside = (0.35 + 0.65 * inner[i]) * (0.4 + 0.6 * isFace[i]);
    const calmA = (1 - smoothstep(3.2, 6.0, za)) * inside;
    const calmB = (1 - smoothstep(2.6, 5.0, zb)) * inside;
    for (let j = 0; j < 3; j++) {
      const da = aBand[j][i] - aBand[j + 1][i];
      const db = bBand[j][i] - bBand[j + 1][i];
      redA[i] -= da * calmA * COLOUR_GAIN[j] * (da > 0 ? 1 : 0.7);
      redB[i] -= db * calmB * COLOUR_GAIN[j] * 0.7;
    }
  }

  // 4. Under-eyes: a bag is a dark or tinted hollow below a bulge, wider than any detail band. The whole of it goes towards
  // the skin of the cheek right below it, the bulge less than the hollow; the fine creases in it are softened as well.
  const underEyeL = new Float32Array(n);
  const underEyeA = new Float32Array(n);
  const underEyeB = new Float32Array(n);
  const ref = new Float32Array(n);
  for (let i = 0; i < n; i++) ref[i] = S[i] * cheek[i] * (1 - underEye[i]) ** 2;
  const refAt = gauss(ref, w, h, BAG_REACH * fw);
  const lowA = blur.masked(A, 0.012 * fw);
  const lowB = blur.masked(B, 0.012 * fw);
  // Two scales, the smaller step of both: by the wide one alone light skin beside a mole or lashes was lifted too, and glowed.
  const [cheekL, cheekA, cheekB] = [[bl[2], bl[1]], [lowA, aBand[1]], [lowB, bBand[1]]].map(([x, near]) => {
    const val = new Float32Array(n);
    for (let i = 0; i < n; i++) val[i] = x[i] * ref[i];
    const sum = gauss(val, w, h, BAG_REACH * fw);
    for (let i = 0; i < n; i++) sum[i] = refAt[i] > 1e-3 ? smallerStep(sum[i] / refAt[i] - x[i], sum[i] / refAt[i] - near[i]) : 0;
    return sum;
  });
  for (let i = 0; i < n; i++) {
    if (underEye[i] <= 0 || coreKeep[i] <= KEEP_MIN) continue;
    let lift = 0;
    for (let j = 0; j < 2; j++) lift -= Math.min(d[j][i], 0) * underEye[i] * CREASE_GAIN[j];
    const l = cheekL[i];
    // Not a deep cast shadow, nor make-up; and only where there is cheek to go by
    const paint = smoothstep(14, 26, Math.hypot(cheekA[i], cheekB[i]));
    const share = underEye[i] * (1 - paint) * smoothstep(0.004, 0.03, refAt[i]);
    lift += l * share * (l > 0 ? BAG_HOLLOW : BAG_BULGE) * (1 - smoothstep(1.1, 2.2, Math.abs(l)));
    underEyeL[i] = lift;
    // Lightened skin gets more colourful with it (a and b grow with the cube root of the light): half of that is taken back
    const grown = 0.5 * (2 ** (lift / 3) - 1);
    underEyeA[i] = cheekA[i] * share * BAG_COLOUR - lowA[i] * grown;
    underEyeB[i] = cheekB[i] * share * BAG_COLOUR - lowB[i] * grown;
  }

  // 5. Anatomical Lines & Wrinkles (head-roll rotated ribbons)
  const linesL = new Float32Array(n);
  for (const j of [0, 1, 2, 3]) {
    for (let i = 0; i < n; i++) {
      if (lines[i] <= 0) continue;
      const z = d[j][i] / spread[j][i];
      linesL[i] -= d[j][i] * (smoothstep(0.2, 1.8, -z) + 0.6 * smoothstep(0.2, 1.8, z)) * lines[i] * 0.9;
    }
  }

  // 6. Shine / Oily Hot-Spots (high local luminance + dropped chroma relative to surrounding skin)
  const shineL = new Float32Array(n);
  const shineA = new Float32Array(n);
  const shineB = new Float32Array(n);
  const lWide = bl[4]; // ~0.048 fw smooth skin tone
  const lFine = bl[1]; // ~0.0055 fw preserves fine pores while capturing specular sheen
  for (let i = 0; i < n; i++) {
    if (coreKeep[i] <= KEEP_MIN) continue;
    const excessL = lFine[i] - lWide[i];
    if (excessL <= 0.14) continue;
    const chromaLocal = Math.hypot(A[i], B[i]);
    const chromaSurround = Math.hypot(aWide[i], bWide[i]);
    const desatRatio = chromaLocal / Math.max(chromaSurround, 2.0);
    // Specular glare is both noticeably brighter than surrounding skin AND desaturated compared to skin chroma.
    const lGate = smoothstep(0.16, 0.55, excessL);
    const cGate = 1 - smoothstep(0.65, 1.05, desatRatio);
    const wt = lGate * (0.35 + 0.65 * cGate) * (0.4 + 0.6 * inner[i]);
    if (wt <= 1e-3) continue;
    shineL[i] = -excessL * wt * 0.72;
    // Restore underlying surrounding skin chroma so knocked-down glare never turns grey/muddy.
    shineA[i] = (aWide[i] - A[i]) * wt * 0.55;
    shineB[i] = (bWide[i] - B[i]) * wt * 0.55;
  }

  scratch.clear();
  const fullMask = resize(skin.data, skin.width, skin.height, fullW, fullH);
  return {
    mapW: fullW,
    mapH: fullH,
    x0,
    y0,
    w,
    h,
    fullMask,
    k,
    scene,
    lin,
    coreKeep,
    spotMask,
    spotRank,
    spotL,
    spotA,
    spotB,
    evenL,
    redA,
    redB,
    underEyeL,
    underEyeA,
    underEyeB,
    linesL,
    shineL,
    shineA,
    shineB,
  };
}

/**
 * Stage 2: Fast synchronous composition (< 5 ms) of [basis] at modular [weights] into a GPU-ready [RetouchMap].
 */
export function composeRetouchMap(basis: PortraitBasis, weights: PortraitWeights): RetouchMap {
  const { mapW, mapH, x0, y0, w, h, fullMask, k, scene, lin, coreKeep } = basis;
  const out = new Float32Array(mapW * mapH * 4);
  for (let i = 0; i < mapW * mapH; i++) out[i * 4] = fullMask[i];

  const wb = Math.min(1.5, Math.max(0, weights.blemishes / 100));
  const we = Math.min(1.5, Math.max(0, weights.skinEven / 100));
  const wr = Math.min(1.5, Math.max(0, weights.redness / 100));
  const wu = Math.min(1.5, Math.max(0, weights.underEye / 100));
  const wl = Math.min(1.5, Math.max(0, weights.lines / 100));
  const ws = Math.min(1.5, Math.max(0, weights.shine / 100));
  if (wb === 0 && we === 0 && wr === 0 && wu === 0 && wl === 0 && ws === 0) {
    return { width: mapW, height: mapH, data: out, strength: 100 };
  }

  const maxEv = 0.85;
  const n = w * h;
  const { spotMask, spotRank, spotL, spotA, spotB, evenL, redA, redB, underEyeL, underEyeA, underEyeB, linesL, shineL, shineA, shineB } = basis;
  for (let i = 0; i < n; i++) {
    const c = coreKeep[i];
    if (c <= KEEP_MIN) continue;
    const sp = spotWeight(wb, spotMask[i], spotRank[i]);
    const rest = 1 - sp; // a healed spot has no unevenness of its own left
    const dL = sp * spotL[i] + rest * (we * evenL[i] + wl * linesL[i]) + wu * underEyeL[i] + ws * shineL[i];
    const dA = sp * spotA[i] + rest * wr * redA[i] + wu * underEyeA[i] + ws * shineA[i];
    const dB = sp * spotB[i] + rest * wr * redB[i] + wu * underEyeB[i] + ws * shineB[i];
    const el = Math.min(maxEv, Math.max(-maxEv, dL * c));
    const ea = Math.min(18, Math.max(-18, dA * c));
    const eb = Math.min(18, Math.max(-18, dB * c));
    if (Math.abs(el) < 1e-4 && Math.abs(ea) < 1e-3 && Math.abs(eb) < 1e-3) continue;

    const gain = 2 ** el;
    const r0 = lin[i * 3];
    const g0 = lin[i * 3 + 1];
    const b0 = lin[i * 3 + 2];
    const lab = toLab(r0 * gain, g0 * gain, b0 * gain);
    const [r1, g1, b1] = fromLab(lab[0], lab[1] + ea, lab[2] + eb);
    const dr = r1 - r0;
    const dg = g1 - g0;
    const db = b1 - b0;
    const R = scene[i * 3];
    const G = scene[i * 3 + 1];
    const Bc = scene[i * 3 + 2];
    const nr = R + (0.6274 * dr + 0.3293 * dg + 0.0433 * db) / k;
    const ng = G + (0.0691 * dr + 0.9195 * dg + 0.0114 * db) / k;
    const nb = Bc + (0.0164 * dr + 0.088 * dg + 0.8956 * db) / k;
    const o = ((y0 + Math.trunc(i / w)) * mapW + x0 + (i % w)) * 4;
    out[o + 1] = logRatio(nr, R);
    out[o + 2] = logRatio(ng, G);
    out[o + 3] = logRatio(nb, Bc);
  }
  return { width: mapW, height: mapH, data: out, strength: 100 };
}

/**
 * Convenience one-shot builder (used by Auto batch export and legacy callers/tests):
 * accepts either a single master [strength] (0..100) or explicit [PortraitWeights].
 */
export function buildRetouchMap(preview: PreviewImage, skin: SkinMask, strengthOrWeights: number | PortraitWeights): RetouchMap | null {
  const weights = typeof strengthOrWeights === 'number' ? retouchWeightsFromMaster(strengthOrWeights) : strengthOrWeights;
  if (!anyRetouchWeight(weights) || !skin.hasSkin) return null;
  const basis = analyzePortrait(preview, skin);
  if (!basis) return null;
  const map = composeRetouchMap(basis, weights);
  if (typeof strengthOrWeights === 'number') map.strength = strengthOrWeights;
  return map;
}

/** How far a spot of [rank] is healed at Blemishes [wb] (0..1): the obvious ones from the start, faint ones last, all at 1. */
function spotWeight(wb: number, mask: number, rank: number): number {
  if (wb <= 0 || mask <= 0) return 0;
  return Math.min(1, mask * wb * smoothstep(0, 0.35, 1.35 * wb - (1 - rank)));
}

interface Spots {
  /** The pixels of all spots, one spot after the other; spot k is order[from[k]] .. order[from[k + 1] - 1]. */
  order: Int32Array;
  from: number[];
  peak: number[];
  /** All spots (0..1), a little larger than found and with a soft edge. */
  found: Float32Array;
}

/**
 * The spots in [hit] (how far each pixel stands out, in local spreads): connected pixels over SPOT_MIN that are neither too
 * large nor long and thin.
 */
function findSpots(hit: Float32Array, w: number, h: number, fw: number): Spots {
  const n = w * h;
  const found = new Float32Array(n);
  const seen = new Uint8Array(n);
  const order = new Int32Array(n);
  const from = [0];
  const peaks: number[] = [];
  const maxArea = (SPOT_MAX_SIZE * fw) ** 2;
  let first = 0;
  for (let start = 0; start < n; start++) {
    if (seen[start] || hit[start] < SPOT_MIN) continue;
    let next = first;
    let end = first + 1;
    order[first] = start;
    seen[start] = 1;
    let peak = 0;
    let sx = 0, sy = 0, sxx = 0, syy = 0, sxy = 0;
    const x0 = start % w;
    const y0 = (start - x0) / w;
    while (next < end) {
      const i = order[next++];
      const xi = i % w;
      const yi = (i - xi) / w;
      const x = xi - x0;
      const y = yi - y0;
      peak = Math.max(peak, hit[i]);
      sx += x;
      sy += y;
      sxx += x * x;
      syy += y * y;
      sxy += x * y;
      for (let k = 0; k < 4; k++) {
        const nx = xi + (k === 0 ? -1 : k === 1 ? 1 : 0);
        const ny = yi + (k === 2 ? -1 : k === 3 ? 1 : 0);
        if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
        const j = ny * w + nx;
        if (seen[j] || hit[j] < SPOT_MIN) continue;
        seen[j] = 1;
        order[end++] = j;
      }
    }
    const count = end - first;
    if (count > maxArea) continue;
    // 1/12: a pixel's own extent, so that a spot of one or two pixels isn't "long"
    const cxx = sxx / count - (sx / count) ** 2 + 1 / 12;
    const cyy = syy / count - (sy / count) ** 2 + 1 / 12;
    const cxy = sxy / count - (sx * sy) / (count * count);
    const root = Math.sqrt((cxx - cyy) ** 2 + 4 * cxy * cxy);
    if (cxx + cyy + root > SPOT_MAX_LENGTH ** 2 * (cxx + cyy - root)) continue;
    for (let q = first; q < end; q++) found[order[q]] = 1;
    peaks.push(peak);
    from.push(end);
    first = end;
  }
  return { order, from, peak: peaks, found: growSoft(found, w, h, fw) };
}

/**
 * Which of the spots Blemishes takes, judged by what healing each would change: not moles, nothing that touches the edge of
 * the skin (nostrils, corners of the eyes, hair), and less off the face.
 */
function chooseSpots(
  s: Spots, dL: Float32Array, dA: Float32Array, skin: Float32Array, isFace: Float32Array, w: number, h: number, fw: number,
): { mask: Float32Array; rank: Float32Array } {
  const mask = new Float32Array(w * h);
  const rank = new Float32Array(w * h);
  for (let k = 0; k < s.peak.length; k++) {
    let l = 0, a = 0, face = 0, inside = 1;
    const count = s.from[k + 1] - s.from[k];
    for (let q = s.from[k]; q < s.from[k + 1]; q++) {
      const i = s.order[q];
      l += dL[i];
      a += dA[i];
      face += isFace[i];
      inside = Math.min(inside, skin[i]);
    }
    // A mole is very dark, or dark and brown; a pimple is less dark, and red (healing it takes a* down)
    const dark = l / count;
    const mole = Math.max(smoothstep(0.35, 0.6, dark), smoothstep(0.15, 0.3, dark) * smoothstep(-2.5, -0.5, a / count));
    const take = (1 - mole) * smoothstep(0.6, 0.85, inside) * (0.4 + (0.6 * face) / count);
    const p = smoothstep(SPOT_MIN, SPOT_OBVIOUS, s.peak[k]);
    for (let q = s.from[k]; q < s.from[k + 1]; q++) {
      mask[s.order[q]] = take;
      rank[s.order[q]] = take * p;
    }
  }
  const soft = growSoft(mask, w, h, fw);
  const ranks = growSoft(rank, w, h, fw);
  for (let i = 0; i < ranks.length; i++) ranks[i] = soft[i] > 1e-3 ? ranks[i] / soft[i] : 0;
  return { mask: soft, rank: ranks };
}

function growSoft(x: Float32Array, w: number, h: number, fw: number): Float32Array {
  return gauss(maxFilter(x, w, h, Math.max(1, Math.round(0.0035 * fw))), w, h, 0.002 * fw);
}

/** What brings each of [xs] to the skin around the spots in [mask], keeping the finest texture; 0 away from them. */
function fillFromAround(xs: Float32Array[], mask: Float32Array, skin: Float32Array, w: number, h: number, fw: number): Float32Array[] {
  const n = w * h;
  const clean = new Float32Array(n);
  for (let i = 0; i < n; i++) clean[i] = Math.max(1e-4, skin[i] * (1 - mask[i]) ** 2);
  const weight = gauss(clean, w, h, 0.01 * fw);
  const val = new Float32Array(n);
  return xs.map((x) => {
    for (let i = 0; i < n; i++) val[i] = x[i] * clean[i];
    const sum = gauss(val, w, h, 0.01 * fw);
    const out = gauss(x, w, h, 0.0015 * fw);
    for (let i = 0; i < n; i++) out[i] = mask[i] > 1e-3 ? sum[i] / weight[i] - out[i] : 0;
    return out;
  });
}

function maxFilter(src: Float32Array, w: number, h: number, r: number): Float32Array {
  const low = minFilter(src.map((v) => -v), w, h, r);
  for (let i = 0; i < low.length; i++) low[i] = -low[i];
  return low;
}

/**
 * What the detail of [x] looks like within about [sigma]: coherence 0 (a round spot, texture) .. 1 (a line, an edge), from
 * the structure tensor, and its amount, about how much [x] changes over one sigma.
 */
function structure(x: Float32Array, w: number, h: number, sigma: number): { coherence: Float32Array; amount: Float32Array } {
  const n = w * h;
  const xx = new Float32Array(n);
  const yy = new Float32Array(n);
  const xy = new Float32Array(n);
  for (let y = 0; y < h; y++) {
    const up = Math.max(0, y - 1) * w;
    const down = Math.min(h - 1, y + 1) * w;
    for (let i = y * w, c = 0; c < w; c++, i++) {
      const gx = (x[y * w + Math.min(w - 1, c + 1)] - x[y * w + Math.max(0, c - 1)]) / 2;
      const gy = (x[down + c] - x[up + c]) / 2;
      xx[i] = gx * gx;
      yy[i] = gy * gy;
      xy[i] = gx * gy;
    }
  }
  const jxx = gauss(xx, w, h, sigma);
  const jyy = gauss(yy, w, h, sigma);
  const jxy = gauss(xy, w, h, sigma);
  for (let i = 0; i < n; i++) {
    const trace = Math.max(0, jxx[i] + jyy[i]);
    jyy[i] = Math.hypot(jxx[i] - jyy[i], 2 * jxy[i]) / (trace + 1e-9);
    jxx[i] = Math.sqrt(trace) * sigma;
  }
  return { coherence: jyy, amount: jxx };
}

/** log2(to / from), limited to ±1 EV; 0 where the pixel is (near) black. */
function logRatio(to: number, from: number): number {
  if (!(from > 1e-6)) return 0;
  return Math.min(1, Math.max(-1, Math.log2(Math.max(to, from / 2) / from)));
}

// ---- Head-roll-aware face coordinate frames & anatomical regions ----

interface FaceFrame {
  rx: number;
  ry: number;
  dx: number;
  dy: number;
  fw: number;
}

/** True Euclidean face span in pixels (stays accurate even when a head is tilted 45°–90°). */
function faceExtentPx(f: Float32Array, w: number, h: number): number {
  if (f.length >= 478 * 2) {
    // Cheekbone-to-cheekbone (234 <-> 454) gives roll-invariant face width; fallback to bbox extent for synthetic test meshes.
    const dCheek = Math.hypot((f[454 * 2] - f[234 * 2]) * w, (f[454 * 2 + 1] - f[234 * 2 + 1]) * h);
    let minX = Infinity, maxX = -Infinity, minY = Infinity, maxY = -Infinity;
    for (let i = 0; i < f.length; i += 2) {
      minX = Math.min(minX, f[i] * w);
      maxX = Math.max(maxX, f[i] * w);
      minY = Math.min(minY, f[i + 1] * h);
      maxY = Math.max(maxY, f[i + 1] * h);
    }
    return Math.max(dCheek, maxX - minX, (maxY - minY) * 0.75);
  }
  return 0;
}

/** Builds an orthonormal (right, down) face basis in work pixels so masks follow tilted/rotated heads accurately. */
function faceFrameFromMesh(pt: (i: number) => [number, number], fw: number): FaceFrame {
  const rOuter = pt(33);
  const lOuter = pt(263);
  const ex = lOuter[0] - rOuter[0];
  const ey = lOuter[1] - rOuter[1];
  const eLen = Math.hypot(ex, ey);
  const rx = eLen > 1e-3 ? ex / eLen : 1;
  const ry = eLen > 1e-3 ? ey / eLen : 0;
  // Perpendicular to eye line, oriented toward the chin (landmark 152 vs glabella 9).
  let dx = -ry;
  let dy = rx;
  const glab = pt(9);
  const chin = pt(152);
  if ((chin[0] - glab[0]) * dx + (chin[1] - glab[1]) * dy < 0) {
    dx = -dx;
    dy = -dy;
  }
  return { rx, ry, dx, dy, fw };
}

/** The smaller of two steps in the same direction; none where they disagree. */
function smallerStep(a: number, b: number): number {
  return a * b <= 0 ? 0 : a > 0 ? Math.min(a, b) : Math.max(a, b);
}

/** The skin below both eyes from [from] to [to] face widths under the lower lids, with soft edges. */
function belowEyesMask(pt: (i: number) => [number, number], frame: FaceFrame, from: number, to: number, w: number, h: number): Float32Array {
  const m = new Float32Array(w * h);
  const { dx, dy, fw } = frame;
  for (const lid of [RIGHT_LOWER_LID, LEFT_LOWER_LID]) {
    const pts = lid.map(pt);
    const cx = pts.reduce((s, p) => s + p[0], 0) / pts.length;
    const cy = pts.reduce((s, p) => s + p[1], 0) / pts.length;
    const top = pts.map(([x, y]): [number, number] => [x + dx * from * fw, y + dy * from * fw]);
    const bottom = pts
      .map(([x, y]): [number, number] => [cx + (x - cx) * 1.15 + dx * to * fw, cy + (y - cy) * 1.15 + dy * to * fw])
      .reverse();
    fillPolygon(m, w, h, [...top, ...bottom]);
  }
  return gauss(m, w, h, 0.02 * fw);
}

function linesMaskRotated(pt: (i: number) => [number, number], frame: FaceFrame, w: number, h: number): Float32Array {
  const m = new Float32Array(w * h);
  const { rx, ry, dx, dy, fw } = frame;
  const mid = (a: number, b: number): [number, number] => [(pt(a)[0] + pt(b)[0]) / 2, (pt(a)[1] + pt(b)[1]) / 2];
  const toward = (a: number, b: number, t: number): [number, number] => [pt(a)[0] + (pt(b)[0] - pt(a)[0]) * t, pt(a)[1] + (pt(b)[1] - pt(a)[1]) * t];

  // Glabella (between brows)
  fillCircle(m, w, h, mid(9, 8), 0.075 * fw);
  // Forehead: rotated horizontal capsule above brows (along face right vector, shifted upward along -down)
  const fh = toward(151, 9, -0.25);
  fillCapsule(m, w, h, [fh[0] - rx * 0.22 * fw, fh[1] - ry * 0.22 * fw], [fh[0] + rx * 0.22 * fw, fh[1] + ry * 0.22 * fw], 0.085 * fw);
  // Nasolabial folds: anatomical capsules from nose wing to mouth corner
  fillCapsule(m, w, h, pt(205), pt(216), 0.048 * fw);
  fillCapsule(m, w, h, pt(425), pt(436), 0.048 * fw);
  // Crow's feet: outer eye corners swept outward along ±rightVec
  const rOut = pt(33);
  const lOut = pt(263);
  fillCapsule(m, w, h, [rOut[0] - rx * 0.03 * fw, rOut[1] - ry * 0.03 * fw], [rOut[0] - rx * 0.11 * fw, rOut[1] - ry * 0.11 * fw], 0.042 * fw);
  fillCapsule(m, w, h, [lOut[0] + rx * 0.03 * fw, lOut[1] + ry * 0.03 * fw], [lOut[0] + rx * 0.11 * fw, lOut[1] + ry * 0.11 * fw], 0.042 * fw);
  // Marionette lines: from mouth corners downward along face down vector
  const mR = pt(57);
  const mL = pt(287);
  fillCapsule(m, w, h, [mR[0] + dx * 0.02 * fw, mR[1] + dy * 0.02 * fw], [mR[0] + dx * 0.11 * fw, mR[1] + dy * 0.11 * fw], 0.045 * fw);
  fillCapsule(m, w, h, [mL[0] + dx * 0.02 * fw, mL[1] + dy * 0.02 * fw], [mL[0] + dx * 0.11 * fw, mL[1] + dy * 0.11 * fw], 0.045 * fw);
  return gauss(m, w, h, 0.026 * fw);
}

function fillCapsule(m: Float32Array, w: number, h: number, [ax, ay]: [number, number], [bx, by]: [number, number], r: number) {
  const vx = bx - ax;
  const vy = by - ay;
  const len2 = vx * vx + vy * vy;
  const r2 = r * r;
  const x0 = Math.max(0, Math.floor(Math.min(ax, bx) - r));
  const x1 = Math.min(w - 1, Math.ceil(Math.max(ax, bx) + r));
  const y0 = Math.max(0, Math.floor(Math.min(ay, by) - r));
  const y1 = Math.min(h - 1, Math.ceil(Math.max(ay, by) + r));
  for (let y = y0; y <= y1; y++) {
    for (let x = x0; x <= x1; x++) {
      const t = len2 > 1e-6 ? Math.min(1, Math.max(0, ((x - ax) * vx + (y - ay) * vy) / len2)) : 0;
      const ex = x - (ax + t * vx);
      const ey = y - (ay + t * vy);
      if (ex * ex + ey * ey <= r2) m[y * w + x] = 1;
    }
  }
}

function fillCircle(m: Float32Array, w: number, h: number, [cx, cy]: [number, number], r: number) {
  const r2 = r * r;
  for (let y = Math.max(0, Math.floor(cy - r)); y <= Math.min(h - 1, Math.ceil(cy + r)); y++) {
    for (let x = Math.max(0, Math.floor(cx - r)); x <= Math.min(w - 1, Math.ceil(cx + r)); x++) {
      if ((x - cx) ** 2 + (y - cy) ** 2 <= r2) m[y * w + x] = 1;
    }
  }
}

/** Even-odd scanline fill of a closed polygon, at pixel centres. */
export function fillPolygon(m: Float32Array, w: number, h: number, pts: [number, number][]) {
  const ys = pts.map((p) => p[1]);
  const y0 = Math.max(0, Math.floor(Math.min(...ys)));
  const y1 = Math.min(h - 1, Math.ceil(Math.max(...ys)));
  for (let y = y0; y <= y1; y++) {
    const py = y + 0.5;
    const xs: number[] = [];
    for (let i = 0; i < pts.length; i++) {
      const [ax, ay] = pts[i];
      const [bx, by] = pts[(i + 1) % pts.length];
      if ((ay <= py) !== (by <= py)) xs.push(ax + ((py - ay) / (by - ay)) * (bx - ax));
    }
    xs.sort((a, b) => a - b);
    for (let i = 0; i + 1 < xs.length; i += 2) {
      for (let x = Math.max(0, Math.ceil(xs[i] - 0.5)); x <= Math.min(w - 1, Math.floor(xs[i + 1] - 0.5)); x++) m[y * w + x] = 1;
    }
  }
}

function maxInto(a: Float32Array, b: Float32Array) {
  for (let i = 0; i < a.length; i++) if (b[i] > a[i]) a[i] = b[i];
}

function sub(a: Float32Array, b: Float32Array): Float32Array {
  const out = new Float32Array(a.length);
  for (let i = 0; i < a.length; i++) out[i] = a[i] - b[i];
  return out;
}

// ---- Colour ----

const XN = 0.950456;
const ZN = 1.088754;
const labF = (t: number) => (t > 0.008856 ? Math.cbrt(t) : 7.787 * t + 16 / 116);
const labFInv = (f: number) => (f > 0.206893 ? f * f * f : (f - 16 / 116) / 7.787);

/** Linear sRGB -> CIE Lab (D65), as OpenCV's float RGB2Lab after its gamma step. */
export function toLab(r: number, g: number, b: number): [number, number, number] {
  const x = (0.412453 * r + 0.35758 * g + 0.180423 * b) / XN;
  const y = 0.212671 * r + 0.71516 * g + 0.072169 * b;
  const z = (0.019334 * r + 0.119193 * g + 0.950227 * b) / ZN;
  const fy = labF(y);
  return [y > 0.008856 ? 116 * fy - 16 : 903.3 * y, 500 * (labF(x) - fy), 200 * (fy - labF(z))];
}

/** CIE Lab (D65) -> linear sRGB. */
export function fromLab(l: number, a: number, bb: number): [number, number, number] {
  const fy = (l + 16) / 116;
  const x = labFInv(fy + a / 500) * XN;
  const y = l > 7.9996 ? fy * fy * fy : l / 903.3;
  const z = labFInv(fy - bb / 200) * ZN;
  return [
    3.240479 * x - 1.53715 * y - 0.498535 * z,
    -0.969256 * x + 1.875991 * y + 0.041556 * z,
    0.055648 * x - 0.204043 * y + 1.057311 * z,
  ];
}

// ---- Image helpers ----

function skinBox(skin: SkinMask, mapW: number, mapH: number, margin: number): [number, number, number, number] | null {
  let minX = Infinity;
  let minY = Infinity;
  let maxX = -Infinity;
  let maxY = -Infinity;
  for (let y = 0; y < skin.height; y++) {
    for (let x = 0; x < skin.width; x++) {
      if (skin.data[y * skin.width + x] < 0.05) continue;
      minX = Math.min(minX, x);
      maxX = Math.max(maxX, x + 1);
      minY = Math.min(minY, y);
      maxY = Math.max(maxY, y + 1);
    }
  }
  if (minX > maxX) return null;
  const W = Math.floor(mapW);
  const H = Math.floor(mapH);
  const sx = mapW / skin.width;
  const sy = mapH / skin.height;
  const x0 = Math.max(0, Math.floor(minX * sx - margin));
  const y0 = Math.max(0, Math.floor(minY * sy - margin));
  const x1 = Math.min(W, Math.ceil(maxX * sx + margin));
  const y1 = Math.min(H, Math.ceil(maxY * sy + margin));
  return x1 > x0 && y1 > y0 ? [x0, y0, x1 - x0, y1 - y0] : null;
}

function resizeRegion(src: Float32Array, sw: number, sh: number, fullW: number, fullH: number, x0: number, y0: number, w: number, h: number): Float32Array {
  const out = new Float32Array(w * h);
  const W = Math.floor(fullW);
  const H = Math.floor(fullH);
  for (let y = 0; y < h; y++) {
    const fy = Math.min(sh - 1, Math.max(0, ((y0 + y + 0.5) * sh) / H - 0.5));
    const ya = Math.trunc(fy);
    const yb = Math.min(ya + 1, sh - 1);
    const ty = fy - ya;
    for (let x = 0; x < w; x++) {
      const fx = Math.min(sw - 1, Math.max(0, ((x0 + x + 0.5) * sw) / W - 0.5));
      const xa = Math.trunc(fx);
      const xb = Math.min(xa + 1, sw - 1);
      const tx = fx - xa;
      const top = src[ya * sw + xa] * (1 - tx) + src[ya * sw + xb] * tx;
      const bottom = src[yb * sw + xa] * (1 - tx) + src[yb * sw + xb] * tx;
      out[y * w + x] = top * (1 - ty) + bottom * ty;
    }
  }
  return out;
}

function downscale(image: PreviewImage, step: number, x0: number, y0: number, w: number, h: number, out: Float32Array) {
  const px = image.pixels;
  const sw = image.width;
  const inv = 1 / (step * step);
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      let r = 0;
      let g = 0;
      let b = 0;
      for (let j = 0; j < step; j++) {
        for (let i = 0; i < step; i++) {
          const s = (((y0 + y) * step + j) * sw + (x0 + x) * step + i) * 3;
          r += halfToFloat(px[s]);
          g += halfToFloat(px[s + 1]);
          b += halfToFloat(px[s + 2]);
        }
      }
      const o = (y * w + x) * 3;
      out[o] = Math.max(0, r * inv);
      out[o + 1] = Math.max(0, g * inv);
      out[o + 2] = Math.max(0, b * inv);
    }
  }
}

export function resize(src: Float32Array, sw: number, sh: number, dw: number, dh: number): Float32Array {
  const out = new Float32Array(dw * dh);
  for (let y = 0; y < dh; y++) {
    const fy = Math.min(sh - 1, Math.max(0, ((y + 0.5) * sh) / dh - 0.5));
    const y0 = Math.trunc(fy);
    const y1 = Math.min(y0 + 1, sh - 1);
    const ty = fy - y0;
    for (let x = 0; x < dw; x++) {
      const fx = Math.min(sw - 1, Math.max(0, ((x + 0.5) * sw) / dw - 0.5));
      const x0 = Math.trunc(fx);
      const x1 = Math.min(x0 + 1, sw - 1);
      const tx = fx - x0;
      const top = src[y0 * sw + x0] * (1 - tx) + src[y0 * sw + x1] * tx;
      const bottom = src[y1 * sw + x0] * (1 - tx) + src[y1 * sw + x1] * tx;
      out[y * dw + x] = top * (1 - ty) + bottom * ty;
    }
  }
  return out;
}

/** Blurs that count each pixel by a weight (how much it is skin), so that what isn't skin doesn't bleed into it. */
class Blur {
  /** Blurred weights by sigma: at half size for the sigmas that are blurred there. */
  private readonly weights = new Map<number, Float32Array>();
  /** The weights at half size: they come from a small skin mask, so blurring them there loses nothing. */
  private readonly half: Float32Array;
  private readonly hw: number;
  private readonly hh: number;
  private readonly large: boolean;

  constructor(private readonly w: number, private readonly h: number, private readonly weight: Float32Array) {
    this.hw = Math.ceil(w / 2);
    this.hh = Math.ceil(h / 2);
    this.large = w >= 32 && h >= 32;
    this.half = new Float32Array(this.hw * this.hh);
    down2(weight, this.half, w, h);
  }

  /** [x] blurred by [sigma], or its square with [squared]. */
  masked(x: Float32Array, sigma: number, squared = false): Float32Array {
    const { w, h, hw, hh, weight } = this;
    const num = scratch.take(x.length);
    if (squared) for (let i = 0; i < num.length; i++) num[i] = Math.fround(x[i] * x[i]) * weight[i];
    else for (let i = 0; i < num.length; i++) num[i] = x[i] * weight[i];
    const out = new Float32Array(x.length);
    if (this.large && sigma >= HALF_SIZE_SIGMA) {
      const small = scratch.take(hw * hh);
      const blurred = scratch.take(hw * hh);
      down2(num, small, w, h);
      gaussInto(small, blurred, hw, hh, halfSigma(sigma));
      divide(blurred, this.weightAt(sigma, true));
      up2(blurred, out, hw, hh, w, h);
      scratch.give(small);
      scratch.give(blurred);
    } else {
      gaussInto(num, out, w, h, sigma);
      divide(out, this.weightAt(sigma, false));
    }
    scratch.give(num);
    return out;
  }

  private weightAt(sigma: number, atHalf: boolean): Float32Array {
    const known = this.weights.get(sigma);
    if (known) return known;
    const { w, h, hw, hh, half } = this;
    let out = new Float32Array(half.length);
    gaussInto(half, out, hw, hh, halfSigma(sigma));
    if (!atHalf) {
      const small = out;
      out = new Float32Array(w * h);
      up2(small, out, hw, hh, w, h);
    }
    this.weights.set(sigma, out);
    return out;
  }
}

function divide(x: Float32Array, by: Float32Array) {
  for (let i = 0; i < x.length; i++) x[i] /= Math.max(by[i], 1e-4);
}

/** What is left of [sigma] to blur at half size, after the averaging down. */
function halfSigma(sigma: number): number {
  return Math.sqrt(Math.max(0, sigma * sigma - 1)) / 2;
}

/**
 * Buffers the blurs use again and again: one analysis blurs some 60 times, and fresh memory costs more than the blurring.
 * Emptied when the analysis is done.
 */
const scratch = {
  free: [] as Float32Array[],
  /** A buffer of [n] values, whatever was in it. */
  take(n: number): Float32Array {
    const i = this.free.findIndex((b) => b.length === n);
    return i < 0 ? new Float32Array(n) : this.free.splice(i, 1)[0];
  },
  give(b: Float32Array) {
    this.free.push(b);
  },
  clear() {
    this.free.length = 0;
  },
};

/** Blurs this wide or wider are made at half size. */
const HALF_SIZE_SIGMA = 3;

export function gauss(src: Float32Array, w: number, h: number, sigma: number): Float32Array {
  const out = new Float32Array(src.length);
  gaussInto(src, out, w, h, sigma);
  return out;
}

/** [dst] must not be [src]. */
function gaussInto(src: Float32Array, dst: Float32Array, w: number, h: number, sigma: number) {
  const s = Math.max(0.4, sigma);
  if (s >= HALF_SIZE_SIGMA && w >= 32 && h >= 32) {
    const hw = Math.ceil(w / 2);
    const hh = Math.ceil(h / 2);
    const half = scratch.take(hw * hh);
    const blurred = scratch.take(hw * hh);
    down2(src, half, w, h);
    gaussInto(half, blurred, hw, hh, halfSigma(s));
    up2(blurred, dst, hw, hh, w, h);
    scratch.give(half);
    scratch.give(blurred);
    return;
  }
  const b = scratch.take(src.length);
  if (s < 1.6) {
    const r = Math.ceil(3 * s);
    const kernel = new Float32Array(2 * r + 1);
    let sum = 0;
    for (let i = -r; i <= r; i++) sum += kernel[i + r] = Math.exp((-0.5 * i * i) / (s * s));
    for (let i = 0; i < kernel.length; i++) kernel[i] /= sum;
    convolveH(src, b, w, h, kernel);
    convolveV(b, dst, w, h, kernel);
  } else {
    const acc = new Float64Array(w);
    const [r1, r2, r3] = boxSizes(s, 3).map((size) => (size - 1) / 2);
    boxH(src, b, w, h, [r1, r2, r3]);
    boxV(b, dst, w, h, r1, acc);
    boxV(dst, b, w, h, r2, acc);
    boxV(b, dst, w, h, r3, acc);
  }
  scratch.give(b);
}

function down2(src: Float32Array, out: Float32Array, w: number, h: number) {
  const hw = Math.ceil(w / 2);
  const hh = Math.ceil(h / 2);
  for (let y = 0; y < hh; y++) {
    const r0 = 2 * y * w;
    const r1 = Math.min(2 * y + 1, h - 1) * w;
    const o = y * hw;
    for (let x = 0; 2 * x + 1 < w; x++) {
      out[o + x] = 0.25 * (src[r0 + 2 * x] + src[r0 + 2 * x + 1] + src[r1 + 2 * x] + src[r1 + 2 * x + 1]);
    }
    if (w & 1) out[o + hw - 1] = 0.5 * (src[r0 + w - 1] + src[r1 + w - 1]);
  }
}

function up2(half: Float32Array, out: Float32Array, hw: number, hh: number, w: number, h: number) {
  // The two rows of the half picture around this one, at full width; row i lives in rows[i & 1]
  const rows = [new Float32Array(2 * hw), new Float32Array(2 * hw)];
  const held = [-1, -1];
  for (let y = 0; y < h; y++) {
    const i = y >> 1;
    const j = y & 1 ? Math.min(i + 1, hh - 1) : Math.max(i - 1, 0);
    if (held[i & 1] !== i) widen(half, i * hw, rows[i & 1], hw);
    held[i & 1] = i;
    if (held[j & 1] !== j) widen(half, j * hw, rows[j & 1], hw);
    held[j & 1] = j;
    const a = rows[i & 1];
    const b = rows[j & 1];
    const o = y * w;
    for (let x = 0; x < w; x++) out[o + x] = 0.75 * a[x] + 0.25 * b[x];
  }
}

function widen(half: Float32Array, o: number, to: Float32Array, hw: number) {
  let before = half[o];
  let here = before;
  for (let p = 0; p < hw; p++) {
    const after = p + 1 < hw ? half[o + p + 1] : here;
    to[2 * p] = 0.75 * here + 0.25 * before;
    to[2 * p + 1] = 0.75 * here + 0.25 * after;
    before = here;
    here = after;
  }
}

function boxSizes(sigma: number, n: number): number[] {
  let wl = Math.floor(Math.sqrt((12 * sigma * sigma) / n + 1));
  if (wl % 2 === 0) wl--;
  const wu = wl + 2;
  const m = Math.round((12 * sigma * sigma - n * wl * wl - 4 * n * wl - 3 * n) / (-4 * wl - 4));
  return Array.from({ length: n }, (_, i) => (i < m ? wl : wu));
}

/** [kernel] is symmetric, so pixels at the same distance are added first. */
function convolveH(src: Float32Array, dst: Float32Array, w: number, h: number, kernel: Float32Array) {
  const r = (kernel.length - 1) / 2;
  const line = new Float32Array(w + 2 * r);
  for (let y = 0; y < h; y++) {
    const o = y * w;
    for (let x = 0; x < r; x++) {
      line[x] = src[o];
      line[w + r + x] = src[o + w - 1];
    }
    for (let x = 0; x < w; x++) line[x + r] = src[o + x];
    for (let x = 0; x < w; x++) {
      const c = x + r;
      let acc = kernel[r] * line[c];
      for (let k = 1; k <= r; k++) acc += kernel[r + k] * (line[c - k] + line[c + k]);
      dst[o + x] = acc;
    }
  }
}

function convolveV(src: Float32Array, dst: Float32Array, w: number, h: number, kernel: Float32Array) {
  const r = (kernel.length - 1) / 2;
  for (let y = 0; y < h; y++) {
    const o = y * w;
    for (let x = 0; x < w; x++) dst[o + x] = kernel[r] * src[o + x];
    for (let k = 1; k <= r; k++) {
      const up = Math.max(0, y - k) * w;
      const down = Math.min(h - 1, y + k) * w;
      const kv = kernel[r + k];
      for (let x = 0; x < w; x++) dst[o + x] += kv * (src[up + x] + src[down + x]);
    }
  }
}

/** One box blur along the rows for each of [radii], row by row. */
function boxH(src: Float32Array, dst: Float32Array, w: number, h: number, radii: number[]) {
  const last = w - 1;
  let from = new Float32Array(w);
  let to = new Float32Array(w);
  for (let y = 0; y < h; y++) {
    const o = y * w;
    for (let x = 0; x < w; x++) from[x] = src[o + x];
    for (const r of radii) {
      const inv = 1 / (2 * r + 1);
      let acc = (r + 1) * from[0];
      for (let i = 1; i <= r; i++) acc += from[i > last ? last : i];
      for (let x = 0; x < w; x++) {
        to[x] = acc * inv;
        const add = x + r + 1;
        const rem = x - r;
        acc += from[add > last ? last : add] - from[rem < 0 ? 0 : rem];
      }
      [from, to] = [to, from];
    }
    for (let x = 0; x < w; x++) dst[o + x] = from[x];
  }
}

function boxV(src: Float32Array, dst: Float32Array, w: number, h: number, r: number, acc: Float64Array) {
  const inv = 1 / (2 * r + 1);
  const last = h - 1;
  for (let x = 0; x < w; x++) acc[x] = (r + 1) * src[x];
  for (let j = 1; j <= r; j++) {
    const so = (j > last ? last : j) * w;
    for (let x = 0; x < w; x++) acc[x] += src[so + x];
  }
  for (let y = 0; y < h; y++) {
    const o = y * w;
    const add = (y + r + 1 > last ? last : y + r + 1) * w;
    const rem = (y - r < 0 ? 0 : y - r) * w;
    for (let x = 0; x < w; x++) {
      dst[o + x] = acc[x] * inv;
      acc[x] += src[add + x] - src[rem + x];
    }
  }
}

/** The smallest value within [r] pixels each way (a square). */
export function minFilter(src: Float32Array, w: number, h: number, r: number): Float32Array {
  if (r <= 0) return new Float32Array(src);
  const tmp = scratch.take(src.length);
  const out = new Float32Array(src.length);
  minH(src, tmp, w, h, r);
  minV(tmp, out, w, h, r);
  scratch.give(tmp);
  return out;
}

/** van Herk's minimum: in blocks of the window's size, running minima from both ends; every window is the end of one and the start of the next. */
function minH(src: Float32Array, dst: Float32Array, w: number, h: number, r: number) {
  const k = 2 * r + 1;
  const n = Math.ceil((w + 2 * r) / k) * k;
  const v = new Float32Array(n).fill(Infinity);
  const g = new Float32Array(n);
  const b = new Float32Array(n);
  for (let y = 0; y < h; y++) {
    const o = y * w;
    for (let i = 0; i < w; i++) v[i + r] = src[o + i];
    for (let s = 0; s < n; s += k) {
      g[s] = v[s];
      for (let i = s + 1; i < s + k; i++) g[i] = v[i] < g[i - 1] ? v[i] : g[i - 1];
      b[s + k - 1] = v[s + k - 1];
      for (let i = s + k - 2; i >= s; i--) b[i] = v[i] < b[i + 1] ? v[i] : b[i + 1];
    }
    for (let i = 0; i < w; i++) dst[o + i] = b[i] < g[i + 2 * r] ? b[i] : g[i + 2 * r];
  }
}

/** The same down the columns, whole rows at a time (a column at a time misses the processor's cache on every pixel). */
function minV(src: Float32Array, dst: Float32Array, w: number, h: number, r: number) {
  const k = 2 * r + 1;
  // tail: for each row of a block, the minimum from it to the block's end; run: from the next block's start to the row reached
  const tail = scratch.take(k * w);
  const run = new Float32Array(w);
  for (let s = 0; s < h; s += k) {
    // Windows that start in the block of rows s - r .. s + r belong to the rows s .. s + k - 1
    for (let i = k - 1; i >= 0; i--) {
      const y = s - r + i;
      const o = y * w;
      const t = i * w;
      const known = y >= 0 && y < h;
      if (i === k - 1) for (let x = 0; x < w; x++) tail[t + x] = known ? src[o + x] : Infinity;
      else if (!known) for (let x = 0; x < w; x++) tail[t + x] = tail[t + w + x];
      else for (let x = 0; x < w; x++) tail[t + x] = src[o + x] < tail[t + w + x] ? src[o + x] : tail[t + w + x];
    }
    run.fill(Infinity);
    for (let i = 0; i < k && s + i < h; i++) {
      const next = s + r + i; // the window's last row
      if (i > 0 && next < h) for (let x = 0; x < w; x++) if (src[next * w + x] < run[x]) run[x] = src[next * w + x];
      const o = (s + i) * w;
      const t = i * w;
      for (let x = 0; x < w; x++) dst[o + x] = tail[t + x] < run[x] ? tail[t + x] : run[x];
    }
  }
  scratch.give(tail);
}

// ---- Running Stage 1 analysis off the page's thread ----

class RetouchWorker {
  private readonly worker = new Worker(new URL('../../worker/retouch.worker.ts', import.meta.url), { type: 'module' });
  private nextId = 1;
  private readonly pending = new Map<number, { resolve: (v: unknown) => void; reject: (e: Error) => void }>();

  constructor() {
    this.worker.onmessage = (ev: MessageEvent<{ id: number; result?: unknown; error?: string }>) => {
      const p = this.pending.get(ev.data.id);
      if (!p) return;
      this.pending.delete(ev.data.id);
      if (ev.data.error === undefined) p.resolve(ev.data.result ?? null);
      else p.reject(new Error(ev.data.error));
    };
    this.worker.onerror = () => {
      broken = true;
      for (const p of this.pending.values()) p.reject(new Error('retouch worker failed'));
      this.pending.clear();
    };
  }

  analyze(preview: PreviewImage, skin: SkinMask): Promise<PortraitBasis | null> {
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve: resolve as (v: unknown) => void, reject });
      this.worker.postMessage({ op: 'analyze', id, preview, skin });
    });
  }

  build(preview: PreviewImage, skin: SkinMask, weights: number | PortraitWeights): Promise<RetouchMap | null> {
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve: resolve as (v: unknown) => void, reject });
      this.worker.postMessage({ op: 'build', id, preview, skin, weights });
    });
  }
}

let worker: RetouchWorker | null = null;
let broken = false;

/** Computes [PortraitBasis] in the background worker (once per photo), so slider drags compose in < 5 ms. */
export function portraitBasis(preview: PreviewImage, skin: SkinMask): Promise<PortraitBasis | null> {
  if (!broken && typeof Worker !== 'undefined') {
    try {
      worker ??= new RetouchWorker();
      return worker.analyze(preview, skin).catch(() => analyzePortrait(preview, skin));
    } catch {
      broken = true;
    }
  }
  return Promise.resolve().then(() => analyzePortrait(preview, skin));
}

/** One-shot [buildRetouchMap] in the worker (used by Auto batch export). */
export function retouchMap(preview: PreviewImage, skin: SkinMask, weights: number | PortraitWeights): Promise<RetouchMap | null> {
  if (!broken && typeof Worker !== 'undefined') {
    try {
      worker ??= new RetouchWorker();
      return worker.build(preview, skin, weights).catch(() => buildRetouchMap(preview, skin, weights));
    } catch {
      broken = true;
    }
  }
  return Promise.resolve().then(() => buildRetouchMap(preview, skin, weights));
}

/** The shader's `uSkinFix` for legacy Portrait retouch [strength] 0..100 with [map]. */
export function skinFixOf(strength: number, map: RetouchMap | null): number {
  if (!map || strength <= 0 || map.strength <= 0) return 0;
  return Math.min(2.5, strength / map.strength);
}

/** Whether any of Pro's modular Portrait retouch sliders is set (else only the master `portraitRetouch` counts). */
export function hasModularRetouch(p: DevelopParams): boolean {
  return (
    (p.retouchBlemishes ?? 0) > 0 ||
    (p.retouchSkinEven ?? 0) > 0 ||
    (p.retouchRedness ?? 0) > 0 ||
    (p.retouchUnderEye ?? 0) > 0 ||
    (p.retouchLines ?? 0) > 0 ||
    (p.retouchShine ?? 0) > 0
  );
}

/**
 * The shader's `uSkinFix` for [p] with [map]: 1.0 when modular weights are baked into [map]; with the master slider
 * only, the map is made at max(master, strongest mask layer) (its `strength`) and the master scales it, as before.
 */
export function skinFixForParams(p: DevelopParams, map: RetouchMap | null): number {
  if (!map || map.strength <= 0) return 0;
  if (!anyRetouchWeight(retouchWeightsOf(p))) return 0;
  if (hasModularRetouch(p)) return 1.0;
  return Math.min(2.5, (p.portraitRetouch ?? 0) / map.strength);
}
