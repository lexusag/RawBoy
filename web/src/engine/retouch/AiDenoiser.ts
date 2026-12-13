import { floatToHalf, halfToFloat } from '../util/half';

/**
 * Prototype AI denoise engine for RawBoy Web: runs one of three pretrained ONNX models (RawNIND Linear Rec.2020,
 * NAFNet-SIDD width-32, or DRUNet Color) via ONNX Runtime Web (WebGPU with WASM fallback) in a dedicated worker
 * (`worker/denoise.worker.ts`). Operates directly on RawBoy's linear Rec.2020 half-float RGB buffers (fit preview
 * and 100% zoom detail tiles) so every camera sensor (Bayer, X-Trans, DNG/ProRAW) takes the same path.
 */

export type AiDenoiseModel = 'normal' | 'rawnind' | 'nafnet' | 'drunet';
export type AiModelId = Exclude<AiDenoiseModel, 'normal'>;

export interface AiModelSpec {
  id: AiModelId;
  label: string;
  file: string;
  tile: number;
  overlap: number;
  domain: 'linear-rec2020' | 'srgb-gamma';
  hasSigma: boolean;
  hint: string;
}

export const AI_MODELS: Record<AiModelId, AiModelSpec> = {
  rawnind: {
    id: 'rawnind',
    label: 'RawNIND',
    file: 'models/denoise/rawnind_linear.onnx',
    tile: 512,
    overlap: 48,
    domain: 'linear-rec2020',
    hasSigma: false,
    hint: 'UtNet2 Linear Rec.2020 (30 MB) — native linear RAW denoiser',
  },
  nafnet: {
    id: 'nafnet',
    label: 'NAFNet',
    file: 'models/denoise/nafnet_sidd.onnx',
    tile: 768,
    overlap: 64,
    domain: 'srgb-gamma',
    hasSigma: false,
    hint: 'NAFNet-SIDD w32 (112 MB, MIT) — sRGB real-noise denoiser',
  },
  drunet: {
    id: 'drunet',
    label: 'DRUNet',
    file: 'models/denoise/drunet_color.onnx',
    tile: 512,
    overlap: 48,
    domain: 'srgb-gamma',
    hasSigma: true,
    hint: 'DRUNet Color (125 MB) — noise-level (σ) conditioned U-Net',
  },
};

export interface AiDenoiseProgress {
  done: number;
  total: number;
  provider: 'webgpu' | 'wasm' | 'loading';
}

export interface AiDenoiseResult {
  pixels: Uint16Array;
  elapsedMs: number;
  provider: 'webgpu' | 'wasm';
  tiles: number;
}

/** Evenly spaced tile start coordinates covering [0, size) with tiles of [tile] px and at least [overlap] px overlap. */
export function tileStarts(size: number, tile: number, overlap: number): number[] {
  if (size <= tile) return [0];
  const stride = Math.max(1, tile - overlap);
  const count = Math.max(2, Math.ceil((size - overlap) / stride) + 1);
  const span = size - tile;
  const starts: number[] = [];
  for (let i = 0; i < count; i++) {
    starts.push(Math.round((i * span) / (count - 1)));
  }
  return starts;
}

/** 1D feather weight across a tile of length [valid] with optional left/right overlap ramps of [overlap] px. */
export function feather1D(valid: number, overlap: number, rampLeft: boolean, rampRight: boolean): Float32Array {
  const w = new Float32Array(valid);
  w.fill(1);
  const r = Math.min(overlap, Math.floor(valid / 2));
  if (r <= 0) return w;
  if (rampLeft) {
    for (let i = 0; i < r; i++) w[i] *= (i + 0.5) / r;
  }
  if (rampRight) {
    for (let i = 0; i < r; i++) w[valid - 1 - i] *= (i + 0.5) / r;
  }
  return w;
}

/** Reflect index into [0, size - 1]. */
export function reflectIndex(i: number, size: number): number {
  if (size <= 1) return 0;
  let idx = i;
  while (idx < 0 || idx >= size) {
    if (idx < 0) idx = -idx;
    if (idx >= size) idx = 2 * size - 2 - idx;
  }
  return idx;
}

/** sRGB OETF (linear [0, 1] -> gamma [0, 1]). */
export function linearToSrgb(x: number): number {
  const c = x <= 0 ? 0 : x >= 1 ? 1 : x;
  return c <= 0.0031308 ? c * 12.92 : 1.055 * Math.pow(c, 1 / 2.4) - 0.055;
}

/** Inverse sRGB EOTF (gamma [0, 1] -> linear [0, 1]). */
export function srgbToLinear(x: number): number {
  const c = x <= 0 ? 0 : x >= 1 ? 1 : x;
  return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
}

/**
 * Exposure gain that lifts dark linear RAW midtones toward middle grey (0.18) for sRGB-trained models (NAFNet/DRUNet)
 * without blowing out already well-exposed photos. Clamped to [1, 16].
 */
export function computeAutoGain(rgb: Float32Array): number {
  const n = rgb.length / 3;
  if (n === 0) return 1;
  // Subsample for speed (~16k pixels is plenty).
  const step = Math.max(1, Math.floor(n / 16384));
  let logSum = 0;
  let count = 0;
  for (let i = 0; i < n; i += step) {
    const r = Math.max(rgb[i * 3], 0);
    const g = Math.max(rgb[i * 3 + 1], 0);
    const b = Math.max(rgb[i * 3 + 2], 0);
    const y = 0.2627 * r + 0.678 * g + 0.0593 * b;
    if (y > 1e-4 && y < 0.95) {
      logSum += Math.log(y);
      count++;
    }
  }
  if (count === 0) return 1;
  const geoMean = Math.exp(logSum / count);
  return Math.min(16, Math.max(1, 0.18 / geoMean));
}

/** Blends original and 100%-AI half-float linear RGB buffers by [strength] (0..100). */
export function blendHalfRgb(orig: Uint16Array, ai: Uint16Array, strength: number): Uint16Array {
  const t = Math.min(1, Math.max(0, strength / 100));
  if (t <= 0) return orig;
  if (t >= 1) return ai;
  const out = new Uint16Array(orig.length);
  const inv = 1 - t;
  for (let i = 0; i < orig.length; i++) {
    out[i] = floatToHalf(halfToFloat(orig[i]) * inv + halfToFloat(ai[i]) * t);
  }
  return out;
}

const smoothstep = (e0: number, e1: number, x: number) => {
  const t = Math.min(1, Math.max(0, (x - e0) / (e1 - e0)));
  return t * t * (3 - 2 * t);
};

// ── Worker-side / direct ONNX Runtime execution ──────────────────────────────────────────────────────────────────────

type Ort = typeof import('onnxruntime-web/webgpu');
type Session = import('onnxruntime-web/webgpu').InferenceSession;

let ortPromise: Promise<Ort> | null = null;
let loadedModel: { id: AiModelId; session: Session; provider: 'webgpu' | 'wasm' } | null = null;

async function getSession(
  model: AiModelId,
  baseUrl: string,
): Promise<{ ort: Ort; session: Session; provider: 'webgpu' | 'wasm' }> {
  const ort = await (ortPromise ??= import('onnxruntime-web/webgpu'));
  if (loadedModel && loadedModel.id === model) {
    return { ort, session: loadedModel.session, provider: loadedModel.provider };
  }
  if (loadedModel) {
    await loadedModel.session.release().catch(() => undefined);
    loadedModel = null;
  }
  ort.env.wasm.numThreads = Math.max(1, Math.min(4, (navigator.hardwareConcurrency || 2) - 1));
  const url = new URL(AI_MODELS[model].file, baseUrl).href;

  // Prefer WebGPU when available; fall back cleanly to WASM.
  const hasWebGpu = typeof navigator !== 'undefined' && 'gpu' in navigator;
  if (hasWebGpu) {
    try {
      const session = await ort.InferenceSession.create(url, {
        executionProviders: ['webgpu'],
        graphOptimizationLevel: 'all',
      });
      loadedModel = { id: model, session, provider: 'webgpu' };
      return { ort, session, provider: 'webgpu' };
    } catch (e) {
      console.warn(`AI denoise (${model}): WebGPU failed, falling back to WASM:`, e);
    }
  }
  const session = await ort.InferenceSession.create(url, {
    executionProviders: ['wasm'],
    graphOptimizationLevel: 'all',
  });
  loadedModel = { id: model, session, provider: 'wasm' };
  return { ort, session, provider: 'wasm' };
}

/**
 * Runs tiled ONNX denoising on the current thread (used inside `worker/denoise.worker.ts` and tests).
 * [isCancelled] is polled before each tile so switching models or panning aborts promptly.
 */
export async function denoiseHere(
  pixels: Uint16Array,
  width: number,
  height: number,
  model: AiModelId,
  sigma: number,
  baseUrl: string,
  onProgress?: (p: AiDenoiseProgress) => void,
  isCancelled?: () => boolean,
  exposureEv?: number,
): Promise<AiDenoiseResult> {
  const t0 = performance.now();
  const spec = AI_MODELS[model];
  const xs = tileStarts(width, spec.tile, spec.overlap);
  const ys = tileStarts(height, spec.tile, spec.overlap);
  const totalTiles = xs.length * ys.length;
  onProgress?.({ done: 0, total: totalTiles, provider: 'loading' });

  const { ort, session, provider } = await getSession(model, baseUrl);
  if (isCancelled?.()) throw new Error('cancelled');

  // Unpack half-float linear Rec.2020 into float32.
  const nPx = width * height;
  const srcLin = new Float32Array(nPx * 3);
  for (let i = 0; i < nPx * 3; i++) {
    const v = halfToFloat(pixels[i]);
    srcLin[i] = Number.isFinite(v) && v > 0 ? v : 0;
  }

  // Use the photo's actual exposure EV when given so 100% zoom tiles of dark shadows don't get over-boosted +4 stops.
  const gain =
    spec.domain === 'srgb-gamma'
      ? exposureEv != null && Number.isFinite(exposureEv)
        ? Math.min(16, Math.max(0.5, Math.pow(2, exposureEv)))
        : computeAutoGain(srcLin)
      : 1;
  const tile = spec.tile;
  const tilePx = tile * tile;
  const inCh = spec.hasSigma ? 4 : 3;
  const inBuf = new Float32Array(inCh * tilePx);
  if (spec.hasSigma) {
    inBuf.fill(Math.min(100, Math.max(1, sigma)) / 255, 3 * tilePx, 4 * tilePx);
  }

  const acc = new Float32Array(nPx * 3);
  const wAcc = new Float32Array(nPx);
  const inputName = session.inputNames[0];
  const outputName = session.outputNames[0];

  let done = 0;
  onProgress?.({ done: 0, total: totalTiles, provider });

  for (let iy = 0; iy < ys.length; iy++) {
    const y0 = ys[iy];
    const validH = Math.min(tile, height - y0);
    const wy = feather1D(validH, spec.overlap, iy > 0, iy < ys.length - 1);

    for (let ix = 0; ix < xs.length; ix++) {
      if (isCancelled?.()) throw new Error('cancelled');
      const x0 = xs[ix];
      const validW = Math.min(tile, width - x0);
      const wx = feather1D(validW, spec.overlap, ix > 0, ix < xs.length - 1);

      // Fill NCHW tile buffer (with reflect padding if image < tile).
      for (let ty = 0; ty < tile; ty++) {
        const sy = y0 + (ty < validH ? ty : reflectIndex(ty, validH));
        const rowOff = ty * tile;
        for (let tx = 0; tx < tile; tx++) {
          const sx = x0 + (tx < validW ? tx : reflectIndex(tx, validW));
          const si = (sy * width + sx) * 3;
          const ti = rowOff + tx;
          if (spec.domain === 'linear-rec2020') {
            inBuf[ti] = srcLin[si];
            inBuf[tilePx + ti] = srcLin[si + 1];
            inBuf[2 * tilePx + ti] = srcLin[si + 2];
          } else {
            inBuf[ti] = linearToSrgb(srcLin[si] * gain);
            inBuf[tilePx + ti] = linearToSrgb(srcLin[si + 1] * gain);
            inBuf[2 * tilePx + ti] = linearToSrgb(srcLin[si + 2] * gain);
          }
        }
      }

      const inputTensor = new ort.Tensor('float32', inBuf, [1, inCh, tile, tile]);
      const outputs = await session.run({ [inputName]: inputTensor });
      const outTensor = outputs[outputName];
      const outData = outTensor.data as Float32Array;

      // Accumulate feathered tile into full buffer.
      for (let ty = 0; ty < validH; ty++) {
        const wRow = wy[ty];
        const sy = y0 + ty;
        const tRow = ty * tile;
        for (let tx = 0; tx < validW; tx++) {
          const w = wRow * wx[tx];
          const di = sy * width + (x0 + tx);
          const ti = tRow + tx;
          const r = outData[ti];
          const g = outData[tilePx + ti];
          const b = outData[2 * tilePx + ti];
          if (spec.domain === 'linear-rec2020') {
            // RawNIND UtNet2 outputs at an arbitrary signed learned scale; keep raw signed values until global gain match.
            acc[di * 3] += r * w;
            acc[di * 3 + 1] += g * w;
            acc[di * 3 + 2] += b * w;
          } else {
            acc[di * 3] += (srgbToLinear(r) / gain) * w;
            acc[di * 3 + 1] += (srgbToLinear(g) / gain) * w;
            acc[di * 3 + 2] += (srgbToLinear(b) / gain) * w;
          }
          wAcc[di] += w;
        }
      }

      inputTensor.dispose();
      outTensor.dispose();
      done++;
      onProgress?.({ done, total: totalTiles, provider });
    }
  }

  // Normalize weights.
  for (let i = 0; i < nPx; i++) {
    const inv = wAcc[i] > 0 ? 1 / wAcc[i] : 1;
    acc[i * 3] *= inv;
    acc[i * 3 + 1] *= inv;
    acc[i * 3 + 2] *= inv;
  }

  // Model-specific post-processing:
  // - RawNIND UtNet2 outputs at an arbitrary signed learned scalar gain (can be ~-5e8) -> match global mean to input.
  // - sRGB-gamma models clip above 1/gain -> smoothly preserve original linear highlights near/above clip.
  const outHalf = new Uint16Array(nPx * 3);
  if (spec.domain === 'linear-rec2020') {
    let inSum = 0;
    let outSum = 0;
    for (let i = 0; i < nPx * 3; i++) {
      inSum += srcLin[i];
      outSum += acc[i];
    }
    const scale = Math.abs(outSum) > 1e-12 ? inSum / outSum : 1;
    for (let i = 0; i < nPx * 3; i++) outHalf[i] = floatToHalf(Math.max(0, acc[i] * scale));
  } else {
    for (let i = 0; i < nPx; i++) {
      const r0 = srcLin[i * 3];
      const g0 = srcLin[i * 3 + 1];
      const b0 = srcLin[i * 3 + 2];
      const peak = Math.max(r0, g0, b0) * gain;
      const keepOrig = peak > 0.92 ? smoothstep(0.92, 1.0, peak) : 0;
      const keepAi = 1 - keepOrig;
      outHalf[i * 3] = floatToHalf(acc[i * 3] * keepAi + r0 * keepOrig);
      outHalf[i * 3 + 1] = floatToHalf(acc[i * 3 + 1] * keepAi + g0 * keepOrig);
      outHalf[i * 3 + 2] = floatToHalf(acc[i * 3 + 2] * keepAi + b0 * keepOrig);
    }
  }

  return {
    pixels: outHalf,
    elapsedMs: Math.round(performance.now() - t0),
    provider,
    tiles: totalTiles,
  };
}

// ── Main-thread Worker Client ────────────────────────────────────────────────────────────────────────────────────────

type WorkerOut =
  | { id: number; type: 'progress'; done: number; total: number; provider: 'webgpu' | 'wasm' | 'loading' }
  | { id: number; type: 'done'; pixels: Uint16Array; elapsedMs: number; provider: 'webgpu' | 'wasm'; tiles: number }
  | { id: number; type: 'error'; error: string };

interface PendingJob {
  resolve: (r: AiDenoiseResult) => void;
  reject: (e: Error) => void;
  onProgress?: (p: AiDenoiseProgress) => void;
}

class DenoiseWorkerClient {
  private readonly worker: Worker;
  private nextId = 1;
  private readonly pending = new Map<number, PendingJob>();

  constructor() {
    this.worker = new Worker(new URL('../../worker/denoise.worker.ts', import.meta.url), { type: 'module' });
    this.worker.onmessage = (ev: MessageEvent<WorkerOut>) => {
      const msg = ev.data;
      const job = this.pending.get(msg.id);
      if (!job) return;
      if (msg.type === 'progress') {
        job.onProgress?.({ done: msg.done, total: msg.total, provider: msg.provider });
        return;
      }
      this.pending.delete(msg.id);
      if (msg.type === 'done') {
        job.resolve({ pixels: msg.pixels, elapsedMs: msg.elapsedMs, provider: msg.provider, tiles: msg.tiles });
      } else {
        job.reject(new Error(msg.error));
      }
    };
    this.worker.onerror = (ev) => {
      const err = new Error(ev.message || 'AI denoise worker failed');
      for (const job of this.pending.values()) job.reject(err);
      this.pending.clear();
    };
  }

  run(
    pixels: Uint16Array,
    width: number,
    height: number,
    model: AiModelId,
    sigma: number,
    onProgress?: (p: AiDenoiseProgress) => void,
    exposureEv?: number,
  ): { promise: Promise<AiDenoiseResult>; cancel: () => void } {
    const id = this.nextId++;
    // Copy so the caller's original preview/detail buffer stays intact after transfer.
    const copy = pixels.slice();
    const baseUrl = typeof document !== 'undefined' ? document.baseURI : '';
    const promise = new Promise<AiDenoiseResult>((resolve, reject) => {
      this.pending.set(id, { resolve, reject, onProgress });
      this.worker.postMessage({ type: 'run', id, pixels: copy, width, height, model, sigma, exposureEv, baseUrl }, [copy.buffer]);
    });
    const cancel = () => {
      const job = this.pending.get(id);
      if (job) {
        this.pending.delete(id);
        job.reject(new Error('cancelled'));
      }
      this.worker.postMessage({ type: 'cancel', id });
    };
    return { promise, cancel };
  }
}

let client: DenoiseWorkerClient | null = null;

function getClient(): DenoiseWorkerClient | null {
  if (typeof Worker === 'undefined') return null;
  return (client ??= new DenoiseWorkerClient());
}

/** Runs AI denoise off the main thread in the dedicated denoise worker; returns a cancelable handle. */
export function runAiDenoise(
  pixels: Uint16Array,
  width: number,
  height: number,
  model: AiModelId,
  sigma: number,
  onProgress?: (p: AiDenoiseProgress) => void,
  exposureEv?: number,
): { promise: Promise<AiDenoiseResult>; cancel: () => void } {
  const c = getClient();
  if (c) return c.run(pixels, width, height, model, sigma, onProgress, exposureEv);
  let cancelled = false;
  const baseUrl = typeof document !== 'undefined' ? document.baseURI : '';
  const promise = denoiseHere(pixels, width, height, model, sigma, baseUrl, onProgress, () => cancelled, exposureEv);
  return { promise, cancel: () => { cancelled = true; } };
}
