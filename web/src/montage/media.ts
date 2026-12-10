import { ALL_FORMATS, BlobSource, Input } from 'mediabunny';
import { findCaptureDate } from '../engine/browse/CaptureDate';
import { findEmbeddedPreview } from '../engine/browse/EmbeddedPreview';
import { fileDate, sortPhotos, validDate } from '../engine/auto/PhotoOrder';
import { isPhotoName, isRawName } from '../ui/browser/PhotoGroups';

/**
 * Photos and clips for the montage. Raws show their camera's embedded JPEG (as RawBoy Browser does: a folder of raws
 * opens in seconds, and a montage frame is at most 4K); other photos are decoded by the browser. Works in the export
 * worker too (no DOM).
 */
export interface MediaItem {
  file: File;
  kind: 'photo' | 'clip';
  /** Upright size. */
  width: number;
  height: number;
  /** Clips: length in seconds. */
  duration?: number;
  /** EXIF-style date, for ordering. */
  date: string | null;
  name: string;
}

export const isClipName = (name: string) => /\.(mp4|mov|m4v|webm)$/i.test(name);
export const isMediaName = (name: string) => isPhotoName(name) || isClipName(name);

/** The picture to decode for [file]: a raw's embedded JPEG, else the file itself. */
async function photoBlob(file: File): Promise<Blob> {
  if (!isRawName(file.name)) return file;
  const p = await findEmbeddedPreview(file);
  if (!p) throw new Error(`${file.name}: no preview inside this raw`);
  return p.jpeg;
}

/** [file] decoded upright, its long side at most [maxSide] px. */
export async function loadPhoto(file: File, maxSide: number): Promise<ImageBitmap> {
  const full = await createImageBitmap(await photoBlob(file), { imageOrientation: 'from-image' });
  const scale = maxSide / Math.max(full.width, full.height);
  if (scale >= 1) return full;
  const small = await createImageBitmap(full, {
    resizeWidth: Math.max(1, Math.round(full.width * scale)),
    resizeHeight: Math.max(1, Math.round(full.height * scale)),
    resizeQuality: 'high',
  });
  full.close();
  return small;
}

/** Reads what the planner needs about [file]: kind, size, length, date. Throws if it can't be shown. */
export async function probe(file: File): Promise<MediaItem> {
  if (isClipName(file.name)) {
    const input = new Input({ source: new BlobSource(file), formats: ALL_FORMATS });
    try {
      const track = await input.getPrimaryVideoTrack();
      if (!track) throw new Error(`${file.name}: no video in this file`);
      const duration = await input.computeDuration();
      let date: string | null = null;
      try {
        const tags = await input.getMetadataTags();
        if (tags.date) date = fileDate(tags.date.getTime());
      } catch { /* no tags */ }
      return { file, kind: 'clip', width: track.displayWidth, height: track.displayHeight, duration, date: date ?? fileDate(file.lastModified), name: file.name };
    } finally {
      input.dispose();
    }
  }
  const bmp = await loadPhoto(file, 64);
  const ratio = bmp.width / bmp.height;
  bmp.close();
  const date = validDate(await findCaptureDate(file)) ?? fileDate(file.lastModified);
  // Only the aspect matters to the planner; the real size comes when the photo is loaded at montage size.
  return { file, kind: 'photo', width: Math.round(1000 * ratio), height: 1000, date, name: file.name };
}

/** Oldest first, as they were shot. */
export const byDate = (items: MediaItem[]) => sortPhotos(items, 'date');

/**
 * Keeps one file per photo: a raw + JPEG pair shot together is one photo (the JPEG is used: it is what the camera
 * rendered, and decodes faster than finding the raw's preview).
 */
export function dropPairs(files: File[]): File[] {
  const stem = (n: string) => n.replace(/\.[^.]+$/, '').toLowerCase();
  const jpegs = new Set(files.filter((f) => /\.(jpe?g|heic|heif)$/i.test(f.name)).map((f) => stem(f.name)));
  return files.filter((f) => !(isRawName(f.name) && jpegs.has(stem(f.name))));
}
