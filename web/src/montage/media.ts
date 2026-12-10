import { ALL_FORMATS, BlobSource, CanvasSink, Input } from 'mediabunny';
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
  /** A small JPEG for the strip, when [probe] was asked for one. */
  thumbnail?: Blob;
}

/** Music files, by name: a dropped file's type is sometimes empty. */
export const isAudioName = (name: string) => /\.(mp3|m4a|aac|wav|aiff?|flac|ogg|opus)$/i.test(name);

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
  try {
    return await createImageBitmap(full, {
      resizeWidth: Math.max(1, Math.round(full.width * scale)),
      resizeHeight: Math.max(1, Math.round(full.height * scale)),
      resizeQuality: 'high',
    });
  } finally {
    full.close();
  }
}

/** [image] ([w] x [h]) as a JPEG [width] px wide. */
async function thumbOf(image: CanvasImageSource, w: number, h: number, width: number): Promise<Blob> {
  const c = new OffscreenCanvas(width, Math.max(1, Math.round((width * h) / w)));
  const g = c.getContext('2d')!;
  g.imageSmoothingQuality = 'high';
  g.drawImage(image, 0, 0, c.width, c.height);
  return c.convertToBlob({ type: 'image/jpeg', quality: 0.8 });
}

/**
 * Reads what the planner needs about [file]: kind, size, length, date, and a [thumbWidth] px thumbnail when asked
 * (from the same decode). Throws if it can't be shown.
 */
export async function probe(file: File, thumbWidth = 0): Promise<MediaItem> {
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
      let thumbnail: Blob | undefined;
      if (thumbWidth > 0) {
        try {
          const w = thumbWidth, h = Math.max(1, Math.round((thumbWidth * track.displayHeight) / track.displayWidth));
          const frame = await new CanvasSink(track, { width: w, height: h, fit: 'fill', poolSize: 1 }).getCanvas(Math.min(1, duration / 2));
          if (frame) thumbnail = await thumbOf(frame.canvas, w, h, w);
        } catch { /* no thumbnail: the tile stays dark */ }
      }
      return { file, kind: 'clip', width: track.displayWidth, height: track.displayHeight, duration, date: date ?? fileDate(file.lastModified), name: file.name, thumbnail };
    } finally {
      input.dispose();
    }
  }
  // The upright size; the pixels are loaded again, at the size needed, when the photo shows.
  const bmp = await createImageBitmap(await photoBlob(file), { imageOrientation: 'from-image' });
  const { width, height } = bmp;
  let thumbnail: Blob | undefined;
  try {
    if (thumbWidth > 0) thumbnail = await thumbOf(bmp, width, height, thumbWidth);
  } finally {
    bmp.close();
  }
  const date = validDate(await findCaptureDate(file)) ?? fileDate(file.lastModified);
  return { file, kind: 'photo', width, height, date, name: file.name, thumbnail };
}

/** Oldest first, as they were shot. */
export const byDate = (items: MediaItem[]) => sortPhotos(items, 'date');

/**
 * Keeps one file per photo: a raw + JPEG pair shot together is one photo (the JPEG is used: it is what the camera
 * rendered, and decodes faster than finding the raw's preview). A raw + HEIC pair keeps both: only Safari decodes
 * HEIC, and the raw's embedded JPEG shows everywhere.
 */
export function dropPairs(files: File[]): File[] {
  const stem = (n: string) => n.replace(/\.[^.]+$/, '').toLowerCase();
  const jpegs = new Set(files.filter((f) => /\.jpe?g$/i.test(f.name)).map((f) => stem(f.name)));
  return files.filter((f) => !(isRawName(f.name) && jpegs.has(stem(f.name))));
}

/**
 * The picture a smart edit looks at for [item], its long side [side] px: the photo (a raw's preview), or a clip's
 * frame at its middle.
 */
export async function notePicture(item: MediaItem, side: number): Promise<OffscreenCanvas> {
  const scale = Math.min(1, side / Math.max(item.width, item.height));
  const w = Math.max(1, Math.round(item.width * scale)), h = Math.max(1, Math.round(item.height * scale));
  const c = new OffscreenCanvas(w, h);
  const g = c.getContext('2d')!;
  g.imageSmoothingQuality = 'high';
  if (item.kind === 'photo') {
    const bmp = await loadPhoto(item.file, side);
    try {
      g.drawImage(bmp, 0, 0, w, h);
    } finally {
      bmp.close();
    }
    return c;
  }
  const input = new Input({ source: new BlobSource(item.file), formats: ALL_FORMATS });
  try {
    const track = await input.getPrimaryVideoTrack();
    if (!track) throw new Error(`${item.name}: no video in this file`);
    const frame = await new CanvasSink(track, { width: w, height: h, fit: 'fill', poolSize: 1 }).getCanvas((item.duration ?? 0) / 2);
    if (!frame) throw new Error(`${item.name}: no frame to look at`);
    g.drawImage(frame.canvas, 0, 0, w, h);
    return c;
  } finally {
    input.dispose();
  }
}
