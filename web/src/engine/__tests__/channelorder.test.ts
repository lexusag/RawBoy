import { describe, expect, it } from 'vitest';
import { beforeChannelOrder, channelOrderMatrix, CHANNEL_ORDERS } from '../color/ChannelOrder';
import { Mat3 } from '../color/Mat3';
import { REC2020_TO_SRGB } from '../color/PrimariesTrack';
import { developParams } from '../develop/DevelopParams';
import { decodeEdits, encodeEdits } from '../develop/Edits';
import { applyPreset, capturePreset, decodePresets, encodePresets } from '../develop/Presets';
import { ShaderParams } from '../gl/ShaderParams';
import { LensInfo } from '../lens/LensInfo';
import { LensTransform } from '../lens/LensTransform';

const shader = (p: Parameters<typeof developParams>[0], asShot = developParams({})) => {
  const d = developParams(p);
  return ShaderParams.from(d, asShot, null, new LensTransform(LensInfo.none(100, 100), d), null, null, null);
};
/** uWhiteBalance x rgb, as the shader does it (column-major). */
const shown = (p: ShaderParams, rgb: number[]) => [0, 1, 2].map((r) => [0, 1, 2].reduce((s, c) => s + p.whiteBalance[c * 3 + r] * rgb[c], 0));

const close = (a: readonly number[], b: readonly number[], digits = 5) => a.forEach((v, i) => expect(v).toBeCloseTo(b[i], digits));
/** What [m] (on linear Rec.2020) does to a linear sRGB colour. */
const inSrgb = (m: number[], rgb: number[]) => Mat3.apply(REC2020_TO_SRGB, Mat3.apply(m, Mat3.apply(Mat3.inverse(REC2020_TO_SRGB), rgb)));

describe('channel order', () => {
  it('shows the channels its name lists', () => {
    const named = { r: 1, g: 2, b: 3 };
    for (const { key } of CHANNEL_ORDERS) {
      close(inSrgb(channelOrderMatrix(key), [1, 2, 3]), [...key].map((c) => named[c as 'r']));
      close(Mat3.apply(channelOrderMatrix(key), [0.18, 0.18, 0.18]), [0.18, 0.18, 0.18]);
    }
    expect(channelOrderMatrix(undefined)).toEqual(Mat3.diagonal(1, 1, 1));
  });

  it('acts after white balance and keeps what it made neutral', () => {
    const plain = shown(shader({ temperature: 3200, tint: 20 }), [0.1, 0.3, 0.6]);
    const swapped = shown(shader({ temperature: 3200, tint: 20, channelOrder: 'bgr' }), [0.1, 0.3, 0.6]);
    close(swapped, Mat3.apply(channelOrderMatrix('bgr'), plain));
  });

  it('leaves light added before it its own colour', () => {
    for (const { key } of CHANNEL_ORDERS) {
      const [r, g, b] = Mat3.apply(channelOrderMatrix(key), beforeChannelOrder(key, [1, 2, 4]));
      expect(r < g && g < b).toBe(true);
    }
    const flare = shader({ anamorphic: 50, anamorphicColor: 'blue', anamorphicGhosts: true, channelOrder: 'bgr' });
    [1.45, 0.9, 0.7, 1].forEach((v, i) => expect(flare.anamorphicTint[i]).toBeCloseTo(v, 5));
  });

  it('is kept in edits and in Color presets; unknown orders are skipped', () => {
    const p = developParams({ channelOrder: 'gbr' });
    expect(decodeEdits(encodeEdits(p, developParams({}))!, developParams({}))!.channelOrder).toBe('gbr');
    const preset = decodePresets(encodePresets([capturePreset('IR', p, ['color'])]))[0];
    expect(applyPreset(preset, developParams({})).channelOrder).toBe('gbr');
    expect(applyPreset({ ...preset, values: { channelOrder: 'rrr' } }, p).channelOrder).toBe('gbr');
  });
});
