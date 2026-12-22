import type { AiDenoiseProgress, AiDenoiseResult } from './AiDenoiser';

/**
 * Runs the neural networks in place of the page's ONNX Runtime Web: the Windows app does (src/desktop/NativeAi.ts), and there is
 * none on the website. Everything around the networks stays the page's, except AI denoise's tiles.
 */
export interface AiHost {
  /** Null when it can't after all. */
  readonly ready: Promise<{ graphics: boolean } | null>;
  /** `runAiDenoise` */
  denoise(pixels: Uint16Array, width: number, height: number, onProgress?: (p: AiDenoiseProgress) => void): AiDenoiseRun;
  /** Depth Anything on [input], planes of normalised RGB: inverse depth. */
  depth(input: Float32Array<ArrayBuffer>, width: number, height: number): Promise<{ width: number; height: number; data: Float32Array }>;
}

export interface AiDenoiseRun {
  promise: Promise<AiDenoiseResult>;
  /** Rejects the promise with 'cancelled'. */
  cancel: () => void;
}

let host: AiHost | null = null;

export const setAiHost = (h: AiHost | null) => void (host = h);

/** Null on the website, in workers, and where the app can't. */
export const aiHost = async () => ((await host?.ready) ? host : null);
export const hasAiHost = () => host != null;
