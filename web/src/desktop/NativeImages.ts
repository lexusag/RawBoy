import type { FileHost } from '@rawboy/viewer/host';
import { exifOf, type ImageSpec, type ImageWriter, type NewImage } from '../engine/export/ImageFile';
import { tiffHeader, tiffLayout } from '../engine/export/TiffWriter';
import type { Folder } from '../platform/platform';
import { call } from './photos';
import { rowMemory, type HeldRows, type RowMemory } from './RowMemory';

type NameFor = (counter: number) => string;

/** A file the app writes under a temporary name in its folder, `Written` in windows/src-tauri/src/exports.rs. */
export interface Written {
  file: number;
}

/** Gives [written] the first free name from [nameFor], unless [signal] stops it before. */
export async function keep(files: FileHost, folder: Folder, nameFor: NameFor, { file }: Written, signal?: AbortSignal): Promise<string> {
  for (let counter = 0; counter <= 999; counter++) {
    signal?.throwIfAborted();
    const name = nameFor(counter);
    if (await call<boolean>('keep_file', { file, path: files.paths.join(folder.path, name) })) return name;
  }
  throw new Error(`Too many files named ${nameFor(0)}`);
}

/**
 * Exports written by the native engine straight into [folder]: the page only sends the rows. The same bytes as [blobImage]'s, except
 * for what rounds otherwise in a JPEG (see compareExports.ts).
 */
export const nativeImage = (files: FileHost, folder: Folder, nameFor: NameFor, memory: RowMemory = rowMemory()): NewImage<string> => async (spec) => {
  const image = await (spec.format === 'tiff' ? beginTiff(folder, spec) : beginJpeg(folder, spec));
  const { file } = image;
  // Rows go one band after the other, but the page doesn't wait for them, only for memory: the GPU goes on to the next photo meanwhile.
  let sent: Promise<void> = Promise.resolve();
  let failure: unknown = null;
  const send = async ({ rows, release }: HeldRows) => {
    try {
      if (failure == null) image.written(await call<number[]>('write_rows', { file, rows }));
    } catch (e) {
      failure ??= e;
    }
    release();
  };
  const writer: ImageWriter<string> = {
    async writeRows(rows) {
      if (failure != null) throw failure;
      const held = await memory.hold(rows);
      sent = sent.then(() => send(held));
    },
    async finish() {
      await sent;
      if (failure != null) throw failure;
      await call('finish_image', { file }, image.header());
      return keep(files, folder, nameFor, image);
    },
    async abort() {
      failure ??= new Error('stopped');
      await sent;
      await call('drop_file', { file });
    },
  };
  return writer;
};

interface Begun extends Written {
  /** Takes the sizes of the strips the last rows completed (TIFF). */
  written(strips: number[]): void;
  /** What goes in front, once every row is written. */
  header(): Uint8Array<ArrayBuffer>;
}

async function beginJpeg(folder: Folder, { width, height, jpegQuality, metadata }: ImageSpec): Promise<Begun> {
  // Without the marker and the length, which the encoder writes.
  const exif = exifOf(metadata)?.slice(4) ?? new Uint8Array();
  const file = await call<number>('begin_jpeg', { folder: folder.path, width, height, quality: jpegQuality }, exif);
  return { file, written: () => {}, header: () => new Uint8Array() };
}

async function beginTiff(folder: Folder, { width, height, tiffBits, metadata }: ImageSpec): Promise<Begun> {
  const layout = tiffLayout(width, height, tiffBits);
  const strips: number[] = [];
  const header = () => tiffHeader(layout, strips, metadata);
  const file = await call<number>('begin_tiff', {
    folder: folder.path, width, height, bits: tiffBits, rowsPerStrip: layout.rowsPerStrip, headerLength: header().length,
  });
  return { file, written: (sizes) => void strips.push(...sizes), header };
}
