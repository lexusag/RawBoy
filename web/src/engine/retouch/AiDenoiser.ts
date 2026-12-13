import { floatToHalf, halfToFloat } from '../util/half';

/**
 * Production AI denoise engine for RawBoy Web: runs the RawNIND Linear Rec.2020 U-Net (CC-BY-4.0 weights, FP16
 * weights with FP32 compute, 15 MB) via ONNX Runtime Web (WebGPU preferred, WASM fallback) in `worker/denoise.worker.ts`.
 * Operates directly on linear Rec.2020 half-float RGB buffers (fit preview, 100% zoom detail tiles, and full-res export
 * tiles), stacked on top of RawBoy's WaveletDenoise pre-pass.
 */

export const AI_DENOISE_MODEL_FILE = 'models/rawnind_linear_fp16.onnx';
export const AI_DENOISE_TILE = 512;
export const AI_DENOISE_OVERLAP = 48;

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
export function tileStarts(size: number, tile = AI_DENOISE_TILE, overlap = AI_DENOISE_OVERLAP): number[] {
  if (size <= tile) return [0];
  const stride = Math.max(1, tile - overlap);
  const count = Math.max(2, Math.ceil((size - overlap) / stride) + 1);
  const span = size - tile;
  const starts: number[] = [];
  for (let i = 0; i < count; i++) starts.push(Math.round((i * span) / (count - 1)));
  return starts;
}

/** 1D feather weight across a tile of length [valid] with optional left/right overlap ramps of [overlap] px. */
export function feather1D(valid: number, overlap = AI_DENOISE_OVERLAP, rampLeft = false, rampRight = false): Float32Array {
  const w = new Float32Array(valid);
  w.fill(1);
  const r = Math.min(overlap, Math.floor(valid / 2));
  if (r <= 0) return w;
  if (rampLeft) for (let i = 0; i < r; i++) w[i] *= (i + 0.5) / r;
  if (rampRight) for (let i = 0; i < r; i++) w[valid - 1 - i] *= (i + 0.5) / r;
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

/** Blends original (or wavelet-denoised) and 100%-AI half-float linear RGB buffers by [strength] (0..100). */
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

// ── Worker-side / direct ONNX Runtime execution ──────────────────────────────────────────────────────────────────────

type Ort = typeof import('onnxruntime-web/webgpu');
type Session = import('onnxruntime-web/webgpu').InferenceSession;

let ortPromise: Promise<Ort> | null = null;
let sessionPromise: Promise<{ ort: Ort; session: Session; provider: 'webgpu' | 'wasm' }> | null = null;

function getSession(baseUrl: string) {
  return (sessionPromise ??= (async () => {
    const ort = await (ortPromise ??= import('onnxruntime-web/webgpu'));
    ort.env.wasm.numThreads = Math.max(1, Math.min(4, (navigator.hardwareConcurrency || 2) - 1));
    const url = new URL(AI_DENOISE_MODEL_FILE, baseUrl).href;

    if (typeof navigator !== 'undefined' && 'gpu' in navigator) {
      try {
        const session = await ort.InferenceSession.create(url, {
          executionProviders: ['webgpu'],
          graphOptimizationLevel: 'all',
        });
        return { ort, session, provider: 'webgpu' as const };
      } catch (e) {
        console.warn('AI denoise: WebGPU unavailable, falling back to WASM:', e);
      }
    }
    const session = await ort.InferenceSession.create(url, {
      executionProviders: ['wasm'],
      graphOptimizationLevel: 'all',
    });
    return { ort, session, provider: 'wasm' as const };
  })().catch((e) => {
    sessionPromise = null;
    throw e;
  }));
}

/**
 * Runs tiled RawNIND Linear Rec.2020 ONNX denoising on the current thread (used inside `worker/denoise.worker.ts`).
 * [isCancelled] is polled before each tile so panning or slider changes abort promptly.
 */
export async function denoiseHere(
  pixels: Uint16Array,
  width: number,
  height: number,
  baseUrl: string,
  onProgress?: (p: AiDenoiseProgress) => void,
  isCancelled?: () => boolean,
): Promise<AiDenoiseResult> {
  const t0 = performance.now();
  const xs = tileStarts(width);
  const ys = tileStarts(height);
  const totalTiles = xs.length * ys.length;
  onProgress?.({ done: 0, total: totalTiles, provider: 'loading' });

  const { ort, session, provider } = await getSession(baseUrl);
  if (isCancelled?.()) throw new Error('cancelled');

  const nPx = width * height;
  const srcLin = new Float32Array(nPx * 3);
  for (let i = 0; i < nPx * 3; i++) {
    const v = halfToFloat(pixels[i]);
    srcLin[i] = Number.isFinite(v) && v > 0 ? v : 0;
  }

  const tile = AI_DENOISE_TILE;
  const tilePx = tile * tile;
  const inBuf = new Float32Array(3 * tilePx);
  const acc = new Float32Array(nPx * 3);
  const wAcc = new Float32Array(nPx);
  const inputName = session.inputNames[0];
  const outputName = session.outputNames[0];

  let done = 0;
  onProgress?.({ done: 0, total: totalTiles, provider });

  for (let iy = 0; iy < ys.length; iy++) {
    const y0 = ys[iy];
    const validH = Math.min(tile, height - y0);
    const wy = feather1D(validH, AI_DENOISE_OVERLAP, iy > 0, iy < ys.length - 1);

    for (let ix = 0; ix < xs.length; ix++) {
      if (isCancelled?.()) throw new Error('cancelled');
      const x0 = xs[ix];
      const validW = Math.min(tile, width - x0);
      const wx = feather1D(validW, AI_DENOISE_OVERLAP, ix > 0, ix < xs.length - 1);

      for (let ty = 0; ty < tile; ty++) {
        const sy = y0 + (ty < validH ? ty : reflectIndex(ty, validH));
        const rowOff = ty * tile;
        for (let tx = 0; tx < tile; tx++) {
          const sx = x0 + (tx < validW ? tx : reflectIndex(tx, validW));
          const si = (sy * width + sx) * 3;
          const ti = rowOff + tx;
          inBuf[ti] = srcLin[si];
          inBuf[tilePx + ti] = srcLin[si + 1];
          inBuf[2 * tilePx + ti] = srcLin[si + 2];
        }
      }

      const inputTensor = new ort.Tensor('float32', inBuf, [1, 3, tile, tile]);
      const outputs = await session.run({ [inputName]: inputTensor });
      const outTensor = outputs[outputName];
      const outData = outTensor.data as Float32Array;

      // RawNIND UtNet2 outputs at an arbitrary signed learned scale; keep signed values until global gain match.
      for (let ty = 0; ty < validH; ty++) {
        const wRow = wy[ty];
        const sy = y0 + ty;
        const tRow = ty * tile;
        for (let tx = 0; tx < validW; tx++) {
          const w = wRow * wx[tx];
          const di = sy * width + (x0 + tx);
          const ti = tRow + tx;
          acc[di * 3] += outData[ti] * w;
          acc[di * 3 + 1] += outData[tilePx + ti] * w;
          acc[di * 3 + 2] += outData[2 * tilePx + ti] * w;
          wAcc[di] += w;
        }
      }

      inputTensor.dispose();
      outTensor.dispose();
      done++;
      onProgress?.({ done, total: totalTiles, provider });
    }
  }

  for (let i = 0; i < nPx; i++) {
    const inv = wAcc[i] > 0 ? 1 / wAcc[i] : 1;
    acc[i * 3] *= inv;
    acc[i * 3 + 1] *= inv;
    acc[i * 3 + 2] *= inv;
  }

  let inSum = 0;
  let outSum = 0;
  for (let i = 0; i < nPx * 3; i++) {
    inSum += srcLin[i];
    outSum += acc[i];
  }
  const scale = Math.abs(outSum) > 1e-12 ? inSum / outSum : 1;
  const outHalf = new Uint16Array(nPx * 3);
  for (let i = 0; i < nPx * 3; i++) outHalf[i] = floatToHalf(Math.max(0, acc[i] * scale));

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
    onProgress?: (p: AiDenoiseProgress) => void,
  ): { promise: Promise<AiDenoiseResult>; cancel: () => void } {
    const id = this.nextId++;
    const copy = pixels.slice();
    const baseUrl = typeof document !== 'undefined' ? document.baseURI : '';
    const promise = new Promise<AiDenoiseResult>((resolve, reject) => {
      this.pending.set(id, { resolve, reject, onProgress });
      this.worker.postMessage({ type: 'run', id, pixels: copy, width, height, baseUrl }, [copy.buffer]);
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

/** Runs RawNIND AI denoise off the main thread in the dedicated denoise worker; returns a cancelable handle. */
export function runAiDenoise(
  pixels: Uint16Array,
  width: number,
  height: number,
  onProgress?: (p: AiDenoiseProgress) => void,
): { promise: Promise<AiDenoiseResult>; cancel: () => void } {
  const c = getClient();
  if (c) return c.run(pixels, width, height, onProgress);
  let cancelled = false;
  const baseUrl = typeof document !== 'undefined' ? document.baseURI : '';
  const promise = denoiseHere(pixels, width, height, baseUrl, onProgress, () => cancelled);
  return { promise, cancel: () => { cancelled = true; } };
}
