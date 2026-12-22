import { floatToHalf, halfToFloat } from '../util/half';
import { onnxThreads } from '../util/windowsApp';
import { aiHost, hasAiHost, type AiDenoiseRun } from './AiHost';

/**
 * AI denoise for RawBoy Web: the RawNIND Linear Rec.2020 U-Net (CC-BY-4.0 weights, FP16-stored weights with FP32
 * compute, 15 MB) run by ONNX Runtime Web (WebGPU preferred, WASM fallback) in `worker/denoise.worker.ts`. The Windows app
 * runs it itself (`AiHost`), with a port of [denoiseTiled]: windows/crates/rawboy-ai/src/denoise.rs, keep it in step.
 *
 * It runs on a region's pixels after RawBoy's wavelet (Luma/Colour) denoise (alone, on the raw decode, it looked bad):
 * the 100% view's detail tile or an export tile, each fetched with the wavelet's and `AI_DENOISE_MARGIN` more source
 * pixels. The result is blended with the wavelet output by Strength and developed with the shader's own chroma stages
 * (uDenoisePre), so Strength 0 is exactly the render without AI.
 *
 * The output is a fixed per-channel affine function of the network's raw output (`AI_DENOISE_OUT_SCALE` / `_BIAS`):
 * no per-call gain matching, so the result at a pixel doesn't depend on how the image was cut into tiles.
 */

export const AI_DENOISE_MODEL_FILE = 'models/rawnind_linear_fp16.onnx';
export const AI_DENOISE_TILE = 512;
/** Pixels thrown away at a tile's inner edges: the network's padding shows up to ~80 px in (measured < 0.03% at 64). */
export const AI_DENOISE_BORDER = 64;
/** Linear cross-fade between neighbouring tiles, after their discarded borders. */
export const AI_DENOISE_RAMP = 32;
/** Least overlap between neighbouring tiles: both borders plus the cross-fade. */
export const AI_DENOISE_OVERLAP = 2 * AI_DENOISE_BORDER + AI_DENOISE_RAMP;
/** Source pixels a region needs around it so the AI result inside it is the same as the whole image's. */
export const AI_DENOISE_MARGIN = 96;
/**
 * The exported network's output is a linear function of its input times a large negative constant (about -3.2e9,
 * with a small per-channel offset): measured per channel by least squares on low-passed 512 px tiles of two GFX 50S II
 * RAFs at 0.5x and 2x exposure (spread 0.6-1.5% between tiles) and on a black frame (the offset). Keep in step with
 * AiDenoiser.swift and tools/ai_denoise/README.md.
 */
export const AI_DENOISE_OUT_SCALE: readonly [number, number, number] = [-3.15272e9, -3.16258e9, -3.18667e9];
export const AI_DENOISE_OUT_BIAS: readonly [number, number, number] = [-2.93917e5, -2.67516e5, -1.36206e5];

/** What ran the network: the page's WebGPU or WASM, the Windows app's graphics card or processor. */
export type AiProvider = 'webgpu' | 'wasm' | 'directml' | 'cpu';

export interface AiDenoiseProgress {
  done: number;
  total: number;
  provider: AiProvider | 'loading';
}

export interface AiDenoiseResult {
  pixels: Uint16Array;
  elapsedMs: number;
  provider: AiProvider;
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

/**
 * 1D weights across a tile of length [valid]: an inner edge ([inLeft]/[inRight], a neighbour overlaps there) gets
 * weight 0 for its first [border] px, then a linear ramp over [ramp] px; the image's own edges keep weight 1.
 */
export function tileWeights1D(
  valid: number,
  inLeft: boolean,
  inRight: boolean,
  border = AI_DENOISE_BORDER,
  ramp = AI_DENOISE_RAMP,
): Float32Array {
  const w = new Float32Array(valid);
  for (let i = 0; i < valid; i++) {
    let v = 1;
    if (inLeft) v = Math.min(v, Math.max(0, (i - border + 0.5) / ramp));
    if (inRight) v = Math.min(v, Math.max(0, (valid - 1 - i - border + 0.5) / ramp));
    w[i] = v;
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

/** Blends the original and the 100%-AI half-float linear RGB buffers by [strength] (0..100). */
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

/** One network call: planar RGB float32 [3, tile, tile] in, the network's raw output in the same layout. */
export type AiTileRunner = (input: Float32Array, tile: number) => Promise<Float32Array>;

/**
 * Tiled denoise of [pixels] (half-float linear Rec.2020 RGB, [width] x [height]) with [runTile]; reflect padding past
 * the region's edges, inner tile borders discarded and cross-faded. [isCancelled] is polled before each tile.
 */
export async function denoiseTiled(
  pixels: Uint16Array,
  width: number,
  height: number,
  runTile: AiTileRunner,
  onTile?: (done: number, total: number) => void,
  isCancelled?: () => boolean,
  tile = AI_DENOISE_TILE,
): Promise<Uint16Array> {
  const xs = tileStarts(width, tile);
  const ys = tileStarts(height, tile);
  const total = xs.length * ys.length;
  const nPx = width * height;
  const src = new Float32Array(nPx * 3);
  for (let i = 0; i < nPx * 3; i++) {
    const v = halfToFloat(pixels[i]);
    src[i] = Number.isFinite(v) && v > 0 ? v : 0;
  }
  const tilePx = tile * tile;
  const inBuf = new Float32Array(3 * tilePx);
  const acc = new Float32Array(nPx * 3);
  const wAcc = new Float32Array(nPx);
  const [s0, s1, s2] = AI_DENOISE_OUT_SCALE;
  const [b0, b1, b2] = AI_DENOISE_OUT_BIAS;
  let done = 0;
  for (let iy = 0; iy < ys.length; iy++) {
    const y0 = ys[iy];
    const validH = Math.min(tile, height - y0);
    const wy = tileWeights1D(validH, iy > 0, iy < ys.length - 1);
    for (let ix = 0; ix < xs.length; ix++) {
      if (isCancelled?.()) throw new Error('cancelled');
      const x0 = xs[ix];
      const validW = Math.min(tile, width - x0);
      const wx = tileWeights1D(validW, ix > 0, ix < xs.length - 1);
      for (let ty = 0; ty < tile; ty++) {
        const sy = y0 + (ty < validH ? ty : reflectIndex(ty, validH));
        for (let tx = 0; tx < tile; tx++) {
          const sx = x0 + (tx < validW ? tx : reflectIndex(tx, validW));
          const si = (sy * width + sx) * 3;
          const ti = ty * tile + tx;
          inBuf[ti] = src[si];
          inBuf[tilePx + ti] = src[si + 1];
          inBuf[2 * tilePx + ti] = src[si + 2];
        }
      }
      const out = await runTile(inBuf, tile);
      for (let ty = 0; ty < validH; ty++) {
        const wRow = wy[ty];
        if (wRow === 0) continue;
        const tRow = ty * tile;
        for (let tx = 0; tx < validW; tx++) {
          const w = wRow * wx[tx];
          if (w === 0) continue;
          const di = (y0 + ty) * width + x0 + tx;
          const ti = tRow + tx;
          acc[di * 3] += ((out[ti] - b0) / s0) * w;
          acc[di * 3 + 1] += ((out[tilePx + ti] - b1) / s1) * w;
          acc[di * 3 + 2] += ((out[2 * tilePx + ti] - b2) / s2) * w;
          wAcc[di] += w;
        }
      }
      onTile?.(++done, total);
    }
  }
  const outHalf = new Uint16Array(nPx * 3);
  for (let i = 0; i < nPx; i++) {
    const inv = wAcc[i] > 0 ? 1 / wAcc[i] : 0;
    for (let c = 0; c < 3; c++) {
      const v = wAcc[i] > 0 ? acc[i * 3 + c] * inv : src[i * 3 + c];
      outHalf[i * 3 + c] = floatToHalf(Math.min(65504, Math.max(0, v)));
    }
  }
  return outHalf;
}

// ── Worker-side ONNX Runtime execution ───────────────────────────────────────────────────────────────────────────────

// The JSPI build (WebAssembly stack switching) carries the WebGPU provider in an 18 MB WASM; the asyncify build of the
// same is 27 MB, over Cloudflare Pages' 25 MiB per-file limit, so the site can't serve it. [aiDenoiseFast] checks JSPI.
type Ort = typeof import('onnxruntime-web/jspi');
type Session = import('onnxruntime-web/jspi').InferenceSession;

/** How long the ONNX session and worker stay warm after the last denoise finishes before releasing RAM. */
export const AI_DENOISE_IDLE_MS = 30_000;

let ortPromise: Promise<Ort> | null = null;
let sessionPromise: Promise<{ ort: Ort; session: Session; provider: 'webgpu' | 'wasm' }> | null = null;
let activeRuns = 0;
let sessionIdleTimer: ReturnType<typeof setTimeout> | null = null;

function cancelSessionIdleTimer() {
  if (sessionIdleTimer != null) {
    clearTimeout(sessionIdleTimer);
    sessionIdleTimer = null;
  }
}

function scheduleSessionIdleRelease() {
  cancelSessionIdleTimer();
  if (activeRuns > 0 || sessionPromise == null) return;
  sessionIdleTimer = setTimeout(() => {
    sessionIdleTimer = null;
    if (activeRuns === 0) void releaseAiDenoiseSession();
  }, AI_DENOISE_IDLE_MS);
}

/** Releases the cached ONNX Runtime session (WebGPU/WASM buffers); reloaded on the next call. */
export async function releaseAiDenoiseSession(): Promise<void> {
  cancelSessionIdleTimer();
  const pending = sessionPromise;
  sessionPromise = null;
  if (!pending) return;
  try {
    const { session } = await pending;
    await session.release();
  } catch {
    // Session failed to initialise or was already released.
  }
}

function getSession(baseUrl: string) {
  return (sessionPromise ??= (async () => {
    const ort = await (ortPromise ??= import('onnxruntime-web/jspi'));
    ort.env.wasm.numThreads = onnxThreads();
    const url = new URL(AI_DENOISE_MODEL_FILE, baseUrl).href;
    if (typeof navigator !== 'undefined' && 'gpu' in navigator) {
      try {
        const session = await ort.InferenceSession.create(url, { executionProviders: ['webgpu'], graphOptimizationLevel: 'all' });
        return { ort, session, provider: 'webgpu' as const };
      } catch (e) {
        console.warn('AI denoise: WebGPU unavailable, falling back to WASM:', e);
      }
    }
    const session = await ort.InferenceSession.create(url, { executionProviders: ['wasm'], graphOptimizationLevel: 'all' });
    return { ort, session, provider: 'wasm' as const };
  })().catch((e) => {
    sessionPromise = null;
    throw e;
  }));
}

/** Runs the tiled network on the current thread (inside `worker/denoise.worker.ts`). */
export async function denoiseHere(
  pixels: Uint16Array,
  width: number,
  height: number,
  baseUrl: string,
  onProgress?: (p: AiDenoiseProgress) => void,
  isCancelled?: () => boolean,
): Promise<AiDenoiseResult> {
  cancelSessionIdleTimer();
  activeRuns++;
  try {
    const t0 = performance.now();
    const total = tileStarts(width).length * tileStarts(height).length;
    onProgress?.({ done: 0, total, provider: 'loading' });
    const { ort, session, provider } = await getSession(baseUrl);
    if (isCancelled?.()) throw new Error('cancelled');
    onProgress?.({ done: 0, total, provider });
    const inputName = session.inputNames[0];
    const outputName = session.outputNames[0];
    const runTile: AiTileRunner = async (input, tile) => {
      const tensor = new ort.Tensor('float32', input, [1, 3, tile, tile]);
      const outputs = await session.run({ [inputName]: tensor });
      const out = outputs[outputName];
      const data = (await out.getData()) as Float32Array;
      tensor.dispose();
      out.dispose();
      return data;
    };
    const out = await denoiseTiled(pixels, width, height, runTile, (done) => onProgress?.({ done, total, provider }), isCancelled);
    return { pixels: out, elapsedMs: Math.round(performance.now() - t0), provider, tiles: total };
  } finally {
    activeRuns = Math.max(0, activeRuns - 1);
    scheduleSessionIdleRelease();
  }
}

let gpuCheck: Promise<boolean> | null = null;

/** ONNX Runtime's JSPI build needs WebAssembly stack switching (WebAssembly.Suspending: Chrome/Edge 137+). */
export function aiDenoiseSupported(): boolean {
  return typeof (WebAssembly as unknown as { Suspending?: unknown }).Suspending === 'function';
}

/** Whether AI denoise runs at a usable speed: with a graphics card in the Windows app, else with JSPI and WebGPU; cached. */
export function aiDenoiseFast(): Promise<boolean> {
  return (gpuCheck ??= (async () => {
    try {
      const app = await (await aiHost())?.ready;
      if (app) return app.graphics;
      if (!aiDenoiseSupported()) return false;
      const gpu = (navigator as Navigator & { gpu?: { requestAdapter(): Promise<unknown> } }).gpu;
      return gpu != null && (await gpu.requestAdapter()) != null;
    } catch {
      return false;
    }
  })());
}

// ── Main-thread Worker Client ────────────────────────────────────────────────────────────────────────────────────────

type WorkerOut =
  | { id: number; type: 'progress'; done: number; total: number; provider: 'webgpu' | 'wasm' | 'loading' }
  | { id: number; type: 'done'; pixels: Uint16Array; elapsedMs: number; provider: 'webgpu' | 'wasm'; tiles: number }
  | { id: number; type: 'error'; error: string }
  | { type: 'released' };

interface PendingJob {
  resolve: (r: AiDenoiseResult) => void;
  reject: (e: Error) => void;
  onProgress?: (p: AiDenoiseProgress) => void;
}

class DenoiseWorkerClient {
  private readonly worker: Worker;
  private nextId = 1;
  private readonly pending = new Map<number, PendingJob>();
  private idleTimer: ReturnType<typeof setTimeout> | null = null;
  private terminateTimer: ReturnType<typeof setTimeout> | null = null;
  private closing = false;

  constructor() {
    this.worker = new Worker(new URL('../../worker/denoise.worker.ts', import.meta.url), { type: 'module' });
    this.worker.onmessage = (ev: MessageEvent<WorkerOut>) => {
      const msg = ev.data;
      if (msg.type === 'released') {
        this.finishTerminate();
        return;
      }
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
      this.scheduleIdleRelease();
    };
    this.worker.onerror = (ev) => {
      const err = new Error(ev.message || 'AI denoise worker failed');
      for (const job of this.pending.values()) job.reject(err);
      this.pending.clear();
      this.clearIdleTimer();
      this.closing = true;
      if (client === this) client = null;
      this.finishTerminate();
    };
  }

  private clearIdleTimer() {
    if (this.idleTimer != null) {
      clearTimeout(this.idleTimer);
      this.idleTimer = null;
    }
  }

  private scheduleIdleRelease() {
    if (this.pending.size > 0 || this.closing) return;
    this.clearIdleTimer();
    this.idleTimer = setTimeout(() => this.releaseNow(), AI_DENOISE_IDLE_MS);
  }

  /** Asks the worker to release its ONNX/WebGPU session, then terminates it to return WASM linear memory to the OS. */
  releaseNow() {
    this.clearIdleTimer();
    if (this.pending.size > 0 || this.closing) return;
    this.closing = true;
    if (client === this) client = null;
    this.worker.postMessage({ type: 'release' });
    this.terminateTimer = setTimeout(() => this.finishTerminate(), 5_000);
  }

  private finishTerminate() {
    if (this.terminateTimer != null) {
      clearTimeout(this.terminateTimer);
      this.terminateTimer = null;
    }
    this.worker.terminate();
  }

  run(pixels: Uint16Array, width: number, height: number, onProgress?: (p: AiDenoiseProgress) => void): AiDenoiseRun {
    this.clearIdleTimer();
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
      this.scheduleIdleRelease();
    };
    return { promise, cancel };
  }
}

let client: DenoiseWorkerClient | null = null;

function getClient(): DenoiseWorkerClient | null {
  if (typeof Worker === 'undefined') return null;
  return (client ??= new DenoiseWorkerClient());
}

/** Runs RawNIND AI denoise off the main thread, in the Windows app or in the page's worker; returns a cancelable handle. */
export function runAiDenoise(pixels: Uint16Array, width: number, height: number, onProgress?: (p: AiDenoiseProgress) => void): AiDenoiseRun {
  if (!hasAiHost()) return runAiDenoiseInPage(pixels, width, height, onProgress);
  let run: AiDenoiseRun | null = null;
  let cancelled = false;
  const promise = (async () => {
    const host = await aiHost();
    if (cancelled) throw new Error('cancelled');
    if (host) {
      try {
        return await (run = host.denoise(pixels, width, height, onProgress)).promise;
      } catch (e) {
        if (cancelled) throw e;
        console.warn('AI denoise: the app failed, the page does it:', e);
      }
    }
    return (run = runAiDenoiseInPage(pixels, width, height, onProgress)).promise;
  })();
  return { promise, cancel: () => { cancelled = true; run?.cancel(); } };
}

/** With ONNX Runtime Web, in the dedicated denoise worker. */
export function runAiDenoiseInPage(pixels: Uint16Array, width: number, height: number, onProgress?: (p: AiDenoiseProgress) => void): AiDenoiseRun {
  const c = getClient();
  if (c) return c.run(pixels, width, height, onProgress);
  let cancelled = false;
  const baseUrl = typeof document !== 'undefined' ? document.baseURI : '';
  const promise = denoiseHere(pixels, width, height, baseUrl, onProgress, () => cancelled);
  return { promise, cancel: () => { cancelled = true; } };
}
