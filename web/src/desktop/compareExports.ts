import { BandDownscaler } from '../engine/export/BandDownscaler';
import { DEFAULT_EXPORT, type ExportSettings } from '../engine/export/ExportSettings';
import { blobImage, type ImageSpec, type NewImage } from '../engine/export/ImageFile';
import { rawWorker, RawWorker, type Decoder } from '../engine/raw/RawWorker';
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
  /** Milliseconds to write it. */
  native: number;
  wasm: number;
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
      const difference = await differenceOf(ours, theirs, spec.format === 'jpeg');
      all.push({ file: name, difference, native: native.ms, wasm: wasm.ms });
    }
    const [ours, theirs] = [rawWorker(), new RawWorker()];
    await theirs.ready;
    const wasm = await timed(() => shrunk(theirs, picture));
    const native = await timed(() => shrunk(ours, picture));
    all.push({ file: 'Smaller picture', difference: same(native.result, wasm.result) ? null : 'other samples', native: native.ms, wasm: wasm.ms });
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
        return { bytes: await platform.files.readFile(platform.files.paths.join(folder.path, result.name)), info, ms };
      };
      const wasm = await packed(theirs, 'wasm');
      const native = await packed(ours, 'native');
      const difference = same(native.info, wasm.info) ? await differenceOf(native.bytes, wasm.bytes, false) : 'other information';
      all.push({ file: format, difference, native: native.ms, wasm: wasm.ms });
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

/** Null for the same bytes. Else how many differ and, for JPEGs, by how much the pictures do. */
async function differenceOf(ours: Uint8Array<ArrayBuffer>, theirs: Uint8Array<ArrayBuffer>, jpeg: boolean): Promise<string | null> {
  if (same(ours, theirs)) return null;
  const first = ours.findIndex((v, i) => v !== theirs[i]);
  const sizes = `${ours.length} and ${theirs.length} bytes, other from byte ${first} on`;
  if (!jpeg) return sizes;
  const [a, b] = await Promise.all([pixels(ours), pixels(theirs)]);
  let most = 0;
  let sum = 0;
  for (let i = 0; i < a.length; i++) {
    const d = Math.abs(a[i] - b[i]);
    most = Math.max(most, d);
    sum += d;
  }
  return `${sizes}; pixels up to ${most} of 255 apart, ${(sum / a.length).toFixed(4)} on average`;
}

async function pixels(jpeg: Uint8Array<ArrayBuffer>): Promise<Uint8ClampedArray> {
  const bitmap = await createImageBitmap(new Blob([jpeg], { type: 'image/jpeg' }));
  const context = new OffscreenCanvas(bitmap.width, bitmap.height).getContext('2d', { willReadFrequently: true })!;
  context.drawImage(bitmap, 0, 0);
  return context.getImageData(0, 0, bitmap.width, bitmap.height).data;
}
