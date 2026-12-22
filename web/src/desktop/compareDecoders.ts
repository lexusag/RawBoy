import { RawImage } from '../engine/raw/RawImage';
import { RawWorker, type Decoder } from '../engine/raw/RawWorker';
import type { Platform } from '../platform/platform';
import type { SkinMask } from '../engine/retouch/SkinMask';
import type { JxlPixels, OpenResult } from '../worker/protocol';
import { NativeDecoder } from './NativeDecoder';

export interface Comparison {
  /** What the two decoders gave differently; empty when nothing. */
  different: string[];
  /** Milliseconds from the file on disk to the photo's preview: a full decode, and a draft as RawBoy Auto's analysis opens it. */
  native: Times;
  wasm: Times;
}

interface Times {
  open: number;
  draft: number;
}

/** The largest tile that is compared, from the middle of the photo. */
const TILE = 2048;

/**
 * Decodes the photo (or JPEG XL image) at [path] with the native engine and with WebAssembly, and compares everything the page
 * gets: previews, a tile, noise, blemishes found, a healed stroke, and the same photo as a draft.
 */
export async function compareDecoders(platform: Platform, path: string): Promise<Comparison> {
  const worker = new RawWorker();
  const decoder = new NativeDecoder(() => worker);
  if (!(await decoder.ready).native) throw new Error('No native engine');
  await worker.ready; // or its start would count as decoding
  const file = await platform.file(path);
  const everything = /\.jxl$/i.test(path) ? jxlOf : photoOf;
  const native = await everything(file, decoder);
  const wasm = await everything(file, worker);
  return { different: Object.keys(wasm.parts).filter((k) => !same(native.parts[k], wasm.parts[k])), native: native.ms, wasm: wasm.ms };
}

type Everything = { parts: Record<string, unknown>; ms: Times };

async function jxlOf(file: File, decoder: Decoder): Promise<Everything> {
  const bytes = await file.arrayBuffer();
  const t0 = performance.now();
  const image = await decoder.call<JxlPixels>({ op: 'decodeJxl', bytes }, [bytes]);
  return { parts: { image }, ms: { open: Math.round(performance.now() - t0), draft: 0 } };
}

async function photoOf(file: File, decoder: Decoder): Promise<Everything> {
  const full = await opened(file, decoder, false);
  const { image, parts } = full;
  try {
    const { width, height } = image;
    const middle = { width: Math.min(TILE, width), height: Math.min(TILE, height) };
    const rect = { x: (width - middle.width) >> 1, y: (height - middle.height) >> 1, ...middle };
    parts.tile = await image.copyTile(rect);
    const skin = { data: new Float32Array(64 * 48).fill(1), width: 64, height: 48, faceDiameterPx: Math.min(width, height) / 2 } as SkinMask;
    parts.blemishes = await image.detectBlemishes(skin);
    // One stroke of one point: no source, feather 0.5, opacity 1, heal.
    const stroke = Float32Array.of(1, Math.max(3, Math.min(width, height) / 40), 0, 0, 0, 0.5, 1, 0, width / 2, height / 2);
    parts.heal = await image.syncHeal(new Float32Array(0), stroke, skin);
    parts.healed = await image.copyTile(rect);
  } finally {
    image.close();
  }
  const draft = await opened(file, decoder, true);
  draft.image.close();
  parts.draft = draft.parts;
  return { parts, ms: { open: full.ms, draft: draft.ms } };
}

async function opened(file: File, decoder: Decoder, draft: boolean) {
  let answer: OpenResult | null = null;
  // Notes what the decoder answered, which RawImage keeps only a part of.
  const noting: Decoder = {
    ready: decoder.ready,
    call: async <T>(...args: Parameters<Decoder['call']>) => {
      const result = await decoder.call<T>(...args);
      if (args[0].op === 'open') answer = result as OpenResult;
      return result;
    },
    openPath: async (...args) => (answer = (await decoder.openPath?.(...args)) ?? null),
  };
  const t0 = performance.now();
  const image = await RawImage.open(file, 0, draft, noting);
  const preview = await image.createPreview(2560);
  const ms = Math.round(performance.now() - t0);
  const { handle, ...details } = answer!;
  if (decoder.openPath && handle >= 0) throw new Error('The native engine did not decode it');
  const parts: Record<string, unknown> = {
    ...details,
    preview: preview.pixels,
    halo: (await image.createPreview(512, true)).pixels,
    noise: await image.measureNoise(),
  };
  return { image, parts, ms };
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
