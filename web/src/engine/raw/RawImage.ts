import { type NoiseLevel } from '../auto/analysis/AutoTone';
import type { PreviewImage } from '../gl/PreviewImage';
import type { DetailTile, PixelRect } from '../gl/Zoom';
import { LensInfo } from '../lens/LensInfo';
import type { SkinMask } from '../retouch/SkinMask';
import type { DepthMapData, OpenResult, PhotoMetadata } from '../../worker/protocol';
import { rawWorker, type RawWorker } from './RawWorker';

/**
 * A decoded raw file held in the decoder worker as linear Rec.2020 half floats, white balanced for the as-shot
 * illuminant and oriented for display (port of raw/RawImage.kt).
 */
export class RawImage {
  private closed = false;
  /** The photo's size at full resolution (a draft's pixels are about half of it). */
  readonly width: number;
  readonly height: number;
  /**
   * A draft decode (see [open]): small copies and the noise level only; full-resolution tiles and blemish healing need
   * a full decode.
   */
  readonly draft: boolean;
  /** Width of the decoded pixels. */
  private readonly pixelWidth: number;
  readonly description: string;
  readonly camera: string;
  /** ISO speed from the file's metadata, 0 if unknown. */
  readonly iso: number;
  /** DNG BaselineExposure in EV, already applied to the pixels; NaN if the file has none. */
  readonly baselineExposure: number;
  /** Pixel value of blown highlights (clipped in every channel), 0 if unknown (see DevelopParams.clipLevel). */
  readonly clipLevel: number;
  /** A JPEG/HEIC, not a raw: rendered with `uDisplaySource` (see DevelopParams.displaySource). */
  readonly displayReferred: boolean;
  /** As-shot white chromaticity, CIE 1931 xy. */
  readonly asShotWhite: number[];
  readonly lens: LensInfo;
  /** EXIF essentials, written into exported JPEGs. */
  readonly metadata: PhotoMetadata;
  /** Embedded RawBoy Camera depth map ("RBDP" trailer), or null when the file has none. */
  readonly depthMap: DepthMapData | null;

  private constructor(private readonly worker: RawWorker, private readonly handle: number, r: OpenResult) {
    this.width = r.fullWidth;
    this.height = r.fullHeight;
    this.pixelWidth = r.width;
    this.draft = r.width !== r.fullWidth;
    this.description = r.description;
    this.camera = r.camera;
    this.iso = r.iso;
    this.baselineExposure = r.baselineExposure;
    this.clipLevel = r.clipLevel;
    this.displayReferred = r.displayReferred;
    this.asShotWhite = r.asShotWhite;
    this.lens = LensInfo.fromNative(r.lensName, r.fullWidth, r.fullHeight, r.lensInfo, r.lensShading);
    this.metadata = r.metadata;
    this.depthMap = r.depthMap ?? null;
  }

  /**
   * [extraBlack]: black to take off beyond the file's, as a fraction of the white range (LibRaw path only). [draft]: a
   * half-size decode without demosaic, 2-4x faster, for RawBoy Auto's analysis (raws with a CFA; others decode in full).
   * [worker]: the decoder worker that holds the image (the page's by default).
   */
  static async open(file: Blob, extraBlack = 0, draft = false, worker: RawWorker = rawWorker()): Promise<RawImage> {
    const bytes = await file.arrayBuffer();
    if (isHeif(bytes) || isPng(bytes)) return RawImage.openWithBrowser(file, bytes, isHeif(bytes) ? 'HEIC' : 'PNG', worker);
    const r = await worker.call<OpenResult>({ op: 'open', bytes, extraBlack, draft }, [bytes]);
    return new RawImage(worker, r.handle, r);
  }

  /**
   * HEIC and PNG through the browser's own decoder (HEIC: Safari has one; there is no HEVC decoder of our own), read
   * back from a canvas in Display P3 where the browser supports it. createImageBitmap already applies the orientation.
   */
  private static async openWithBrowser(file: Blob, bytes: ArrayBuffer, kind: string, worker: RawWorker): Promise<RawImage> {
    let bitmap: ImageBitmap;
    try {
      bitmap = await createImageBitmap(file);
    } catch {
      throw new Error(kind === 'HEIC'
        ? 'This browser cannot decode HEIC photos. Open them in Safari, or convert them to JPEG.'
        : `This browser cannot decode this ${kind}.`);
    }
    const { width, height } = bitmap;
    // Display P3 where the browser supports it (Safari does), else sRGB: the pixels say which they are.
    const ctx = new OffscreenCanvas(width, height).getContext('2d', { colorSpace: 'display-p3' });
    if (!ctx) throw new Error(`Cannot read the decoded ${kind}`);
    ctx.drawImage(bitmap, 0, 0);
    bitmap.close();
    const image = ctx.getImageData(0, 0, width, height, { colorSpace: 'display-p3' });
    const p3 = image.colorSpace === 'display-p3';
    const rgba = image.data.buffer;
    const r = await worker.call<OpenResult>(
      { op: 'openPixels', rgba, width, height, p3, bytes }, [rgba, bytes]);
    return new RawImage(worker, r.handle, r);
  }

  private check(full = false) {
    if (this.closed) throw new Error('image closed');
    if (full && this.draft) throw new Error('needs a full decode, not a draft');
  }

  /** Downscaled copy (no larger than the decoded pixels); [boostHighlights] makes it a bloom source. */
  async createPreview(maxDimension: number, boostHighlights = false): Promise<PreviewImage> {
    this.check();
    const scale = Math.min(1, maxDimension / Math.max(this.width, this.height), this.pixelWidth / this.width);
    const w = Math.max(1, Math.round(this.width * scale));
    const h = Math.max(1, Math.round(this.height * scale));
    const pixels = await this.worker.call<Uint16Array>({ op: 'downsample', handle: this.handle, width: w, height: h, boost: boostHighlights });
    return { width: w, height: h, pixels, fullWidth: this.width, fullHeight: this.height };
  }

  /** A full-resolution region as tightly packed RGB half floats. */
  async copyTile(r: PixelRect): Promise<Uint16Array> {
    this.check(true);
    return this.worker.call<Uint16Array>({ op: 'copyTile', handle: this.handle, x: r.x, y: r.y, width: r.width, height: r.height });
  }

  async createTile(r: PixelRect): Promise<DetailTile> {
    return { rect: r, pixels: await this.copyTile(r) };
  }

  /** Measures the photo's noise on the full-resolution pixels (~30 ms); NO_NOISE for JPEG/HEIC. */
  async measureNoise(): Promise<NoiseLevel> {
    this.check();
    const [luma, chroma] = await this.worker.call<[number, number]>({ op: 'noiseLevel', handle: this.handle });
    return { luma, chroma };
  }

  /** Blemish candidates on [mask]: (x, y, radius, score) per spot, most obvious first. */
  async detectBlemishes(mask: SkinMask): Promise<Float32Array> {
    this.check(true);
    return this.worker.call<Float32Array>({
      op: 'detectBlemishes', handle: this.handle, mask: mask.data, maskW: mask.width, maskH: mask.height, faceDiameter: mask.faceDiameterPx,
    });
  }

  /**
   * Patches only the sub-rectangle of [preview] covered by full-resolution [dirty] rect, returning a new PreviewImage
   * sharing unmodified pixels' values so UI/GPU textures detect the change without downscaling the whole photo.
   */
  async patchPreview(preview: PreviewImage, dirty: PixelRect, boostHighlights = false): Promise<PreviewImage> {
    this.check();
    const ox = Math.max(0, Math.floor((dirty.x * preview.width) / this.width) - 1);
    const oy = Math.max(0, Math.floor((dirty.y * preview.height) / this.height) - 1);
    const x1 = Math.min(preview.width, Math.ceil(((dirty.x + dirty.width) * preview.width) / this.width) + 1);
    const y1 = Math.min(preview.height, Math.ceil(((dirty.y + dirty.height) * preview.height) / this.height) + 1);
    const ow = x1 - ox;
    const oh = y1 - oy;
    if (ow <= 0 || oh <= 0) return preview;
    const sub = await this.worker.call<Uint16Array>({
      op: 'downsampleRegion', handle: this.handle, width: preview.width, height: preview.height, ox, oy, ow, oh, boost: boostHighlights,
    });
    const pixels = preview.pixels.slice();
    for (let y = 0; y < oh; y++) {
      const dstOff = ((oy + y) * preview.width + ox) * 3;
      pixels.set(sub.subarray(y * ow * 3, (y + 1) * ow * 3), dstOff);
    }
    return { ...preview, pixels };
  }

  /**
   * Replaces any earlier healing with healing of exactly [spots] (detected blemishes) and [strokes] (legacy disk list).
   * Prefer syncHeal() for incremental unified stroke healing.
   */
  async healBlemishes(spots: Float32Array, strokes: Float32Array = new Float32Array(0)): Promise<void> {
    this.check(true);
    await this.worker.call({ op: 'healBlemishes', handle: this.handle, spots, strokes });
  }

  /**
   * Incremental unified polyline healing/cloning. Returns the dirty full-res rectangle (null if nothing changed)
   * and resolved source anchors (image fractions) for each input stroke.
   */
  async syncHeal(
    spots: Float32Array,
    packedStrokes: Float32Array,
    legacyStrokes: Float32Array,
    skin: SkinMask | null = null,
  ): Promise<{ dirty: PixelRect | null; resolvedSources: readonly [number, number][] }> {
    this.check(true);
    const res = await this.worker.call<Float32Array>({
      op: 'syncHeal',
      handle: this.handle,
      spots,
      packedStrokes,
      legacyStrokes,
      mask: skin && skin.width >= 2 && skin.height >= 2 ? skin.data : new Float32Array(0),
      maskW: skin?.width ?? 0,
      maskH: skin?.height ?? 0,
    });
    const dx = Math.trunc(res[0] ?? 0);
    const dy = Math.trunc(res[1] ?? 0);
    const dw = Math.trunc(res[2] ?? 0);
    const dh = Math.trunc(res[3] ?? 0);
    const dirty: PixelRect | null = dw > 0 && dh > 0 ? { x: dx, y: dy, width: dw, height: dh } : null;
    const resolvedSources: [number, number][] = [];
    for (let i = 4; i + 1 < res.length; i += 2) {
      resolvedSources.push([res[i] / this.width, res[i + 1] / this.height]);
    }
    return { dirty, resolvedSources };
  }

  close() {
    if (this.closed) return;
    this.closed = true;
    void this.worker.call({ op: 'close', handle: this.handle });
  }
}

const HEIF_BRANDS = new Set(['heic', 'heix', 'heim', 'heis', 'hevc', 'hevx', 'mif1', 'msf1']);

/** An ISO base media file with a HEIF brand ("ftyp" box first). */
function isHeif(bytes: ArrayBuffer): boolean {
  if (bytes.byteLength < 12) return false;
  const text = new TextDecoder('ascii').decode(new Uint8Array(bytes, 4, 8));
  return text.startsWith('ftyp') && HEIF_BRANDS.has(text.slice(4));
}

/** The PNG signature. */
function isPng(bytes: ArrayBuffer): boolean {
  const sig = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
  const head = new Uint8Array(bytes, 0, Math.min(8, bytes.byteLength));
  return head.length === 8 && sig.every((b, i) => head[i] === b);
}
