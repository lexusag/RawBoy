import type { PhotoMetadata } from '../../worker/protocol';
import { rawWorker } from '../raw/RawWorker';
import { exifSegment, insertExif } from './ExifWriter';
import { MIME_TYPES, type ExportFormat } from './ExportSettings';
import { TiffWriter } from './TiffWriter';

/** What an exported file is to be. */
export interface ImageSpec {
  width: number;
  height: number;
  format: ExportFormat;
  /** JPEG only, 1..100. */
  jpegQuality: number;
  tiffBits: 8 | 16;
  /** For the file's EXIF. */
  metadata: PhotoMetadata;
}

/** A photo's file that is written from top to bottom while the photo is developed. [T]: what there is once it is finished. */
export interface ImageWriter<T> {
  /** Appends [rows] rows of interleaved RGB 16-bit samples. [band] is the caller's again once this resolves. */
  writeRows(band: Uint16Array, rows: number): Promise<void> | void;
  finish(): Promise<T>;
  /** Leaves nothing behind; after a failed [finish] too. */
  abort(): Promise<void> | void;
}

export type NewImage<T> = (spec: ImageSpec) => Promise<ImageWriter<T>>;

/** The file in memory: JPEG by jpegli in the decoder worker, or TIFF. */
export const blobImage: NewImage<Blob> = async (spec) => {
  if (spec.format === 'tiff') {
    const tiff = new TiffWriter(spec.width, spec.height, spec.tiffBits, spec.metadata);
    return { writeRows: (band, rows) => tiff.writeRows(band, rows), finish: async () => tiff.finish(), abort: () => {} };
  }
  let id: number | null = await rawWorker().call<number>({ op: 'jpegBegin', width: spec.width, height: spec.height, quality: spec.jpegQuality });
  return {
    // jpegli streams each band as it is developed, at full 16-bit precision.
    writeRows: (band, rows) => rawWorker().call<void>({ op: 'jpegWrite', id: id!, rows: band.slice(), count: rows }),
    async finish() {
      const bytes = await rawWorker().call<Uint8Array>({ op: 'jpegFinish', id: id! });
      id = null;
      const exif = exifOf(spec.metadata);
      return new Blob([(exif ? insertExif(bytes, exif) : bytes) as BlobPart], { type: MIME_TYPES.jpeg });
    },
    async abort() {
      if (id != null) await rawWorker().call({ op: 'release', id });
    },
  };
};

/** The EXIF segment, or null when it can't be written: best effort, as on Android. */
export function exifOf(metadata: PhotoMetadata): Uint8Array<ArrayBuffer> | null {
  try {
    return exifSegment(metadata) as Uint8Array<ArrayBuffer>;
  } catch (e) {
    console.warn('EXIF not written', e);
    return null;
  }
}
