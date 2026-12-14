/**
 * Denoise for RAW-take exports (shaders/video_denoise.frag): the strength presets and the noise model the shader's
 * thresholds come from. Port of the engine's rawvideo/VideoDenoise.kt (RawBoy Video's export): keep the two in step,
 * their tests check the same numbers.
 */

export type VideoDenoiseLevel = 'off' | 'auto' | 'strong';

export const VIDEO_DENOISE_LEVELS: { id: VideoDenoiseLevel; label: string }[] = [
  { id: 'off', label: 'Off' },
  { id: 'auto', label: 'Auto' },
  { id: 'strong', label: 'Strong' },
];

/** The shader's two strengths: the history's largest weight and the spatial filter's radius in noise sigmas. */
export interface VideoDenoiseStrength {
  temporal: number;
  spatial: number;
}

/** Null = off. Auto keeps a still picture's noise at about 40 % (temporal 0.7), Strong at about 30 %. */
export function denoiseStrength(level: VideoDenoiseLevel): VideoDenoiseStrength | null {
  if (level === 'auto') return { temporal: 0.7, spatial: 1 };
  if (level === 'strong') return { temporal: 0.85, spatial: 1.3 };
  return null;
}

/**
 * The sensor's noise for a frame without SENSOR_NOISE_PROFILE (older takes): variance = S·x + O of the 0..1 raw
 * signal, fitted on Pixel 9 Pro DNGs (ISO 22, 483, 1410).
 */
export function fallbackNoiseProfile(iso: number): [number, number] {
  const i = Math.max(iso, 1);
  return [7.3e-7 * i, 7e-7 + 2.3e-9 * i];
}

/** The noise profile to use: the frame's own when it has one, else [fallbackNoiseProfile]. */
export function noiseProfileOf(profile: number[] | undefined, iso: number): [number, number] {
  if (profile && profile.length >= 2 && profile[0] > 0 && Number.isFinite(profile[0]) && Number.isFinite(profile[1])) {
    return [profile[0], Math.max(0, profile[1])];
  }
  return fallbackNoiseProfile(iso);
}

const LUMA = [0.2627, 0.678, 0.0593];

/**
 * Per-channel noise variance of the developed frame, A·luminance + B, from the sensor's noise profile [s], [o] (of the
 * 0..1 raw signal), the white balance [wb] (largest 1), the camera → Rec.2020 matrix [m] (row-major, after white
 * balance) and the gain [scale] the frame is developed at. Assumes a grey neighbourhood (each white-balanced channel
 * equal); [binned] = 2×2 binning, where green is the mean of two samples.
 */
export function videoNoiseModel(s: number, o: number, wb: number[], m: number[], scale: number, binned: boolean): { a: number[]; b: number[] } {
  const count = [1, binned ? 2 : 1, 1];
  // Luminance of a white-balanced grey of 1 through the matrix: luminance y = scale · g · greyLuma.
  let greyLuma = 0;
  for (let r = 0; r < 3; r++) greyLuma += LUMA[r] * (m[r * 3] + m[r * 3 + 1] + m[r * 3 + 2]);
  greyLuma = Math.max(greyLuma, 1e-6);
  const a = [0, 0, 0], b = [0, 0, 0];
  for (let r = 0; r < 3; r++) {
    for (let j = 0; j < 3; j++) {
      const k = (m[r * 3 + j] * m[r * 3 + j]) / count[j];
      // Raw signal x_j = g / wb_j; the channel's variance S·x_j + O, times (wb_j · m_rj · scale)².
      a[r] += k * wb[j];
      b[r] += k * wb[j] * wb[j];
    }
    a[r] *= (scale * s) / greyLuma;
    b[r] *= scale * scale * o;
  }
  return { a, b };
}
