import { describe, expect, it } from 'vitest';
import { developParams } from '../develop/DevelopParams';
import { PRESET_FORMAT, applyPreset, capturePreset, decodePresets, encodePresets } from '../develop/Presets';
import { blemishesToHeal } from '../session/PhotoSession';

/** Automatic healing amounts travel in their own preset group, so one preset heals a series of the same face. */
describe('Healing preset group', () => {
  it('holds Auto spots and Auto bumps, and nothing else', () => {
    const p = capturePreset('Face', developParams({ blemishRemoval: 60, bumpRemoval: 40, exposure: 1, skinRetouch: 20 }), ['healing']);
    const out = applyPreset(decodePresets(encodePresets([p]))[0], developParams({ exposure: -0.5 }));
    expect(out.blemishRemoval).toBe(60);
    expect(out.bumpRemoval).toBe(40);
    expect(out.exposure).toBe(-0.5);
    expect(out.skinRetouch).toBe(0);
  });

  it('a Retouch preset no longer carries Blemish removal', () => {
    const p = capturePreset('Retouch', developParams({ blemishRemoval: 60, portraitRetouch: 30 }), ['retouch']);
    const out = applyPreset(p, developParams({ blemishRemoval: 10 }));
    expect(out.portraitRetouch).toBe(30);
    expect(out.blemishRemoval).toBe(10);
  });

  it('an older Retouch preset holding Blemish removal (Android, iOS) gets the Healing group', () => {
    const text = JSON.stringify({ format: PRESET_FORMAT, name: 'Old', groups: ['retouch'], values: { blemishRemoval: 55, portraitRetouch: 20 } });
    const [p] = decodePresets(text);
    expect(p.groups).toContain('healing');
    const out = applyPreset(p, developParams({ bumpRemoval: 30 }));
    expect(out.blemishRemoval).toBe(55);
    expect(out.bumpRemoval).toBe(30); // not in the old file: left as it was
  });
});

describe('blemishesToHeal', () => {
  // x, y, radius (negative = shadowed bump), score
  const found = new Float32Array([0.1, 0.1, 0.01, 4.5, 0.2, 0.2, -0.02, 4.5, 0.3, 0.3, 0.01, 3.2, 0.4, 0.4, -0.02, 3.2]);
  const radii = (a: Float32Array) => Array.from({ length: a.length / 4 }, (_, i) => Math.round(a[i * 4 + 2] * 100));

  it('spots follow Auto spots, bumps follow Auto bumps', () => {
    expect(radii(blemishesToHeal(found, 50, 0))).toEqual([1]);
    expect(radii(blemishesToHeal(found, 0, 50))).toEqual([-2]);
    expect(radii(blemishesToHeal(found, 100, 50))).toEqual([1, -2, 1]);
    expect(radii(blemishesToHeal(found, 100, 100))).toEqual([1, -2, 1, -2]);
    expect(blemishesToHeal(found, 0, 0).length).toBe(0);
  });
});
