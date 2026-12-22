import { BandDownscaler } from '../engine/export/BandDownscaler';
import { DEFAULT_EXPORT, type ExportSettings } from '../engine/export/ExportSettings';
import { blobImage, type ImageSpec, type NewImage } from '../engine/export/ImageFile';
import { RawImage } from '../engine/raw/RawImage';
import { rawWorker, RawWorker, type Decoder } from '../engine/raw/RawWorker';
import { halfToFloat } from '../engine/util/half';
import { PhotoSession } from '../engine/session/PhotoSession';
import { PackerWorker, type PackerEngine } from '../packer/PackerEngine';
import type { PackFormat } from '../packer/protocol';
import { DEFAULT_SETTINGS, packOptions } from '../packer/settings';
import type { Folder, Platform } from '../platform/platform';
import { same } from './compareDecoders';
import { nativeImage } from './NativeImages';
import { NativePacker } from './NativePacker';

export interface FileComparison {
  file: string;
  /** How the native engine's file differs from WebAssembly's; null when it doesn't. */
  difference: string | null;
  /** How far apart the two pictures are, of white = 1. Null when nobody looked: the files are the same, or have to be. */
  apart: Apart | null;
  /** Milliseconds to write it. */
  native: number;
  wasm: number;
}

interface Apart {
  most: number;
  average: number;
}

const FORMATS: Record<string, Partial<ExportSettings>> = {
  JPEG: { format: 'jpeg', jpegQuality: 95 },
  '16-bit TIFF': { format: 'tiff', tiffBits: 16 },
  '8-bit TIFF': { format: 'tiff', tiffBits: 8 },
};
const SMALL_SIDE = 1500;

/** Develops the photo at [path] once, then writes its rows into [folder] as the app does, and as WebAssembly would. */
export async function compareExports(platform: Platform, path: string, folder: Folder): Promise<FileComparison[]> {
  if (!platform.newImage) throw new Error('No native engine');
  const { files } = platform;
  const session = new PhotoSession(() => {});
  const all: FileComparison[] = [];
  try {
    const { defaults } = await session.open(await platform.file(path), (d) => d);
    const picture = await session.export(defaults, defaults, { ...DEFAULT_EXPORT, maxLongSide: null }, () => {}, recorded);
    for (const [name, settings] of Object.entries(FORMATS)) {
      const spec = { ...picture.spec, ...settings };
      const wasm = await timed(() => written(blobImage, spec, picture.bands));
      const native = await timed(() => written(nativeImage(files, folder, (c) => `${name} ${c}`), spec, picture.bands));
      const ours = await files.readFile(files.paths.join(folder.path, native.result));
      const theirs = new Uint8Array(await wasm.result.arrayBuffer());
      const difference = differenceOf(ours, theirs);
      const apart = difference && spec.format === 'jpeg' ? apartOf(await pixels(ours), await pixels(theirs), (v) => v / 255) : null;
      all.push({ file: name, difference, apart, native: native.ms, wasm: wasm.ms });
    }
    const [ours, theirs] = [rawWorker(), new RawWorker()];
    await theirs.ready;
    const wasm = await timed(() => shrunk(theirs, picture));
    const native = await timed(() => shrunk(ours, picture));
    all.push({ file: 'Smaller picture', difference: same(native.result, wasm.result) ? null : 'other samples', apart: null, native: native.ms, wasm: wasm.ms });
  } finally {
    session.close();
  }
  return all;
}

/** Packs the raw at [path] into [folder] with both engines, in every format. */
export async function comparePacked(platform: Platform, path: string, folder: Folder): Promise<FileComparison[]> {
  const file = await platform.file(path);
  const [ours, theirs] = [new NativePacker(platform), new PackerWorker()];
  await Promise.all([ours.ready, theirs.ready]);
  const infoOf = (engine: PackerEngine) => engine.inspect(file);
  const all: FileComparison[] = [];
  try {
    if (!same(await infoOf(ours), await infoOf(theirs))) throw new Error('The two engines read the file otherwise');
    for (const format of ['losslessJpeg', 'losslessJxl', 'small', 'micro'] as PackFormat[]) {
      const options = packOptions({ ...DEFAULT_SETTINGS, format }, Math.min(6, navigator.hardwareConcurrency));
      const packed = async (engine: PackerEngine, who: string) => {
        const { result, ms } = await timed(() => engine.pack(file, options, { kind: 'folder', folder }, (c) => `${format} ${who} ${c}.dng`));
        const { seconds, ...info } = result.info;
        const path = platform.files.paths.join(folder.path, result.name);
        return { bytes: await platform.files.readFile(path), path, info, ms };
      };
      const wasm = await packed(theirs, 'wasm');
      const native = await packed(ours, 'native');
      if (!same(native.info, wasm.info)) throw new Error(`The two engines say otherwise what is in ${format}`);
      const difference = differenceOf(native.bytes, wasm.bytes);
      const apart = difference ? apartOf(await developed(platform, native.path), await developed(platform, wasm.path), halfToFloat) : null;
      all.push({ file: format, difference, apart, native: native.ms, wasm: wasm.ms });
    }
  } finally {
    theirs.terminate();
  }
  return all;
}

async function timed<T>(work: () => Promise<T>) {
  const t0 = performance.now();
  const result = await work();
  return { result, ms: Math.round(performance.now() - t0) };
}

interface Picture {
  spec: ImageSpec;
  bands: { band: Uint16Array; rows: number }[];
}

const recorded: NewImage<Picture> = async (spec) => {
  const bands: Picture['bands'] = [];
  return { writeRows: (band, rows) => void bands.push({ band: band.slice(), rows }), finish: async () => ({ spec, bands }), abort: () => {} };
};

async function written<T>(newImage: NewImage<T>, spec: ImageSpec, bands: Picture['bands']): Promise<T> {
  const image = await newImage(spec);
  for (const { band, rows } of bands) await image.writeRows(band, rows);
  return image.finish();
}

async function shrunk(decoder: Decoder, { spec, bands }: Picture): Promise<Uint16Array[]> {
  const [outW, outH] = BandDownscaler.outputSize(spec.width, spec.height, SMALL_SIDE);
  const id = await decoder.call<number>({ op: 'downscalerCreate', inW: spec.width, inH: spec.height, outW, outH });
  const out: Uint16Array[] = [];
  for (const { band, rows } of bands) out.push(await decoder.call({ op: 'downscalerPush', id, rows: band, count: rows }));
  out.push(await decoder.call({ op: 'downscalerFinish', id }));
  return out;
}

/** Null for the same bytes. */
function differenceOf(ours: Uint8Array, theirs: Uint8Array): string | null {
  if (same(ours, theirs)) return null;
  return `${ours.length} and ${theirs.length} bytes, other from byte ${ours.findIndex((v, i) => v !== theirs[i])} on`;
}

function apartOf(a: ArrayLike<number>, b: ArrayLike<number>, value: (sample: number) => number): Apart {
  if (a.length !== b.length) return { most: Infinity, average: Infinity };
  let most = 0;
  let sum = 0;
  for (let i = 0; i < a.length; i++) {
    const d = Math.abs(value(a[i]) - value(b[i]));
    most = Math.max(most, d);
    sum += d;
  }
  return { most, average: sum / a.length };
}

/** The whole picture of a packed raw, as the app opens it. */
async function developed(platform: Platform, path: string): Promise<Uint16Array> {
  const image = await RawImage.open(await platform.file(path), 0, false);
  try {
    return await image.copyTile({ x: 0, y: 0, width: image.width, height: image.height });
  } finally {
    image.close();
  }
}

async function pixels(jpeg: Uint8Array<ArrayBuffer>): Promise<Uint8ClampedArray> {
  const bitmap = await createImageBitmap(new Blob([jpeg], { type: 'image/jpeg' }));
  const context = new OffscreenCanvas(bitmap.width, bitmap.height).getContext('2d', { willReadFrequently: true })!;
  context.drawImage(bitmap, 0, 0);
  return context.getImageData(0, 0, bitmap.width, bitmap.height).data;
}
