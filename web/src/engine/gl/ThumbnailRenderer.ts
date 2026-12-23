import { OffscreenDeveloper } from './OffscreenDeveloper';
import type { PreviewImage } from './PreviewImage';
import type { ShaderParams } from './ShaderParams';
import type { PixelRect } from './Zoom';

let developer: OffscreenDeveloper | null = null;
/** The context was lost and none has drawn since. */
let isLost = false;

function attempt<T>(render: (developer: OffscreenDeveloper) => T): T {
  const current = (developer ??= new OffscreenDeveloper());
  try {
    const result = render(current);
    isLost = false;
    return result;
  } catch (e) {
    if (current.isLost) {
      developer = null;
      isLost = true;
    }
    throw e;
  }
}

/**
 * Runs [render] with the off-screen developer shared by thumbnails and export (one WebGL2 context). When its context was
 * lost, before or during [render], a new developer does it again.
 */
export function withDeveloper<T>(render: (developer: OffscreenDeveloper) => T): T {
  try {
    return attempt(render);
  } catch (e) {
    if (!isLost || developer) throw e;
    return attempt(render);
  }
}

/** [withDeveloper], waiting some seconds for the graphics to come back: right after a second loss there is no new context yet. */
export async function withDeveloperWhenBack<T>(render: (developer: OffscreenDeveloper) => T): Promise<T> {
  for (const wait of [500, 1000, 2000, 4000]) {
    try {
      return withDeveloper(render);
    } catch (e) {
      if (!isLost) throw e;
    }
    await new Promise((resolve) => setTimeout(resolve, wait));
  }
  return withDeveloper(render);
}

const to8 = (v: number) => Math.trunc((v * 255 + 32767) / 65535);

/**
 * Develops [preview] with [params] into an 8-bit image whose long edge is at most [maxDimension] (and no larger
 * than the preview). Port of gl/ThumbnailRenderer.kt.
 */
export function renderThumbnail(params: ShaderParams, preview: PreviewImage, maxDimension: number): ImageData {
  return withDeveloper((d) => thumbnailOf(d, params, preview, maxDimension));
}

/** [renderThumbnail] that waits for graphics that were lost. */
export function renderThumbnailWhenBack(params: ShaderParams, preview: PreviewImage, maxDimension: number): Promise<ImageData> {
  return withDeveloperWhenBack((d) => thumbnailOf(d, params, preview, maxDimension));
}

function thumbnailOf(developer: OffscreenDeveloper, params: ShaderParams, preview: PreviewImage, maxDimension: number): ImageData {
  const outW = params.lens.outputWidth;
  const outH = params.lens.outputHeight;
  const longEdge = Math.min(maxDimension, Math.max(preview.width, preview.height));
  const scale = longEdge / Math.max(outW, outH);
  const w = Math.max(1, Math.round(outW * scale));
  const h = Math.max(1, Math.round(outH * scale));
  const samples = developer.renderPreview(params, preview, w, h);
  const rgba = new Uint8ClampedArray(w * h * 4);
  for (let i = 0; i < w * h; i++) {
    rgba[i * 4] = to8(samples[i * 4]);
    rgba[i * 4 + 1] = to8(samples[i * 4 + 1]);
    rgba[i * 4 + 2] = to8(samples[i * 4 + 2]);
    rgba[i * 4 + 3] = 255;
  }
  return new ImageData(rgba, w, h);
}

/**
 * Develops the part [region] of the picture (output pixels, as `params.lens.outputWidth` x `outputHeight`) from
 * [preview] into a [width] x [height] image: the fit view's pixels for that area. Calls in a row on one preview
 * upload it once.
 */
export function renderRegion(params: ShaderParams, preview: PreviewImage, region: PixelRect, width: number, height: number): ImageData {
  return withDeveloper((d) => regionOf(d, params, preview, region, width, height));
}

/** [renderRegion] that waits for graphics that were lost. */
export function renderRegionWhenBack(params: ShaderParams, preview: PreviewImage, region: PixelRect, width: number, height: number): Promise<ImageData> {
  return withDeveloperWhenBack((d) => regionOf(d, params, preview, region, width, height));
}

function regionOf(developer: OffscreenDeveloper, params: ShaderParams, preview: PreviewImage, region: PixelRect, width: number, height: number): ImageData {
  const samples = developer.renderPreviewRegion(params, preview, region, width, height);
  const rgba = new Uint8ClampedArray(width * height * 4);
  for (let i = 0; i < width * height; i++) {
    rgba[i * 4] = to8(samples[i * 4]);
    rgba[i * 4 + 1] = to8(samples[i * 4 + 1]);
    rgba[i * 4 + 2] = to8(samples[i * 4 + 2]);
    rgba[i * 4 + 3] = 255;
  }
  return new ImageData(rgba, width, height);
}
