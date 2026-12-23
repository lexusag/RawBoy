import { Orientation } from '@rawboy/viewer/kit';
import type { Picture, RawDeveloper } from '@rawboy/viewer/imaging';
import { findJxlPreview } from '../engine/browse/EmbeddedPreview';
import type { DevelopParams } from '../engine/develop/DevelopParams';
import { exportImage } from '../engine/export/Exporter';
import { DEFAULT_EXPORT } from '../engine/export/ExportSettings';
import type { NewImage } from '../engine/export/ImageFile';
import { ShaderParams } from '../engine/gl/ShaderParams';
import { renderThumbnail } from '../engine/gl/ThumbnailRenderer';
import { LensTransform } from '../engine/lens/LensTransform';
import { RawImage } from '../engine/raw/RawImage';
import { asShotDefaults, BASE_MAX_DIMENSION } from '../engine/session/PhotoSession';
import { Lock } from '../engine/util/Lock';
import { jxlBitmapOf } from '../ui/browser/Previews';

type Request = { maxPixels?: number; orientation?: number };

/** Up to this size a half-size decode without demosaic is as good, and 2 to 4 times faster. */
const DRAFT_SIZE = 1024;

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

/** Browse's raws, developed by RawBoy as Pro opens them: white balance as shot, every slider at its default. The Mac's `EngineRealPreview`. */
export class RawPictures implements RawDeveloper {
  /** One decoded photo at a time: each takes hundreds of MB. */
  private readonly decoding = new Lock();

  constructor(private readonly fileAt: (path: string) => Promise<File>) {}

  develop(path: string, { maxPixels = Infinity, orientation }: Request): Promise<Picture> {
    return this.decoding.run(async () => {
      const image = await RawImage.open(await this.fileAt(path), 0, maxPixels <= DRAFT_SIZE);
      try {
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
        const { width, height, data } = renderThumbnail(shader, await image.createPreview(maxPixels), maxPixels);
        return { width, height, fullWidth, fullHeight, pixels: new Uint8Array(data.buffer as ArrayBuffer), release: () => {} };
      } finally {
        image.close();
      }
    });
  }

  /** A DNG's JPEG XL preview; Adobe's DNG Converter leaves only a 256 px JPEG beside it. */
  async preview(path: string, { maxPixels, orientation }: Request & { maxPixels: number }): Promise<Picture | null> {
    const file = await this.fileAt(path);
    const found = await findJxlPreview(file, maxPixels);
    if (!found) return null;
    const stored = await this.decoding.run(() => jxlBitmapOf(file, found));
    try {
      return drawn(stored, Orientation.fromExif(orientation ?? found.orientation), maxPixels);
    } finally {
      stored.close();
    }
  }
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
