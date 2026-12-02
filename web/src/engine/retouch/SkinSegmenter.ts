import { FaceLandmarker, FilesetResolver, ImageSegmenter } from '@mediapipe/tasks-vision';

type WasmFileset = Awaited<ReturnType<typeof FilesetResolver.forVisionTasks>>;
import type { PreviewImage } from '../gl/PreviewImage';
import { toDisplayImage } from './DisplayImage';
import { refineFacesWithParser } from './FaceParser';
import type { SkinMask } from './SkinMask';

/**
 * Finds skin with MediaPipe's selfie multiclass segmentation model (Apache 2.0), port of retouch/SkinSegmenter.kt:
 * categories 0 background, 1 hair, 2 body-skin, 3 face-skin, 4 clothes, 5 others. Same models as Android, run by
 * @mediapipe/tasks-vision (WASM, CPU delegate) in its own worker (worker/skin.worker.ts): about a second of CPU per
 * photo that froze the page, and RawBoy Auto decodes the next photo meanwhile. The main thread runs it only where
 * the worker can't start.
 */
const MODEL = 'models/selfie_multiclass_256x256.tflite';
const LANDMARK_MODEL = 'models/face_landmarker.task';
const BACKGROUND = 0;
const BODY_SKIN = 2;
const FACE_SKIN = 3;

// MediaPipe face mesh landmark indices for the features that must never be smoothed or "healed".
const RIGHT_EYE = [33, 7, 163, 144, 145, 153, 154, 155, 133, 246, 161, 160, 159, 158, 157, 173];
const LEFT_EYE = [263, 249, 390, 373, 374, 380, 381, 382, 362, 466, 388, 387, 386, 385, 384, 398];
const RIGHT_BROW = [46, 53, 52, 65, 55, 70, 63, 105, 66, 107];
const LEFT_BROW = [276, 283, 282, 295, 285, 300, 293, 334, 296, 336];
const LIPS = [61, 146, 91, 181, 84, 17, 314, 405, 321, 375, 291, 409, 270, 269, 267, 0, 37, 39, 40, 185];
const NOSTRILS = [64, 98, 97, 2, 326, 327, 294, 240, 460, 75, 305, 79, 309, 166, 392];

/** Feature outlines and how far to grow them (eye corners and tear ducts sit just outside the lid line). */
const FEATURES: [number[], number][] = [
  [RIGHT_EYE, 1.6], [LEFT_EYE, 1.6], [RIGHT_BROW, 1.25], [LEFT_BROW, 1.25], [LIPS, 1.2], [NOSTRILS, 1.35],
];

let fileset: Promise<WasmFileset> | null = null;
let segmenter: Promise<ImageSegmenter> | null = null;
let landmarker: Promise<FaceLandmarker> | null = null;
/** MediaPipe tasks aren't re-entrant: one segment() at a time. */
let queue: Promise<unknown> = Promise.resolve();

/** Base URL of the page's assets (models/, mediapipe/): the document's, or what the worker was given. */
let assetBase = typeof document !== 'undefined' ? document.baseURI : '';
const assetUrl = (path: string) => new URL(path, assetBase).href;

function vision(): Promise<WasmFileset> {
  return (fileset ??= FilesetResolver.forVisionTasks(assetUrl('mediapipe')));
}

/** Both models stay loaded after first use. */
function getSegmenter(): Promise<ImageSegmenter> {
  return (segmenter ??= vision().then((fs) =>
    ImageSegmenter.createFromOptions(fs, {
      baseOptions: { modelAssetPath: assetUrl(MODEL), delegate: 'CPU' },
      runningMode: 'IMAGE',
      outputConfidenceMasks: true,
      outputCategoryMask: false,
    }),
  ));
}

function getLandmarker(): Promise<FaceLandmarker> {
  return (landmarker ??= vision().then((fs) =>
    FaceLandmarker.createFromOptions(fs, {
      baseOptions: { modelAssetPath: assetUrl(LANDMARK_MODEL), delegate: 'CPU' },
      runningMode: 'IMAGE',
      numFaces: 4,
      minFaceDetectionConfidence: 0.3,
    }),
  ));
}

/** [image]: the small linear Rec.2020 copy of the photo; [fullWidth]/[fullHeight]: full-resolution size. */
export function segmentSkin(image: PreviewImage, fullWidth: number, fullHeight: number): Promise<SkinMask> {
  const worker = skinWorker();
  if (worker) {
    return worker.segment(image, fullWidth, fullHeight).catch((e: unknown) => {
      if (broken) return segmentHere(image, fullWidth, fullHeight);
      throw e;
    });
  }
  return segmentHere(image, fullWidth, fullHeight);
}

/** Segments on this thread (the skin worker's, or the page's when the worker can't start); [base]: assets' URL. */
export function segmentHere(image: PreviewImage, fullWidth: number, fullHeight: number, base?: string): Promise<SkinMask> {
  if (base) assetBase = base;
  const run = queue.then(() => segment(image, fullWidth, fullHeight));
  queue = run.catch(() => undefined);
  return run;
}

/** The skin worker and a promise-based call into it (calls run one at a time there, as segmentHere's queue). */
class SkinWorker {
  private readonly worker = new Worker(new URL('../../worker/skin.worker.ts', import.meta.url), { type: 'module' });
  private nextId = 1;
  private readonly pending = new Map<number, { resolve: (m: SkinMask) => void; reject: (e: Error) => void }>();

  constructor() {
    this.worker.onmessage = (ev: MessageEvent<{ id: number; mask?: SkinMask; error?: string }>) => {
      const p = this.pending.get(ev.data.id);
      if (!p) return;
      this.pending.delete(ev.data.id);
      if (ev.data.mask) p.resolve(ev.data.mask);
      else p.reject(new Error(ev.data.error));
    };
    this.worker.onerror = () => {
      // Failed to load: every waiting call (and later ones) falls back to the main thread.
      broken = true;
      for (const p of this.pending.values()) p.reject(new Error('skin worker failed'));
      this.pending.clear();
    };
  }

  segment(image: PreviewImage, fullWidth: number, fullHeight: number): Promise<SkinMask> {
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject });
      // A copy goes over: the caller keeps its image (the analysis's base).
      this.worker.postMessage({ id, image, fullWidth, fullHeight, base: document.baseURI });
    });
  }
}

let worker: SkinWorker | null = null;
let broken = false;
function skinWorker(): SkinWorker | null {
  if (broken || typeof Worker === 'undefined') return null;
  try {
    return (worker ??= new SkinWorker());
  } catch {
    broken = true;
    return null;
  }
}

async function segment(image: PreviewImage, fullWidth: number, fullHeight: number): Promise<SkinMask> {
  const t0 = performance.now();
  const w = image.width;
  const h = image.height;
  const { bitmap } = toDisplayImage(image);

  const skin = new Float32Array(w * h);
  const result = (await getSegmenter()).segment(bitmap);
  const masks = result.confidenceMasks;
  if (!masks) return empty(w, h);
  const read = (index: number): Float32Array => {
    const mask = masks[index];
    const out = mask.getAsFloat32Array().slice();
    return mask.width === w && mask.height === h ? out : resize(out, mask.width, mask.height, w, h);
  };
  const face = read(FACE_SKIN);
  const body = read(BODY_SKIN);
  const person = read(BACKGROUND).map((v) => Math.min(1, Math.max(0, 1 - v)));
  result.close();
  for (let i = 0; i < skin.length; i++) {
    skin[i] = Math.min(1, Math.max(0, face[i] + body[i]));
  }
  const tSeg = performance.now();

  // Detect face landmarks first so optional 512x512 per-face parsing can crop every face accurately.
  const { faces, keep } = await detectFacialFeatures(bitmap, w, h);
  const tLandmarks = performance.now();

  // Optional high-res 512x512 CelebAMask-HQ semantic face parser (hairlines, glasses, beards, lips).
  const parsed = await refineFacesWithParser(bitmap, faces, face, skin, assetUrl);
  const tParse = performance.now();

  // 3-channel RGB colour guided filter (He et al.): snaps mask boundaries to colour edges (hair, collars, glasses).
  const refined = guidedFilterColor(bitmap.data, skin, w, h, 4, 1e-3);
  if (keep) {
    for (let i = 0; i < refined.length; i++) refined[i] *= keep[i];
  }
  const tGuided = performance.now();

  let faceArea = 0;
  let skinArea = 0;
  for (let i = 0; i < refined.length; i++) {
    if (face[i] > 0.5) faceArea++;
    skinArea += refined[i];
  }
  console.debug(
    `skin: seg ${Math.round(tSeg - t0)} ms, landmarks ${Math.round(tLandmarks - tSeg)} ms, ` +
      `faceParser(${parsed ? 'on' : 'fallback'}) ${Math.round(tParse - tLandmarks)} ms, ` +
      `colorGuided ${Math.round(tGuided - tParse)} ms`,
  );

  // Smoothing scale from the face size: ~1.2% of the face diameter.
  const scale = fullWidth / w;
  const longEdge = Math.max(fullWidth, fullHeight);
  const faceDiameter = faceArea > 4 ? 2 * Math.sqrt(faceArea / Math.PI) * scale : 0;
  const sigma = Math.min(40, Math.max(3, faceArea > 4 ? 0.012 * faceDiameter : 0.002 * longEdge));
  return { width: w, height: h, data: refined, sigmaPx: sigma, hasSkin: skinArea > 0.002 * w * h, faceDiameterPx: faceDiameter, face, faces, person };
}

/**
 * Detects face landmarks and builds a soft feature-exclusion mask protecting eyes, brows, lips, and nostrils.
 * Returns the faces' landmarks (x, y pairs, fractions of the image) for Portrait retouch and per-face parsing.
 */
async function detectFacialFeatures(
  image: ImageData,
  w: number,
  h: number,
): Promise<{ faces: Float32Array[]; keep: Float32Array | null }> {
  const faces = (await getLandmarker()).detect(image).faceLandmarks;
  console.debug(`Face landmarker: ${faces.length} face(s); protecting eyes, brows, lips, nostrils`);
  if (faces.length === 0) return { faces: [], keep: null };
  const keep = new Float32Array(w * h).fill(1);
  for (const face of faces) {
    for (const [indices, grow] of FEATURES) {
      const xs = indices.map((i) => face[i].x * w);
      const ys = indices.map((i) => face[i].y * h);
      const cx = xs.reduce((a, b) => a + b, 0) / xs.length;
      const cy = ys.reduce((a, b) => a + b, 0) / ys.length;
      for (let i = 0; i < xs.length; i++) {
        xs[i] = cx + (xs[i] - cx) * grow;
        ys[i] = cy + (ys[i] - cy) * grow;
      }
      fillConvexHull(xs, ys, keep, w, h);
    }
  }
  // Soften the cut so smoothing fades out instead of stopping at a hard line.
  return {
    faces: faces.map((face) => Float32Array.from(face.flatMap((p) => [p.x, p.y]))),
    keep: box(keep, w, h, 1),
  };
}

/** Sets [keep] to 0 inside the convex hull of the points (monotone chain hull). */
function fillConvexHull(xs: number[], ys: number[], keep: Float32Array, w: number, h: number) {
  const pts = xs.map((_, i) => i).sort((a, b) => xs[a] - xs[b] || ys[a] - ys[b]);
  const cross = (o: number, a: number, b: number) => (xs[a] - xs[o]) * (ys[b] - ys[o]) - (ys[a] - ys[o]) * (xs[b] - xs[o]);
  const hull: number[] = [];
  for (const p of pts) {
    while (hull.length >= 2 && cross(hull[hull.length - 2], hull[hull.length - 1], p) <= 0) hull.pop();
    hull.push(p);
  }
  const lower = hull.length + 1;
  for (const p of [...pts].reverse()) {
    while (hull.length >= lower && cross(hull[hull.length - 2], hull[hull.length - 1], p) <= 0) hull.pop();
    hull.push(p);
  }
  hull.pop();
  if (hull.length < 3) return;
  const clampI = (v: number, hi: number) => Math.min(hi, Math.max(0, Math.trunc(v)));
  const minX = clampI(Math.min(...hull.map((i) => xs[i])), w - 1);
  const maxX = clampI(Math.max(...hull.map((i) => xs[i])), w - 1);
  const minY = clampI(Math.min(...hull.map((i) => ys[i])), h - 1);
  const maxY = clampI(Math.max(...hull.map((i) => ys[i])), h - 1);
  for (let y = minY; y <= maxY; y++) {
    for (let x = minX; x <= maxX; x++) {
      const px = x + 0.5;
      const py = y + 0.5;
      // Inside a convex polygon = on the same side of every edge (either winding).
      let pos = false;
      let neg = false;
      for (let k = 0; k < hull.length; k++) {
        const a = hull[k];
        const b = hull[(k + 1) % hull.length];
        const c = (xs[b] - xs[a]) * (py - ys[a]) - (ys[b] - ys[a]) * (px - xs[a]);
        if (c > 0) pos = true;
        else if (c < 0) neg = true;
      }
      if (!(pos && neg)) keep[y * w + x] = 0;
    }
  }
}

const empty = (w: number, h: number): SkinMask => ({ width: w, height: h, data: new Float32Array(w * h), sigmaPx: 3, hasSkin: false, faceDiameterPx: 0 });

function resize(src: Float32Array, sw: number, sh: number, dw: number, dh: number): Float32Array {
  const out = new Float32Array(dw * dh);
  const clamp = (v: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, v));
  for (let y = 0; y < dh; y++) {
    const fy = clamp(((y + 0.5) * sh) / dh - 0.5, 0, sh - 1);
    const y0 = Math.max(0, Math.min(Math.trunc(fy), sh - 2));
    const ty = fy - y0;
    for (let x = 0; x < dw; x++) {
      const fx = clamp(((x + 0.5) * sw) / dw - 0.5, 0, sw - 1);
      const x0 = Math.max(0, Math.min(Math.trunc(fx), sw - 2));
      const tx = fx - x0;
      const y1 = Math.min(y0 + 1, sh - 1);
      const x1 = Math.min(x0 + 1, sw - 1);
      const top = src[y0 * sw + x0] * (1 - tx) + src[y0 * sw + x1] * tx;
      const bottom = src[y1 * sw + x0] * (1 - tx) + src[y1 * sw + x1] * tx;
      out[y * dw + x] = top * (1 - ty) + bottom * ty;
    }
  }
  return out;
}

/**
 * 3-channel RGB colour guided filter (He et al. 2013): refines mask [p] using RGBA8 colour guide [rgba].
 * Solves the 3x3 symmetric positive-definite covariance system (Sigma + eps*I) a = cov(I, p) per pixel so
 * isoluminant colour boundaries (hairlines, red clothing, dark glasses rims, beards) stay razor-sharp.
 */
export function guidedFilterColor(
  rgba: Uint8ClampedArray,
  p: Float32Array,
  w: number,
  h: number,
  radius: number,
  eps: number,
): Float32Array {
  const n = w * h;
  const r = new Float32Array(n);
  const g = new Float32Array(n);
  const b = new Float32Array(n);
  const rp = new Float32Array(n);
  const gp = new Float32Array(n);
  const bp = new Float32Array(n);
  const rr = new Float32Array(n);
  const rg = new Float32Array(n);
  const rb = new Float32Array(n);
  const gg = new Float32Array(n);
  const gb = new Float32Array(n);
  const bb = new Float32Array(n);

  for (let i = 0; i < n; i++) {
    const rv = rgba[i * 4] / 255;
    const gv = rgba[i * 4 + 1] / 255;
    const bv = rgba[i * 4 + 2] / 255;
    const pv = p[i];
    r[i] = rv;
    g[i] = gv;
    b[i] = bv;
    rp[i] = rv * pv;
    gp[i] = gv * pv;
    bp[i] = bv * pv;
    rr[i] = rv * rv;
    rg[i] = rv * gv;
    rb[i] = rv * bv;
    gg[i] = gv * gv;
    gb[i] = gv * bv;
    bb[i] = bv * bv;
  }

  const mR = box(r, w, h, radius);
  const mG = box(g, w, h, radius);
  const mB = box(b, w, h, radius);
  const mP = box(p, w, h, radius);
  const mRP = box(rp, w, h, radius);
  const mGP = box(gp, w, h, radius);
  const mBP = box(bp, w, h, radius);
  const mRR = box(rr, w, h, radius);
  const mRG = box(rg, w, h, radius);
  const mRB = box(rb, w, h, radius);
  const mGG = box(gg, w, h, radius);
  const mGB = box(gb, w, h, radius);
  const mBB = box(bb, w, h, radius);

  const aR = new Float32Array(n);
  const aG = new Float32Array(n);
  const aB = new Float32Array(n);
  const bias = new Float32Array(n);

  for (let i = 0; i < n; i++) {
    const mr = mR[i], mg = mG[i], mb = mB[i], mp = mP[i];
    const sRR = mRR[i] - mr * mr + eps;
    const sRG = mRG[i] - mr * mg;
    const sRB = mRB[i] - mr * mb;
    const sGG = mGG[i] - mg * mg + eps;
    const sGB = mGB[i] - mg * mb;
    const sBB = mBB[i] - mb * mb + eps;

    // Adjugate of symmetric 3x3 matrix Sigma + eps*I
    const c00 = sGG * sBB - sGB * sGB;
    const c01 = sRB * sGB - sRG * sBB;
    const c02 = sRG * sGB - sRB * sGG;
    const c11 = sRR * sBB - sRB * sRB;
    const c12 = sRG * sRB - sRR * sGB;
    const c22 = sRR * sGG - sRG * sRG;
    const det = sRR * c00 + sRG * c01 + sRB * c02;
    const invDet = det > 1e-12 ? 1 / det : 0;

    const covR = mRP[i] - mr * mp;
    const covG = mGP[i] - mg * mp;
    const covB = mBP[i] - mb * mp;

    const ar = (c00 * covR + c01 * covG + c02 * covB) * invDet;
    const ag = (c01 * covR + c11 * covG + c12 * covB) * invDet;
    const ab = (c02 * covR + c12 * covG + c22 * covB) * invDet;
    aR[i] = ar;
    aG[i] = ag;
    aB[i] = ab;
    bias[i] = mp - ar * mr - ag * mg - ab * mb;
  }

  const maR = box(aR, w, h, radius);
  const maG = box(aG, w, h, radius);
  const maB = box(aB, w, h, radius);
  const mBias = box(bias, w, h, radius);

  const out = new Float32Array(n);
  for (let i = 0; i < n; i++) {
    out[i] = Math.min(1, Math.max(0, maR[i] * r[i] + maG[i] * g[i] + maB[i] * b[i] + mBias[i]));
  }
  return out;
}

/** Mean over a (2r+1)^2 window via an integral image, clamped at the borders. */
export function box(src: Float32Array, w: number, h: number, r: number): Float32Array {
  const sat = new Float64Array((w + 1) * (h + 1));
  for (let y = 0; y < h; y++) {
    let row = 0;
    for (let x = 0; x < w; x++) {
      row += src[y * w + x];
      sat[(y + 1) * (w + 1) + x + 1] = sat[y * (w + 1) + x + 1] + row;
    }
  }
  const out = new Float32Array(w * h);
  for (let y = 0; y < h; y++) {
    const y0 = Math.max(0, y - r);
    const y1 = Math.min(h, y + r + 1);
    for (let x = 0; x < w; x++) {
      const x0 = Math.max(0, x - r);
      const x1 = Math.min(w, x + r + 1);
      const sum = sat[y1 * (w + 1) + x1] - sat[y0 * (w + 1) + x1] - sat[y1 * (w + 1) + x0] + sat[y0 * (w + 1) + x0];
      out[y * w + x] = sum / ((y1 - y0) * (x1 - x0));
    }
  }
  return out;
}
