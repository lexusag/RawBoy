import { describe, expect, it } from 'vitest';
import {
  FACE_CLASS,
  faceCropFromLandmarks,
  logitsToFaceSkinMask,
  mergeParsedFace,
} from '../retouch/FaceParser';
import { guidedFilterColor } from '../retouch/SkinSegmenter';

describe('3-channel colour guided filter', () => {
  it('snaps a blurry mask to an isoluminant colour edge (where grayscale fails)', () => {
    const w = 40;
    const h = 40;
    const rgba = new Uint8ClampedArray(w * h * 4);
    const coarse = new Float32Array(w * h);

    // Left half: warm skin (210, 140, 110); Right half: cool teal shirt with the EXACT SAME luminance (~157)!
    // 0.2126*210 + 0.7152*140 + 0.0722*110 = 152.7; (80, 185, 185) -> 0.2126*80 + 0.7152*185 + 0.0722*185 = 162.7
    // Let's make them strictly isoluminant: (210, 140, 110) L=152.71 vs (94, 173, 125) L=152.74
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        const i = y * w + x;
        const isSkin = x < 20;
        rgba[i * 4] = isSkin ? 210 : 94;
        rgba[i * 4 + 1] = isSkin ? 140 : 173;
        rgba[i * 4 + 2] = isSkin ? 110 : 125;
        rgba[i * 4 + 3] = 255;
        // Coarse mask blurs over a 6-pixel band around x = 20
        coarse[i] = Math.min(1, Math.max(0, (23 - x) / 6));
      }
    }

    const refined = guidedFilterColor(rgba, coarse, w, h, 4, 1e-3);
    // Sharpens both sides of the isoluminant boundary and produces a steep step right at x = 19 -> 20
    expect(refined[20 * w + 18]).toBeGreaterThan(0.85);
    expect(refined[20 * w + 21]).toBeLessThan(0.22);
    expect(refined[20 * w + 19] - refined[20 * w + 20]).toBeGreaterThan(0.55);
  });
});

describe('FaceParser', () => {
  it('computes a padded upward-biased square crop clamped inside image bounds', () => {
    const mesh = new Float32Array(478 * 2);
    // Face spanning x in [0.4, 0.6], y in [0.3, 0.5] on a 512x512 image (span ~102 px -> crop ~220 px)
    for (let i = 0; i < 478; i++) {
      const t = i / 477;
      mesh[i * 2] = 0.4 + 0.2 * t;
      mesh[i * 2 + 1] = 0.3 + 0.2 * t;
    }
    const crop = faceCropFromLandmarks(mesh, 512, 512)!;
    expect(crop).not.toBeNull();
    expect(crop.size).toBeGreaterThanOrEqual(200);
    expect(crop.x0).toBeGreaterThanOrEqual(0);
    expect(crop.y0).toBeGreaterThanOrEqual(0);
    expect(crop.x0 + crop.size).toBeLessThanOrEqual(512);
    expect(crop.y0 + crop.size).toBeLessThanOrEqual(512);
    // Center Y should be shifted slightly above 0.4 * 512 = 204.8 to include hairlines/forehead
    expect(crop.y0 + crop.size / 2).toBeLessThan(205);
  });

  it('converts CelebAMask-HQ 19-class logits into clean faceSkin/neckSkin while excluding glasses, hair, eyes, and lips', () => {
    const w = 8;
    const h = 1;
    const C = 19;
    const logits = new Float32Array(C * w * h).fill(-8);
    const setStrong = (x: number, cls: number) => {
      logits[cls * w * h + x] = 8;
    };
    setStrong(0, FACE_CLASS.skin);
    setStrong(1, FACE_CLASS.nose);
    setStrong(2, FACE_CLASS.neck);
    setStrong(3, FACE_CLASS.eyeglasses);
    setStrong(4, FACE_CLASS.hair);
    setStrong(5, FACE_CLASS.leftEye);
    setStrong(6, FACE_CLASS.upperLip);
    setStrong(7, FACE_CLASS.background);

    const parsed = logitsToFaceSkinMask(logits, C, w, h);
    expect(parsed.faceSkin[0]).toBeGreaterThan(0.95); // skin
    expect(parsed.faceSkin[1]).toBeGreaterThan(0.95); // nose
    expect(parsed.neckSkin[2]).toBeGreaterThan(0.95); // neck
    expect(parsed.faceSkin[2]).toBeLessThan(0.01);
    // Excluded classes must all be ~0
    for (const x of [3, 4, 5, 6, 7]) {
      expect(parsed.faceSkin[x]).toBeLessThan(0.01);
      expect(parsed.neckSkin[x]).toBeLessThan(0.01);
    }
  });

  it('feathers parsed face ROI cleanly onto full-image masks with zero outside mutation', () => {
    const w = 100;
    const h = 100;
    const faceOut = new Float32Array(w * h).fill(0.5);
    const skinOut = new Float32Array(w * h).fill(0.5);
    const parsed = {
      width: 20,
      height: 20,
      faceSkin: new Float32Array(400).fill(1),
      neckSkin: new Float32Array(400).fill(0),
    };
    // Carve an eyeglasses hole right in the center of parsed faceSkin
    for (let y = 8; y < 12; y++) {
      for (let x = 8; x < 12; x++) parsed.faceSkin[y * 20 + x] = 0;
    }

    mergeParsedFace(faceOut, skinOut, { x0: 30, y0: 30, size: 40 }, parsed, w, h);
    // Outside crop box untouched
    expect(faceOut[10 * w + 10]).toBe(0.5);
    // Inside skin region replaced cleanly with 1.0
    expect(faceOut[38 * w + 38]).toBeCloseTo(1, 3);
    expect(skinOut[38 * w + 38]).toBeCloseTo(1, 3);
    // Glasses hole in center carved out cleanly to 0.0
    expect(faceOut[50 * w + 50]).toBeCloseTo(0, 3);
    expect(skinOut[50 * w + 50]).toBeCloseTo(0, 3);
    // Border margin smoothly blended between 0.5 and 1.0
    expect(faceOut[30 * w + 50]).toBeCloseTo(0.5, 2);
  });
});
