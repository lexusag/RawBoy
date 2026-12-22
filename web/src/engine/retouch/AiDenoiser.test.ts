import { describe, expect, it, vi } from 'vitest';
import { floatToHalf, halfToFloat } from '../util/half';
import {
  AI_DENOISE_IDLE_MS,
  AI_DENOISE_MARGIN,
  AI_DENOISE_OUT_BIAS,
  AI_DENOISE_OUT_SCALE,
  AI_DENOISE_OVERLAP,
  blendHalfRgb,
  denoiseTiled,
  reflectIndex,
  runAiDenoise,
  tileStarts,
  tileWeights1D,
  type AiTileRunner,
} from './AiDenoiser';

/** Stands in for the network: a 5x5 box blur, written out in the network's raw scale and offset. */
const fakeNet: AiTileRunner = async (input, tile) => {
  const n = tile * tile;
  const out = new Float32Array(3 * n);
  for (let c = 0; c < 3; c++) {
    for (let y = 0; y < tile; y++) {
      for (let x = 0; x < tile; x++) {
        let sum = 0;
        let count = 0;
        for (let dy = -2; dy <= 2; dy++) {
          for (let dx = -2; dx <= 2; dx++) {
            const yy = y + dy;
            const xx = x + dx;
            if (yy < 0 || xx < 0 || yy >= tile || xx >= tile) continue;
            sum += input[c * n + yy * tile + xx];
            count++;
          }
        }
        out[c * n + y * tile + x] = (sum / count) * AI_DENOISE_OUT_SCALE[c] + AI_DENOISE_OUT_BIAS[c];
      }
    }
  }
  return out;
};

function noiseImage(w: number, h: number): Uint16Array {
  const px = new Uint16Array(w * h * 3);
  let seed = 7;
  for (let i = 0; i < px.length; i++) {
    seed = (seed * 1103515245 + 12345) >>> 0;
    px[i] = floatToHalf(0.05 + 0.1 * (i % 3) + (seed / 2 ** 32) * 0.02);
  }
  return px;
}

describe('AiDenoiser', () => {
  it('tileStarts covers the full span with at least the overlap between tiles', () => {
    expect(tileStarts(400)).toEqual([0]);
    expect(tileStarts(512)).toEqual([0]);
    for (const size of [513, 1000, 1365, 2048, 2560]) {
      const starts = tileStarts(size);
      expect(starts[0]).toBe(0);
      expect(starts[starts.length - 1] + 512).toBe(size);
      for (let i = 1; i < starts.length; i++) expect(starts[i - 1] + 512 - starts[i]).toBeGreaterThanOrEqual(AI_DENOISE_OVERLAP);
    }
  });

  it('tileWeights1D drops inner borders, ramps, and keeps image edges', () => {
    const w = tileWeights1D(512, true, true);
    expect(w[0]).toBe(0);
    expect(w[63]).toBe(0);
    expect(w[64]).toBeGreaterThan(0);
    expect(w[96]).toBe(1);
    expect(w[511]).toBe(0);
    const edge = tileWeights1D(512, false, false);
    expect(edge[0]).toBe(1);
    expect(edge[511]).toBe(1);
  });

  it('reflectIndex stays in bounds for small images', () => {
    expect(reflectIndex(0, 1)).toBe(0);
    expect(reflectIndex(5, 1)).toBe(0);
    expect(reflectIndex(-1, 4)).toBe(1);
    expect(reflectIndex(4, 4)).toBe(2);
    expect(reflectIndex(5, 4)).toBe(1);
  });

  it('undoes the network scale and offset exactly', async () => {
    const w = 64;
    const h = 48;
    const flat = new Uint16Array(w * h * 3).fill(floatToHalf(0.18));
    const out = await denoiseTiled(flat, w, h, fakeNet);
    for (let i = 0; i < out.length; i++) expect(halfToFloat(out[i])).toBeCloseTo(0.18, 3);
  });

  // Two real-size runs on the CPU: 2.5-5 s on CI's runners, so the default limit of 5 s failed it now and then.
  it('gives a region with its margin the same pixels as the whole image (tiling-invariant)', { timeout: 30_000 }, async () => {
    const W = 1300;
    const H = 900;
    const img = noiseImage(W, H);
    const whole = await denoiseTiled(img, W, H, fakeNet);
    // A region like an export tile or the 100% view, fetched with AI_DENOISE_MARGIN around it.
    const rx = 410;
    const ry = 230;
    const rw = 600;
    const rh = 400;
    const m = AI_DENOISE_MARGIN;
    const sw = rw + 2 * m;
    const sh = rh + 2 * m;
    const sub = new Uint16Array(sw * sh * 3);
    for (let y = 0; y < sh; y++) {
      sub.set(img.subarray(((ry - m + y) * W + rx - m) * 3, ((ry - m + y) * W + rx - m + sw) * 3), y * sw * 3);
    }
    const part = await denoiseTiled(sub, sw, sh, fakeNet);
    let maxDiff = 0;
    for (let y = 0; y < rh; y++) {
      for (let x = 0; x < rw * 3; x++) {
        const a = halfToFloat(whole[((ry + y) * W + rx) * 3 + x]);
        const b = halfToFloat(part[((m + y) * sw + m) * 3 + x]);
        maxDiff = Math.max(maxDiff, Math.abs(a - b));
      }
    }
    expect(maxDiff).toBeLessThan(1e-3);
  });

  it('blendHalfRgb interpolates linearly and returns the original at 0', () => {
    const a = new Uint16Array([floatToHalf(0.2), floatToHalf(0.4), floatToHalf(0.6)]);
    const b = new Uint16Array([floatToHalf(0.8), floatToHalf(0.4), floatToHalf(0.0)]);
    expect(blendHalfRgb(a, b, 0)).toBe(a);
    expect(blendHalfRgb(a, b, 100)).toBe(b);
    const mid = blendHalfRgb(a, b, 50);
    expect(halfToFloat(mid[0])).toBeCloseTo(0.5, 2);
    expect(halfToFloat(mid[1])).toBeCloseTo(0.4, 2);
    expect(halfToFloat(mid[2])).toBeCloseTo(0.3, 2);
  });

  it('releases and terminates the worker after idle and respawns it on the next call', async () => {
    vi.useFakeTimers();
    const workers: FakeWorker[] = [];
    class FakeWorker {
      onmessage: ((ev: MessageEvent) => void) | null = null;
      onerror: ((ev: ErrorEvent) => void) | null = null;
      posted: unknown[] = [];
      terminated = false;
      constructor() {
        workers.push(this);
      }
      postMessage(msg: { type: string; id?: number; pixels?: Uint16Array }) {
        this.posted.push(msg);
        if (msg.type === 'run') {
          this.onmessage?.({
            data: { id: msg.id, type: 'done', pixels: msg.pixels, elapsedMs: 1, provider: 'webgpu', tiles: 1 },
          } as MessageEvent);
        } else if (msg.type === 'release') {
          this.onmessage?.({ data: { type: 'released' } } as MessageEvent);
        }
      }
      terminate() {
        this.terminated = true;
      }
    }
    vi.stubGlobal('Worker', FakeWorker);
    try {
      const px = new Uint16Array(3);
      await runAiDenoise(px, 1, 1).promise;
      expect(workers).toHaveLength(1);
      expect(workers[0].terminated).toBe(false);

      // A second call before the idle timeout reuses the warm worker.
      vi.advanceTimersByTime(AI_DENOISE_IDLE_MS - 1000);
      await runAiDenoise(px, 1, 1).promise;
      expect(workers).toHaveLength(1);
      expect(workers[0].terminated).toBe(false);

      // After the idle timeout, the worker is asked to release and terminated.
      vi.advanceTimersByTime(AI_DENOISE_IDLE_MS);
      expect(workers[0].posted.some((m) => (m as { type: string }).type === 'release')).toBe(true);
      expect(workers[0].terminated).toBe(true);

      // A subsequent call spawns a fresh worker.
      await runAiDenoise(px, 1, 1).promise;
      expect(workers).toHaveLength(2);
      expect(workers[1].terminated).toBe(false);
    } finally {
      vi.advanceTimersByTime(AI_DENOISE_IDLE_MS);
      vi.unstubAllGlobals();
      vi.useRealTimers();
    }
  });
});
