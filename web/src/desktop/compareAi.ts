import { AI_DENOISE_TILE, runAiDenoise, runAiDenoiseInPage, type AiProvider } from '../engine/retouch/AiDenoiser';
import type { AiDenoiseRun } from '../engine/retouch/AiHost';
import { estimateDepth, estimateInPage } from '../engine/retouch/DepthEstimator';
import { RawImage } from '../engine/raw/RawImage';
import { halfToFloat } from '../engine/util/half';
import type { Platform } from '../platform/platform';

export interface AiComparison {
  network: string;
  /** How far the app's answer is from the page's: on average and at most, of white = 1 (depth: of near to far = 1). */
  average: number;
  most: number;
  /** Milliseconds, with the network loaded. */
  native: number;
  web: number;
  /** What ran them, where known. */
  by?: [native: AiProvider, web: AiProvider];
}

/** Runs AI denoise on a tile from the middle of the photo at [path], and the depth estimate on all of it, in the app and in the page. */
export async function compareAi(platform: Platform, path: string): Promise<AiComparison[]> {
  const image = await RawImage.open(await platform.file(path), 0, false);
  try {
    const [width, height] = [Math.min(AI_DENOISE_TILE, image.width), Math.min(AI_DENOISE_TILE, image.height)];
    const tile = await image.copyTile({ x: (image.width - width) >> 1, y: (image.height - height) >> 1, width, height });
    const denoised = (run: typeof runAiDenoise) => warm((): AiDenoiseRun['promise'] => run(tile, width, height).promise);
    const native = await denoised(runAiDenoise);
    const web = await denoised(runAiDenoiseInPage);
    const by: [AiProvider, AiProvider] = [native.result.provider, web.result.provider];
    if (by[0] !== 'directml' && by[0] !== 'cpu') throw new Error('The app did not run AI denoise');
    const all: AiComparison[] = [
      { network: 'AI denoise', ...apart(native.result.pixels, web.result.pixels, halfToFloat), native: native.ms, web: web.ms, by },
    ];
    const base = await image.createPreview(512);
    const ours = await warm(() => estimateDepth(base, null));
    const theirs = await warm(() => estimateInPage(base, null));
    all.push({ network: 'Depth', ...apart(ours.result.data, theirs.result.data, (v) => v / 255), native: ours.ms, web: theirs.ms });
    return all;
  } finally {
    image.close();
  }
}

/** The second of two runs: the first loads the network. */
async function warm<T>(work: () => Promise<T>) {
  await work();
  const t0 = performance.now();
  const result = await work();
  return { result, ms: Math.round(performance.now() - t0) };
}

function apart(a: ArrayLike<number>, b: ArrayLike<number>, value: (v: number) => number) {
  if (a.length !== b.length) throw new Error(`${a.length} values against ${b.length}`);
  let sum = 0;
  let most = 0;
  for (let i = 0; i < a.length; i++) {
    const d = Math.abs(value(a[i]) - value(b[i]));
    sum += d;
    most = Math.max(most, d);
  }
  return { average: sum / a.length, most };
}
