import { describe, expect, it } from 'vitest';
import { developParams } from '../develop/DevelopParams';
import { decodeEdits, encodeEdits } from '../develop/Edits';
import {
  DEFAULT_HEAL_FEATHER,
  DEFAULT_HEAL_MODE,
  DEFAULT_HEAL_OPACITY,
  HEAL_RADIUS_MAX,
  HEAL_RADIUS_MIN,
  MAX_HEAL_SPOTS,
  bumpHealSpots,
  healKey,
  newHealSpot,
  packHealStrokes,
  parseHealSpots,
} from '../develop/HealSpots';
import { capturePreset, PRESET_GROUPS } from '../develop/Presets';

describe('healing brush spots', () => {
  it('packs unified polyline strokes with mode, opacity, feather, source and full pixel points', () => {
    const heal = { ...newHealSpot(0.1, 0.5, 0.01, null, 70, 85, 'heal'), path: [0.2, 0.5, 0.3, 0.6] };
    const clone = newHealSpot(0.5, 0.5, 0.0001, [0.75, 0.25], 40, 60, 'clone');
    const spot = newHealSpot(0.8, 0.2, 0.02, null, 100, 100, 'spot');
    const packed = packHealStrokes([heal, clone, spot], 4000, 3000);
    // Stroke 1: 3 points -> 8 + 6 = 14 floats
    expect(Array.from(packed.slice(0, 14))).toEqual(
      [3, 40, 0, 0, 0, 0.7, 0.85, 0, 400, 1500, 800, 1500, 1200, 1800].map(Math.fround),
    );
    // Stroke 2: 1 point -> 8 + 2 = 10 floats
    expect(Array.from(packed.slice(14, 24))).toEqual(
      [1, 2, 1, 3000, 750, 0.4, 0.6, 1, 2000, 1500].map(Math.fround),
    );
    // Stroke 3: 1 point -> 10 floats
    expect(Array.from(packed.slice(24, 34))).toEqual(
      [1, 80, 0, 0, 0, 1, 1, 2, 3200, 600].map(Math.fround),
    );
  });

  it('keeps edits sidecars lossless and brings untrusted values into range', () => {
    const defaults = developParams();
    const edited = developParams({
      healSpots: [
        { ...newHealSpot(0.1, 0.2, 0.01, [0.3, 0.4], 25, 75, 'clone'), path: [0.12, 0.21, 0.15, 0.2] },
        newHealSpot(0.9, 0.8, 0.02, null, 80, 100, 'spot'),
      ],
    });
    const back = decodeEdits(encodeEdits(edited, defaults)!, defaults)!;
    expect(back.healSpots.map(({ id: _, ...s }) => s)).toEqual(edited.healSpots.map(({ id: _, ...s }) => s));
    expect(encodeEdits(defaults, defaults)).toBeNull();
    const parsed = parseHealSpots([
      { x: 2, y: -1, radius: 5, source: [9, 0.5], feather: 300, opacity: 150, mode: 'clone' },
      { x: 'a' },
      null,
      { x: 0.5, y: 0.5, radius: 0, source: [1] }, // legacy JSON without mode/opacity
    ]);
    expect(parsed).toHaveLength(2);
    expect(parsed[0]).toMatchObject({ x: 1, y: 0, radius: HEAL_RADIUS_MAX, source: [1, 0.5], feather: 100, opacity: 100, mode: 'clone' });
    expect(parsed[1]).toMatchObject({ radius: HEAL_RADIUS_MIN, source: null, feather: DEFAULT_HEAL_FEATHER, opacity: DEFAULT_HEAL_OPACITY, mode: DEFAULT_HEAL_MODE, path: [] });
    expect(parseHealSpots(Array.from({ length: MAX_HEAL_SPOTS + 9 }, () => ({ x: 0.5, y: 0.5, radius: 0.01 })))).toHaveLength(MAX_HEAL_SPOTS);
    expect(parseHealSpots('nope')).toEqual([]);
    expect(parseHealSpots([{ x: 0.5, y: 0.5, radius: 0.01, path: [0.1, 0.2, 'a', 3, 0.4] }])[0].path).toEqual([0.1, 0.2, 0, 1]);
  });

  it('is in no preset group, and its key ignores ids but not positions, mode or opacity', () => {
    const p = developParams({ healSpots: [newHealSpot(0.1, 0.2, 0.01, null)] });
    for (const g of PRESET_GROUPS) expect(g.fields as readonly string[]).not.toContain('healSpots');
    expect(capturePreset('x', p, PRESET_GROUPS.map((g) => g.key)).values).not.toHaveProperty('healSpots');
    const a = newHealSpot(0.1, 0.2, 0.01, null);
    expect(healKey([a])).toBe(healKey([{ ...a, id: 'other' }]));
    expect(healKey([a])).not.toBe(healKey([{ ...a, x: 0.11 }]));
    expect(healKey([a])).not.toBe(healKey([{ ...a, source: [0.1, 0.2] }]));
    expect(healKey([a])).not.toBe(healKey([{ ...a, path: [0.2, 0.2] }]));
    expect(healKey([a])).not.toBe(healKey([{ ...a, mode: 'clone' }]));
    expect(healKey([a])).not.toBe(healKey([{ ...a, opacity: 50 }]));
    expect(healKey([])).toBe('');
  });

  it('keeps Bump (relief) spots through JSON and packs them as mode 3', () => {
    const [s] = parseHealSpots([{ x: 0.5, y: 0.5, radius: 0.01, mode: 'relief' }]);
    expect(s.mode).toBe('relief');
    expect(packHealStrokes([s], 600, 400)[7]).toBe(3);
    expect(healKey([s])).not.toBe(healKey([{ ...s, mode: 'spot' }]));
  });

  it('turns detected shadowed bumps (negative radius) into Bump spots, once', () => {
    // (x, y, radius, score): a bump, a dark spot, a faint bump, a bump on top of the first
    const found = new Float32Array([300, 200, -3, 6, 100, 100, 3, 9, 50, 50, -3, 2, 302, 201, -3, 5]);
    const spots = bumpHealSpots(found, 600, 400, []);
    expect(spots).toHaveLength(1);
    expect(spots[0].mode).toBe('relief');
    expect(spots[0].x).toBeCloseTo(0.5);
    expect(spots[0].y).toBeCloseTo(0.5);
    expect(spots[0].radius * 600).toBeCloseTo(6); // syncHealing's disc for a detected blemish: 2 x |radius|
    expect(spots[0].source).toBeNull();
    // Finding again adds nothing new.
    expect(bumpHealSpots(found, 600, 400, spots)).toHaveLength(0);
  });
});
