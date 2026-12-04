import { describe, expect, it } from 'vitest';
import { developParams } from '../develop/DevelopParams';
import { foundHealSpots, findMinScore } from '../develop/HealSpots';
import { applyPreset, autoFieldsOf, capturePreset, decodePresets, encodePresets, findsHeals, layerPreset } from '../develop/Presets';

const params = () => ({ ...developParams(), exposure: 0.7, saturation: 12, grain: 30, temperature: 5000, denoise: 40 });

describe('presets that measure on each photo', () => {
  it('keeps Auto parts and finds through the file, only for groups it holds', () => {
    const p = capturePreset('Portrait', params(), ['light', 'color', 'detail'], undefined, { parts: ['light', 'color', 'denoise'], bumps: 70 });
    expect(p.auto).toEqual({ parts: ['light', 'color'], bumps: 70 });
    const [back] = decodePresets(encodePresets([p]));
    expect(back.auto).toEqual({ parts: ['light', 'color'], bumps: 70 });
    expect(findsHeals(back)).toBe(true);
    // Values are saved too, for apps that don't measure.
    expect(back.values.exposure).toBe(0.7);
  });

  it('drops a bad or empty auto object', () => {
    const text = JSON.stringify({ format: 'rawboy-preset', version: 1, name: 'x', groups: ['light'], values: { exposure: 1 }, auto: { parts: ['nope'], bumps: 'a' } });
    expect(decodePresets(text)[0].auto).toBeUndefined();
    const clamped = JSON.stringify({ format: 'rawboy-preset', version: 1, name: 'x', groups: [], values: {}, auto: { spots: 250 } });
    expect(decodePresets(clamped)[0].auto).toEqual({ parts: [], spots: 100 });
  });

  it('leaves measured fields to the photo and copies the rest', () => {
    const p = capturePreset('Look', params(), ['light', 'color', 'detail'], undefined, { parts: ['light'] });
    expect([...autoFieldsOf(p)]).toEqual(['exposure', 'contrast', 'highlights', 'shadows', 'whites', 'blacks']);
    const target = { ...developParams(), exposure: -0.3, saturation: 0, grain: 0 };
    const out = applyPreset(p, target);
    expect(out.exposure).toBe(-0.3); // measured: the photo's (Auto's base, or Pro's measurement on top)
    expect(out.saturation).toBe(12);
    expect(out.grain).toBe(30);
  });

  it('layers: the upper preset decides for its groups and finds', () => {
    const under = capturePreset('A', params(), ['light', 'whiteBalance'], undefined, { parts: ['light', 'whiteBalance'], spots: 50 });
    const over = capturePreset('B', params(), ['light'], undefined, { parts: [], bumps: 80 });
    expect(layerPreset(under, over).auto).toEqual({ parts: ['whiteBalance'], bumps: 80, spots: 50 });
  });

  it('finds bumps and spots by sensitivity', () => {
    // (x, y, radius, score): a bump at 3.5, a dark spot at 4.5, a dark spot at 3.2
    const found = new Float32Array([100, 100, -3, 3.5, 300, 200, 3, 4.5, 500, 300, 3, 3.2]);
    expect(findMinScore(100)).toBe(3);
    expect(findMinScore(0)).toBe(5);
    const both = foundHealSpots(found, 600, 400, [], { bumps: findMinScore(100), spots: findMinScore(50) });
    expect(both.map((s) => s.mode)).toEqual(['relief', 'spot']);
    expect(foundHealSpots(found, 600, 400, [], { spots: findMinScore(100) })).toHaveLength(2);
  });
});
