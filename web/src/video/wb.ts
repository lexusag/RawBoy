import { WhiteBalance } from '../engine/color/WhiteBalance';
import type { M3 } from '../engine/color/Mat3';

/** The white balance the Warmth slider moves from, as RawBoy Video on Android does (VideoViewModel.rebuildShaderParams). */
export const WARMTH_BASE_KELVIN = 5500;
/** Kelvin per Warmth step (Android: 45). */
export const WARMTH_KELVIN_PER_STEP = 45;
export const WARMTH_RANGE = 30;
/** Tint runs in the engine's own units (+ = more magenta); a narrower range than Pro's, enough for a clip. */
export const TINT_RANGE = 50;

const IDENTITY: M3 = [1, 0, 0, 0, 1, 0, 0, 0, 1];

/**
 * Rec.2020 -> Rec.2020 matrix for the player's Warmth (+ = warmer, -30..30, 45 K a step around 5500 K, as on Android)
 * and Tint (+ = more magenta). The identity when both are 0.
 */
export function warmthMatrix(warmth: number, tint: number): M3 {
  const w = Math.min(WARMTH_RANGE, Math.max(-WARMTH_RANGE, warmth));
  const t = Math.min(TINT_RANGE, Math.max(-TINT_RANGE, tint));
  if (w === 0 && t === 0) return IDENTITY;
  const kelvin = Math.min(12000, Math.max(2000, WARMTH_BASE_KELVIN + w * WARMTH_KELVIN_PER_STEP));
  return WhiteBalance.rebalanceMatrix(WhiteBalance.xyFromTempTint(WARMTH_BASE_KELVIN, 0), WhiteBalance.xyFromTempTint(kelvin, t));
}
