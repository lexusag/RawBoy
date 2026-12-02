import type { SkinMask } from './SkinMask';

/**
 * Optional 512x512 per-face semantic parser (CelebAMask-HQ 19-class schema) run via ONNX Runtime Web (WASM).
 *
 * When `models/face_parsing.onnx` is present (exported via `tools/face_parsing/export_model.py`), every detected face
 * is cropped with generous padding, resized to 512x512, and parsed into hair/glasses/brows/eyes/lips/nose/skin/neck.
 * The resulting high-resolution face skin + neck probabilities cleanly override the coarse 256x256 MediaPipe mask
 * inside each face region — giving razor-sharp hairlines, glasses rims, beards, and lip borders.
 *
 * When the optional `.onnx` asset is absent, this module silently returns `null` and `SkinSegmenter` falls back to
 * MediaPipe + the 3-channel colour guided filter.
 */

const MODEL = 'models/face_parsing.onnx';
export const FACE_PARSE_SIZE = 512;
const MEAN = [0.485, 0.456, 0.406];
const STD = [0.229, 0.224, 0.225];

/** Canonical CelebAMask-HQ 19-class indices. */
export const FACE_CLASS = {
  background: 0,
  skin: 1,
  leftBrow: 2,
  rightBrow: 3,
  leftEye: 4,
  rightEye: 5,
  eyeglasses: 6,
  leftEar: 7,
  rightEar: 8,
  earring: 9,
  nose: 10,
  innerMouth: 11,
  upperLip: 12,
  lowerLip: 13,
  neck: 14,
  necklace: 15,
  cloth: 16,
  hair: 17,
  hat: 18,
} as const;

export interface FaceCropBox {
  x0: number;
  y0: number;
  size: number;
}

export interface ParsedFaceMasks {
  width: number;
  height: number;
  /** Face skin probability (skin + nose + ears, excluding eyes/brows/glasses/lips/hair). */
  faceSkin: Float32Array;
  /** Neck skin probability (class 14, excluding necklace/cloth/hair). */
  neckSkin: Float32Array;
}

type Ort = typeof import('onnxruntime-web/wasm');
let ort: Promise<Ort> | null = null;
let session: Promise<import('onnxruntime-web/wasm').InferenceSession | null> | null = null;
let unavailable = false;

function getSession(assetUrl: (path: string) => string): Promise<import('onnxruntime-web/wasm').InferenceSession | null> {
  if (unavailable) return Promise.resolve(null);
  return (session ??= (async () => {
    try {
      const url = assetUrl(MODEL);
      // Probe cheaply first so an absent optional model does not spam ONNX Runtime error logs.
      if (typeof fetch !== 'undefined') {
        const head = await fetch(url, { method: 'HEAD' });
        if (!head.ok) {
          unavailable = true;
          return null;
        }
      }
      const o = await (ort ??= import('onnxruntime-web/wasm'));
      o.env.wasm.numThreads = Math.max(1, Math.min(4, (navigator.hardwareConcurrency || 2) - 1));
      return await o.InferenceSession.create(url, {
        executionProviders: ['wasm'],
        graphOptimizationLevel: 'all',
      });
    } catch {
      unavailable = true;
      return null;
    }
  })());
}

/**
 * Computes a padded square crop box in pixel coordinates around a detected 478-point face mesh.
 * Padding of ~2.1x face span captures hairline, forehead, ears, glasses frames, and upper neck.
 */
export function faceCropFromLandmarks(mesh: Float32Array, w: number, h: number): FaceCropBox | null {
  if (mesh.length < 4) return null;
  let minX = Infinity;
  let maxX = -Infinity;
  let minY = Infinity;
  let maxY = -Infinity;
  for (let i = 0; i < mesh.length; i += 2) {
    const x = mesh[i] * w;
    const y = mesh[i + 1] * h;
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
  }
  const span = Math.max(maxX - minX, maxY - minY);
  if (!(span > 8)) return null;
  const cx = (minX + maxX) * 0.5;
  // Bias slightly upward so high foreheads and hairlines stay well inside the crop.
  const cy = (minY + maxY) * 0.5 - span * 0.08;
  const size = Math.min(Math.max(w, h), Math.max(64, Math.round(span * 2.15)));
  const x0 = Math.max(0, Math.min(w - size, Math.round(cx - size * 0.5)));
  const y0 = Math.max(0, Math.min(h - size, Math.round(cy - size * 0.5)));
  const clampedSize = Math.max(16, Math.min(size, w - x0, h - y0));
  return { x0, y0, size: clampedSize };
}

/**
 * Converts a CelebAMask-HQ `[1, C, H, W]` CHW logits tensor into clean `faceSkin` and `neckSkin` probability maps.
 * Keeps strictly skin (1), nose (10), and ears (7, 8) in `faceSkin` and neck (14) in `neckSkin`, while aggressively
 * suppressing eyeglasses (6), eyes (4, 5), brows (2, 3), lips/mouth (11-13), hair (17), hat (18), and clothing (16).
 */
export function logitsToFaceSkinMask(logits: Float32Array, numClasses: number, width: number, height: number): ParsedFaceMasks {
  const n = width * height;
  const faceSkin = new Float32Array(n);
  const neckSkin = new Float32Array(n);
  if (numClasses < 15 || logits.length < numClasses * n) return { width, height, faceSkin, neckSkin };

  for (let i = 0; i < n; i++) {
    let maxV = -Infinity;
    for (let c = 0; c < numClasses; c++) {
      const v = logits[c * n + i];
      if (v > maxV) maxV = v;
    }
    let sumExp = 0;
    let faceExp = 0;
    let neckExp = 0;
    let exclExp = 0;
    for (let c = 0; c < numClasses; c++) {
      const e = Math.exp(logits[c * n + i] - maxV);
      sumExp += e;
      if (c === FACE_CLASS.skin || c === FACE_CLASS.nose || c === FACE_CLASS.leftEar || c === FACE_CLASS.rightEar) {
        faceExp += e;
      } else if (c === FACE_CLASS.neck) {
        neckExp += e;
      } else if (
        c === FACE_CLASS.leftBrow ||
        c === FACE_CLASS.rightBrow ||
        c === FACE_CLASS.leftEye ||
        c === FACE_CLASS.rightEye ||
        c === FACE_CLASS.eyeglasses ||
        c === FACE_CLASS.earring ||
        c === FACE_CLASS.innerMouth ||
        c === FACE_CLASS.upperLip ||
        c === FACE_CLASS.lowerLip ||
        c === FACE_CLASS.necklace ||
        c === FACE_CLASS.cloth ||
        c === FACE_CLASS.hair ||
        c === FACE_CLASS.hat
      ) {
        exclExp += e;
      }
    }
    const inv = sumExp > 0 ? 1 / sumExp : 0;
    const pFace = faceExp * inv;
    const pNeck = neckExp * inv;
    const pExcl = exclExp * inv;
    // Slight margin against partial-coverage glasses rims / lashes / stray hair strands.
    const guard = Math.max(0, 1 - pExcl * 1.15);
    faceSkin[i] = Math.min(1, Math.max(0, pFace * guard));
    neckSkin[i] = Math.min(1, Math.max(0, pNeck * guard));
  }
  return { width, height, faceSkin, neckSkin };
}

/**
 * Feathers a parsed per-face ROI back into the full-image `face` and `skin` masks.
 * Inside the core of the crop (82% width), the 512x512 parser completely replaces coarse MediaPipe predictions;
 * along the outer 9% margin it blends smoothly with a cosine ramp so there is never a rectangular seam.
 */
export function mergeParsedFace(
  faceOut: Float32Array,
  skinOut: Float32Array,
  crop: FaceCropBox,
  parsed: ParsedFaceMasks,
  w: number,
  h: number,
) {
  const { x0, y0, size } = crop;
  const pw = parsed.width;
  const ph = parsed.height;
  const margin = Math.max(2, size * 0.09);

  const sampleBilinear = (src: Float32Array, fx: number, fy: number): number => {
    const cx = Math.min(pw - 1, Math.max(0, fx));
    const cy = Math.min(ph - 1, Math.max(0, fy));
    const ix = Math.min(pw - 2, Math.max(0, Math.trunc(cx)));
    const iy = Math.min(ph - 2, Math.max(0, Math.trunc(cy)));
    const tx = cx - ix;
    const ty = cy - iy;
    const top = src[iy * pw + ix] * (1 - tx) + src[iy * pw + ix + 1] * tx;
    const bot = src[(iy + 1) * pw + ix] * (1 - tx) + src[(iy + 1) * pw + ix + 1] * tx;
    return top * (1 - ty) + bot * ty;
  };

  for (let dy = 0; dy < size; dy++) {
    const y = y0 + dy;
    if (y < 0 || y >= h) continue;
    const edgeY = Math.min(dy, size - 1 - dy);
    const wy = edgeY < margin ? 0.5 - 0.5 * Math.cos((Math.PI * edgeY) / margin) : 1;
    const fy = ((dy + 0.5) * ph) / size - 0.5;
    for (let dx = 0; dx < size; dx++) {
      const x = x0 + dx;
      if (x < 0 || x >= w) continue;
      const edgeX = Math.min(dx, size - 1 - dx);
      const wx = edgeX < margin ? 0.5 - 0.5 * Math.cos((Math.PI * edgeX) / margin) : 1;
      const blend = wx * wy;
      if (blend <= 0) continue;
      const fx = ((dx + 0.5) * pw) / size - 0.5;
      const fProb = sampleBilinear(parsed.faceSkin, fx, fy);
      const nProb = sampleBilinear(parsed.neckSkin, fx, fy);
      const sProb = Math.min(1, fProb + nProb);
      const idx = y * w + x;
      faceOut[idx] = faceOut[idx] * (1 - blend) + fProb * blend;
      skinOut[idx] = skinOut[idx] * (1 - blend) + sProb * blend;
    }
  }
}

/**
 * Runs the optional 512x512 face parser on every detected face in [bitmap] and refines [face] and [skin] in place.
 * Returns `true` if the model ran and refined at least one face, or `false` if unavailable / no faces.
 */
export async function refineFacesWithParser(
  bitmap: ImageData,
  faces: Float32Array[],
  faceMask: Float32Array,
  skinMask: Float32Array,
  assetUrl: (path: string) => string,
): Promise<boolean> {
  if (faces.length === 0) return false;
  const s = await getSession(assetUrl);
  if (!s) return false;
  const o = await (ort ??= import('onnxruntime-web/wasm'));
  const w = bitmap.width;
  const h = bitmap.height;
  const rgba = bitmap.data;
  let refinedAny = false;

  for (const mesh of faces) {
    const crop = faceCropFromLandmarks(mesh, w, h);
    if (!crop) continue;
    const chw = new Float32Array(3 * FACE_PARSE_SIZE * FACE_PARSE_SIZE);
    const plane = FACE_PARSE_SIZE * FACE_PARSE_SIZE;
    for (let y = 0; y < FACE_PARSE_SIZE; y++) {
      const sy = Math.min(h - 1, Math.max(0, crop.y0 + ((y + 0.5) * crop.size) / FACE_PARSE_SIZE - 0.5));
      const y0 = Math.min(h - 2, Math.max(0, Math.trunc(sy)));
      const ty = sy - y0;
      for (let x = 0; x < FACE_PARSE_SIZE; x++) {
        const sx = Math.min(w - 1, Math.max(0, crop.x0 + ((x + 0.5) * crop.size) / FACE_PARSE_SIZE - 0.5));
        const x0 = Math.min(w - 2, Math.max(0, Math.trunc(sx)));
        const tx = sx - x0;
        const dst = y * FACE_PARSE_SIZE + x;
        const i00 = (y0 * w + x0) * 4;
        const i10 = (y0 * w + x0 + 1) * 4;
        const i01 = ((y0 + 1) * w + x0) * 4;
        const i11 = ((y0 + 1) * w + x0 + 1) * 4;
        for (let c = 0; c < 3; c++) {
          const top = rgba[i00 + c] * (1 - tx) + rgba[i10 + c] * tx;
          const bot = rgba[i01 + c] * (1 - tx) + rgba[i11 + c] * tx;
          const v = (top * (1 - ty) + bot * ty) / 255;
          chw[c * plane + dst] = (v - MEAN[c]) / STD[c];
        }
      }
    }
    const input = new o.Tensor('float32', chw, [1, 3, FACE_PARSE_SIZE, FACE_PARSE_SIZE]);
    try {
      const outputs = await s.run({ [s.inputNames[0]]: input });
      const out = outputs[s.outputNames[0]];
      const dims = out.dims;
      const numClasses = dims.length === 4 ? dims[1] : 19;
      const oh = dims[dims.length - 2];
      const ow = dims[dims.length - 1];
      const parsed = logitsToFaceSkinMask(out.data as Float32Array, numClasses, ow, oh);
      out.dispose();
      mergeParsedFace(faceMask, skinMask, crop, parsed, w, h);
      refinedAny = true;
    } finally {
      input.dispose();
    }
  }
  return refinedAny;
}

export type FaceParserSkinMask = SkinMask;
