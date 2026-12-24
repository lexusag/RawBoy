import { describe, expect, it } from 'vitest';
import { developParams } from '../develop/DevelopParams';
import { decodeEdits, encodeEdits } from '../develop/Edits';
import { FLARE_TYPES, MAX_FLARES, flareAngle, flareTint, packFlares, parseFlares, randomFlare } from '../develop/LensFlares';
import { capturePreset, PRESET_GROUPS } from '../develop/Presets';
import lensFlare from '../../../../shaders/lens_flare.glsl?raw';

describe('lens flares', () => {
  it('draws the same flare from the same seed, for every type', () => {
    for (const t of FLARE_TYPES) {
      const { id: _a, ...a } = randomFlare(t, 1.5, 0.37);
      const { id: _b, ...b } = randomFlare(t, 1.5, 0.37);
      expect(a).toEqual(b);
      expect(a.type).toBe(t);
    }
    // Printed for the Swift port (LensFlaresTests.swift).
    const f = randomFlare('ghosts', 1.5, 0.37);
    expect([f.x, f.y, f.size, f.seed].map((v) => v.toFixed(5))).toMatchInlineSnapshot(`
      [
        "0.86365",
        "0.31121",
        "0.60684",
        "0.15208",
      ]
    `);
    expect([f.angle, f.softness]).toMatchInlineSnapshot(`
      [
        167,
        31,
      ]
    `);
  });

  it('numbers the types as the shader does', () => {
    const names: Record<string, string> = { STAR: 'star', GHOSTS: 'ghosts', HOOP: 'hoop', VEIL: 'veil', STREAK: 'streak', RAINBOW: 'rainbow', APERTURE: 'aperture', ORBS: 'orbs', BALL: 'ball', CRESCENTS: 'crescents', DOTS: 'dots', RAYS: 'rays' };
    for (const [glsl, ts] of Object.entries(names)) expect(lensFlare).toMatch(new RegExp(`LF_${glsl} = ${FLARE_TYPES.indexOf(ts as (typeof FLARE_TYPES)[number])};`));
  });

  it('throws its ghosts through the middle of the photo', () => {
    expect(flareAngle(0, 0.5, 1.5)).toBeCloseTo(0, 6);
    expect(flareAngle(0.5, 0, 1.5)).toBeCloseTo(90, 6);
    expect(flareAngle(0.5, 0.5, 1.5)).toBe(0);
  });

  it('packs what shows, in image pixels', () => {
    const f = { ...randomFlare('star', 1.5, 0.2), x: 0.25, y: 0.5, angle: 90, size: 0.5, intensity: 60 };
    const u = packFlares([{ ...f, enabled: false }, f, { ...f, intensity: 0 }], 4000, 3000);
    expect(u.count).toBe(1);
    expect([u.at[0], u.at[1]]).toEqual([1000, 1500]);
    expect(u.at[2]).toBeCloseTo(1 / 2000, 9);
    expect(u.form[0]).toBeCloseTo(0, 6);
    expect(u.form[1]).toBeCloseTo(1, 6);
    expect(u.look[0]).toBeCloseTo(1, 6);
    expect(packFlares(Array(9).fill(f), 4000, 3000).count).toBe(MAX_FLARES);
    expect(flareTint(0)[0]).toBe(1);
  });

  it('stays in edits, is cleaned when read, and never goes into presets', () => {
    const defaults = developParams();
    const flares = [{ ...randomFlare('hoop', 1.5, 0.6), hide: true }];
    const params = { ...defaults, flares };
    const back = decodeEdits(encodeEdits(params, defaults)!, defaults)!.flares;
    expect({ ...back[0], id: '', seed: 0, size: 0, x: 0, y: 0 }).toEqual({ ...flares[0], id: '', seed: 0, size: 0, x: 0, y: 0 });
    expect(back[0].x).toBeCloseTo(flares[0].x, 4);
    expect(parseFlares([{ type: 'nope', x: 0, y: 0 }, { type: 'ball', x: 0.5, y: 0.5, size: 99, hue: 'x' }])).toMatchObject([{ type: 'ball', size: 3, hue: 30, hide: false }]);
    expect(JSON.stringify(capturePreset('All', params, PRESET_GROUPS.map((g) => g.key)))).not.toContain('hoop');
    expect(decodeEdits(encodeEdits({ ...defaults, exposure: 1 }, defaults)!, defaults)!.flares).toEqual([]);
  });
});
