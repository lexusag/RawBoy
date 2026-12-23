import { Orientation } from '@rawboy/viewer/kit';
import type { Picture, RawDeveloper } from '@rawboy/viewer/imaging';
import { findJxlPreview } from '../engine/browse/EmbeddedPreview';
import type { DevelopParams } from '../engine/develop/DevelopParams';
import { exportImage } from '../engine/export/Exporter';
import { DEFAULT_EXPORT } from '../engine/export/ExportSettings';
import type { NewImage } from '../engine/export/ImageFile';
import type { PreviewImage } from '../engine/gl/PreviewImage';
import { ShaderParams } from '../engine/gl/ShaderParams';
import { renderRegionWhenBack } from '../engine/gl/ThumbnailRenderer';
import { rect } from '../engine/gl/Zoom';
import { LensTransform } from '../engine/lens/LensTransform';
import { RawImage } from '../engine/raw/RawImage';
import { asShotDefaults, BASE_MAX_DIMENSION } from '../engine/session/PhotoSession';
import { jxlBitmapOf } from '../ui/browser/Previews';

type Request = { maxPixels?: number; orientation?: number };

/** Up to this size a picture is for the grid; larger ones are for the screen, and come first. */
const THUMBNAIL_SIZE = 1024;

/** The first band's pixels, and the most of any: the page is held up while one is developed and read back. */
const BAND_PIXELS = { first: 200_000, most: 1_000_000 };
/** How long (ms) a band should take. Where nothing but the processor draws, Windows may stop one that takes seconds. */
const BAND_MS = 200;

/** The as-shot [defaults] of a photo that is upright as [own] says, turned to be so as [wanted] says (EXIF orientations). */
export function turnedTo(defaults: DevelopParams, own: number, wanted = own): DevelopParams {
  // Both mirror first, then turn.
  const { mirrored, quarterTurns } = Orientation.delta(own, wanted);
  return { ...defaults, flipHorizontal: mirrored, rotation: quarterTurns };
}

/** A whole photo as pixels for the screen: 8 bits, opaque. */
export const screenPixels: NewImage<Uint8Array<ArrayBuffer>> = async ({ width, height }) => {
  const rgba = new Uint8Array(width * height * 4).fill(255);
  let at = 0;
  return {
    writeRows(band, rows) {
      for (let i = 0, end = width * rows * 3; i < end; i += 3, at += 4) {
        // White's 65535 to 255, rounded.
        rgba[at] = (band[i] * 255 + 32767) / 65535;
        rgba[at + 1] = (band[i + 1] * 255 + 32767) / 65535;
        rgba[at + 2] = (band[i + 2] * 255 + 32767) / 65535;
      }
    },
    finish: async () => rgba,
    abort: () => {},
  };
};

interface Job {
  isForScreen: boolean;
  start: () => void;
}

/**
 * Runs one job at a time: each photo takes hundreds of MB and every core. The newest comes first, those for the screen before
 * thumbnails; one that isn't wanted any more never starts, and none starts while [isPaused].
 */
export class DevelopQueue {
  private waiting: Job[] = [];
  private isBusy = false;
  private paused = false;

  get isPaused(): boolean {
    return this.paused;
  }

  set isPaused(paused: boolean) {
    this.paused = paused;
    this.next();
  }

  run<T>(work: () => Promise<T>, { isForScreen, signal }: { isForScreen: boolean; signal?: AbortSignal }): Promise<T> {
    return new Promise<T>((resolve, reject) => {
      signal?.throwIfAborted();
      const leave = () => {
        this.waiting = this.waiting.filter((other) => other !== job);
        reject(signal!.reason);
      };
      const job: Job = {
        isForScreen,
        start: () => {
          signal?.removeEventListener('abort', leave);
          void work().then(resolve, reject).finally(() => {
            this.isBusy = false;
            this.next();
          });
        },
      };
      signal?.addEventListener('abort', leave, { once: true });
      this.waiting.push(job);
      this.next();
    });
  }

  private next(): void {
    if (this.isBusy || this.paused) return;
    const job = this.waiting.findLast(({ isForScreen }) => isForScreen) ?? this.waiting.at(-1);
    if (!job) return;
    this.waiting = this.waiting.filter((other) => other !== job);
    this.isBusy = true;
    job.start();
  }
}

/** Browse's raws, developed by RawBoy as Pro opens them: white balance as shot, every slider at its default. The Mac's `EngineRealPreview`. */
export class RawPictures implements RawDeveloper {
  readonly queue = new DevelopQueue();
  /** The long edge of the last raw of each file type: the next one is probably from the same camera. */
  private readonly edges = new Map<string, number>();

  constructor(private readonly fileAt: (path: string) => Promise<File>) {}

  develop(path: string, { maxPixels = Infinity, orientation }: Request, signal?: AbortSignal): Promise<Picture> {
    return this.queue.run(async () => {
      const image = await this.open(path, maxPixels, signal);
      try {
        signal?.throwIfAborted();
        const defaults = asShotDefaults(image);
        const params = turnedTo(defaults, image.lens.orientation, orientation);
        const lens = new LensTransform(image.lens, params);
        const base = await image.createPreview(BASE_MAX_DIMENSION);
        const shader = ShaderParams.from(params, defaults, null, lens, base, null, null);
        const [fullWidth, fullHeight] = [lens.outputWidth, lens.outputHeight];
        if (maxPixels >= Math.max(fullWidth, fullHeight)) {
          const pixels = await exportImage(image, shader, DEFAULT_EXPORT, () => {}, screenPixels);
          return { width: fullWidth, height: fullHeight, fullWidth, fullHeight, pixels, release: () => {} };
        }
        const picture = await inBands(shader, await image.createPreview(maxPixels), maxPixels, signal);
        return { ...picture, fullWidth, fullHeight, release: () => {} };
      } finally {
        image.close();
      }
    }, { isForScreen: maxPixels > THUMBNAIL_SIZE, signal });
  }

  /** The raw decoded at half size, without demosaic, where that has [maxPixels]: 2 to 4 times faster. Else in full. */
  private async open(path: string, maxPixels: number, signal?: AbortSignal): Promise<RawImage> {
    const file = await this.fileAt(path);
    const type = file.name.slice(file.name.lastIndexOf('.')).toLowerCase();
    const isDraft = Number.isFinite(maxPixels) && (maxPixels <= THUMBNAIL_SIZE || maxPixels <= (this.edges.get(type) ?? Infinity) / 2);
    const image = await RawImage.open(file, 0, isDraft);
    const edge = Math.max(image.width, image.height);
    this.edges.set(type, edge);
    if (!isDraft || maxPixels <= THUMBNAIL_SIZE || (edge * image.pixelWidth) / image.width >= Math.min(maxPixels, edge)) return image;
    image.close();
    signal?.throwIfAborted();
    return RawImage.open(file, 0, false);
  }

  /** A DNG's JPEG XL preview; Adobe's DNG Converter leaves only a 256 px JPEG beside it. */
  async preview(path: string, { maxPixels, orientation }: Request & { maxPixels: number }, signal?: AbortSignal): Promise<Picture | null> {
    const file = await this.fileAt(path);
    const found = await findJxlPreview(file, maxPixels);
    if (!found) return null;
    const stored = await this.queue.run(() => jxlBitmapOf(file, found), { isForScreen: maxPixels > THUMBNAIL_SIZE, signal });
    try {
      return drawn(stored, Orientation.fromExif(orientation ?? found.orientation), maxPixels);
    } finally {
      stored.close();
    }
  }
}

/** [preview] developed at most [maxPixels] large, a band at a time, so that the page goes on meanwhile. */
async function inBands(shader: ShaderParams, preview: PreviewImage, maxPixels: number, signal?: AbortSignal) {
  const { outputWidth, outputHeight } = shader.lens;
  const scale = Math.min(maxPixels, Math.max(preview.width, preview.height)) / Math.max(outputWidth, outputHeight);
  const [width, height] = [outputWidth, outputHeight].map((edge) => Math.max(1, Math.round(edge * scale)));
  const pixels = new Uint8Array(width * height * 4);
  let budget = BAND_PIXELS.first;
  for (let y = 0; y < height;) {
    if (y > 0) await new Promise((resolve) => setTimeout(resolve));
    signal?.throwIfAborted();
    const n = Math.min(Math.max(1, Math.floor(budget / width)), height - y);
    const start = performance.now();
    const { data } = await renderRegionWhenBack(shader, preview, rect(0, (y / height) * outputHeight, outputWidth, (n / height) * outputHeight), width, n);
    pixels.set(data, y * width * 4);
    y += n;
    budget = Math.min(BAND_PIXELS.most, budget * Math.min(4, Math.max(0.25, BAND_MS / (performance.now() - start))));
  }
  return { width, height, pixels };
}

/** [stored] turned upright, its long edge at most [maxPixels]. */
function drawn(stored: ImageBitmap, turn: Orientation, maxPixels: number): Picture {
  const scale = Math.min(1, maxPixels / Math.max(stored.width, stored.height));
  const [w, h] = [stored.width, stored.height].map((edge) => Math.max(1, Math.round(edge * scale)));
  const isTurned = Orientation.isQuarterTurned(turn);
  const [width, height] = isTurned ? [h, w] : [w, h];
  const [fullWidth, fullHeight] = isTurned ? [stored.height, stored.width] : [stored.width, stored.height];
  const canvas = new OffscreenCanvas(width, height);
  const context = canvas.getContext('2d')!;
  context.imageSmoothingQuality = 'high';
  context.translate(width / 2, height / 2);
  context.rotate((turn.quarterTurns * Math.PI) / 2);
  if (turn.mirrored) context.scale(-1, 1);
  context.drawImage(stored, -w / 2, -h / 2, w, h);
  const pixels = canvas.transferToImageBitmap();
  return { width, height, fullWidth, fullHeight, pixels, release: () => pixels.close() };
}
