import { RawImage } from '../engine/raw/RawImage';
import { RawWorker, type Decoder } from '../engine/raw/RawWorker';
import type { Platform } from '../platform/platform';
import type { OpenResult } from '../worker/protocol';
import { NativeDecoder } from './NativeDecoder';

export interface Comparison {
  /** What the two decoders gave differently; empty when nothing. */
  different: string[];
  /** Milliseconds from the file on disk to the photo's preview. */
  native: number;
  wasm: number;
}

/** The largest tile that is compared, from the middle of the photo. */
const TILE = 2048;

/** Decodes the photo at [path] with the native engine and with WebAssembly, and compares everything the page gets. */
export async function compareDecoders(platform: Platform, path: string): Promise<Comparison> {
  const worker = new RawWorker();
  const decoder = new NativeDecoder(worker);
  await Promise.all([worker.ready, decoder.ready]);
  const native = await everything(platform, path, decoder);
  if (native.handle >= 0) throw new Error('The native engine did not decode it');
  const wasm = await everything(platform, path, worker);
  const different = Object.keys(wasm.parts).filter((k) => !same(native.parts[k], wasm.parts[k]));
  return { different, native: Math.round(native.ms), wasm: Math.round(wasm.ms) };
}

async function everything(platform: Platform, path: string, decoder: Decoder) {
  const file = await platform.file(path);
  let opened!: OpenResult;
  // Notes what the decoder answered, which RawImage keeps only a part of.
  const noting: Decoder = {
    ready: decoder.ready,
    call: async <T>(...args: Parameters<Decoder['call']>) => {
      const answer = await decoder.call<T>(...args);
      if (args[0].op === 'open') opened = answer as OpenResult;
      return answer;
    },
    openPath: async (...args) => {
      const answer = await decoder.openPath?.(...args);
      if (answer) opened = answer;
      return answer ?? null;
    },
  };
  const t0 = performance.now();
  const image = await RawImage.open(file, 0, false, noting);
  try {
    const preview = await image.createPreview(2560);
    const ms = performance.now() - t0;
    const [width, height] = [Math.min(TILE, image.width), Math.min(TILE, image.height)];
    const { handle, ...details } = opened;
    const parts: Record<string, unknown> = {
      ...details,
      preview: preview.pixels,
      halo: (await image.createPreview(512, true)).pixels,
      tile: await image.copyTile({ x: (image.width - width) >> 1, y: (image.height - height) >> 1, width, height }),
      noise: await image.measureNoise(),
    };
    return { handle, parts, ms };
  } finally {
    image.close();
  }
}

/** Equal down to the last bit; NaN equals NaN. */
export function same(a: unknown, b: unknown): boolean {
  if (Object.is(a, b)) return true;
  if (typeof a !== 'object' || typeof b !== 'object' || !a || !b) return false;
  if (ArrayBuffer.isView(a) && ArrayBuffer.isView(b)) {
    const [x, y] = [a, b] as unknown as ArrayLike<number>[];
    if (a.constructor !== b.constructor || x.length !== y.length) return false;
    for (let i = 0; i < x.length; i++) if (!Object.is(x[i], y[i])) return false;
    return true;
  }
  const keys = new Set([...Object.keys(a), ...Object.keys(b)]);
  return [...keys].every((k) => same(a[k as never], b[k as never]));
}
