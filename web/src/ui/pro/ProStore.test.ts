import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { developParams, type DevelopParams } from '../../engine/develop/DevelopParams';
import { newLightLeak } from '../../engine/develop/LightLeaks';
import { clearCopiedEdits } from '../common/EditClipboard';
import { ProStore } from './ProStore';

beforeEach(() => {
  vi.stubGlobal('cancelAnimationFrame', () => {});
});
afterEach(() => vi.unstubAllGlobals());

function setupStore() {
  const store = new ProStore();
  let defaults = developParams({ temperature: 5500, tint: 10 });
  vi.spyOn(store.session, 'open').mockImplementation(async (file, initial) => {
    const params = initial(defaults);
    const name = 'name' in file ? file.name : 'photo';
    return { description: `${name} · 100 ISO`, params, defaults };
  });
  vi.spyOn(store.session, 'setParams').mockImplementation(() => {});
  vi.spyOn(store.session, 'selectLut').mockImplementation(() => {});
  vi.spyOn(store.session, 'selectFilm').mockImplementation(() => {});
  return {
    store,
    setNextDefaults: (d: Partial<DevelopParams>) => {
      defaults = developParams(d);
    },
  };
}

describe('ProStore.copyPreviousEdits', () => {
  it('is a no-op before a second photo is opened', async () => {
    const { store } = setupStore();
    store.copyPreviousEdits();
    expect(store.state.previousFileName).toBeNull();

    await store.open(new File([], 'first.dng'));
    expect(store.state.previousFileName).toBeNull();
    store.update({ ...store.state.params, exposure: 1.5 });
    store.copyPreviousEdits();
    expect(store.state.params.exposure).toBe(1.5);
  });

  it('copies edits from the previous photo as one undo step, keeping the current photo geometry and local tools', async () => {
    const { store, setNextDefaults } = setupStore();
    await store.open(new File([], 'first.dng'));
    store.update({ ...store.state.params, exposure: 1.25, contrast: 20, film: 'portra400' });

    setNextDefaults({ temperature: 6500, tint: -5 });
    const leak = newLightLeak(0.5, 0.5, 'glow');
    const secondParams = developParams({
      temperature: 6500,
      tint: -5,
      exposure: -0.5,
      rotation: 1,
      cropLeft: 0.1,
      cropTop: 0.1,
      cropRight: 0.9,
      cropBottom: 0.9,
      leaks: [leak],
    });
    await store.open(new File([], 'second.dng'), secondParams);

    expect(store.state.previousFileName).toBe('first.dng');
    expect(store.state.params.exposure).toBe(-0.5);

    store.copyPreviousEdits();

    expect(store.state.params.exposure).toBe(1.25);
    expect(store.state.params.contrast).toBe(20);
    expect(store.state.params.film).toBe('portra400');
    // White balance was not edited on first.dng, so second.dng keeps its own as-shot WB.
    expect(store.state.params.temperature).toBe(6500);
    expect(store.state.params.tint).toBe(-5);
    // Geometry and local tools on second.dng are preserved.
    expect(store.state.params.rotation).toBe(1);
    expect(store.state.params.cropLeft).toBe(0.1);
    expect(store.state.params.leaks).toEqual([leak]);
    expect(store.state.message).toBe('Copied edits from first.dng');
    expect(store.state.canUndo).toBe(true);

    store.undo();
    expect(store.state.params.exposure).toBe(-0.5);
  });

  it('copies white balance when the user changed it on the previous photo', async () => {
    const { store, setNextDefaults } = setupStore();
    await store.open(new File([], 'first.dng'));
    store.update({ ...store.state.params, temperature: 4800, tint: 18 });

    setNextDefaults({ temperature: 6500, tint: -5 });
    await store.open(new File([], 'second.dng'), developParams({ temperature: 6500, tint: -5 }));
    store.copyPreviousEdits();

    expect(store.state.params.temperature).toBe(4800);
    expect(store.state.params.tint).toBe(18);
  });

  it('keeps the previous photo when the current photo is reopened', async () => {
    const { store } = setupStore();
    await store.open(new File([], 'first.dng'));
    store.update({ ...store.state.params, exposure: 1.5 });

    await store.open(new File([], 'second.dng'), developParams({ exposure: 0 }));
    expect(store.state.previousFileName).toBe('first.dng');

    // Reopening second.dng (e.g. from Auto) should not overwrite first.dng as the previous photo.
    await store.open(new File([], 'second.dng'), developParams({ exposure: -0.75 }));
    expect(store.state.previousFileName).toBe('first.dng');

    store.copyPreviousEdits();
    expect(store.state.params.exposure).toBe(1.5);
  });

  it('carries depthBlur and depthFalloff while keeping the new photo default depthFocus, and supports pickDepth', async () => {
    const { store, setNextDefaults } = setupStore();
    await store.open(new File([], 'first.dng'));
    store.update({ ...store.state.params, depthBlur: 45, depthFocus: 15, depthFalloff: 65 });

    setNextDefaults({ depthFocus: 32 });
    await store.open(new File([], 'second.dng'), developParams({ depthFocus: 32 }));
    store.copyPreviousEdits();

    expect(store.state.params.depthBlur).toBe(45);
    expect(store.state.params.depthFalloff).toBe(65);
    expect(store.state.params.depthFocus).toBe(32);

    vi.spyOn(store.session, 'pickDepth').mockReturnValue(24);
    store.pickDepth(100, 120);
    expect(store.state.params.depthFocus).toBe(24);
  });
});

describe('ProStore.copyEdits / pasteEdits', () => {
  it('copies the default groups from one photo and pastes them as one undo step, keeping geometry and lens', async () => {
    const { store } = setupStore();
    clearCopiedEdits();
    await store.open(new File([], 'first.dng'));
    store.update({ ...store.state.params, exposure: 1.5, saturation: 20, rotation: 1, lensDistortion: 30, grain: 40 });
    store.copyEdits();
    await store.open(new File([], 'second.dng'));
    store.update({ ...store.state.params, exposure: 0, saturation: 0, grain: 0, lensDistortion: 0 }); // edits carry over by themselves
    store.pasteEdits();
    const p = store.state.params;
    expect(p.exposure).toBe(1.5);
    expect(p.saturation).toBe(20);
    expect(p.rotation).toBe(0); // geometry never
    expect(p.lensDistortion).toBe(0); // Lens is off by default
    expect(p.grain).toBe(0); // so is Detail
    store.undo();
    expect(store.state.params.exposure).toBe(0);
  });

  it('copies only the chosen groups', async () => {
    const { store } = setupStore();
    clearCopiedEdits();
    await store.open(new File([], 'first.dng'));
    store.update({ ...store.state.params, exposure: 1.5, saturation: 20, grain: 40 });
    store.copyEdits(['detail']);
    await store.open(new File([], 'second.dng'));
    store.update({ ...store.state.params, exposure: 0, saturation: 0, grain: 0 });
    store.pasteEdits();
    expect(store.state.params.grain).toBe(40);
    expect(store.state.params.exposure).toBe(0);
  });

  it('says so when nothing was copied', async () => {
    const { store } = setupStore();
    clearCopiedEdits();
    await store.open(new File([], 'first.dng'));
    store.pasteEdits();
    expect(store.state.message).toMatch(/Nothing copied/);
  });
});

describe('ProStore auto denoise toggle', () => {
  it('keeps denoise and sharpening on Exposure (debounced), keeps through Undo, and turns off on a hand-set value', async () => {
    vi.useFakeTimers();
    vi.stubGlobal('window', { setTimeout: (f: () => void, ms: number) => setTimeout(f, ms) });
    try {
      const { autoNoiseSettings } = await import('../../engine/auto/analysis/AutoTone');
      const { store } = setupStore();
      await store.open(new File([], 'night.dng'));
      const noise = { luma: 0.008, chroma: 0.01 };
      (store.session as unknown as { measuredNoise: typeof noise }).measuredNoise = noise;
      const noiseOf = (p: DevelopParams) => [p.denoise, p.colorDenoise, p.sharpening];

      await store.toggleAutoDenoise();
      expect(store.state.autoDenoise).toBe(true);
      expect(noiseOf(store.state.params)).toEqual(autoNoiseSettings(noise, 0, 0, 0));

      // A drag: the denoise follows once it rests, not on every step.
      store.update({ ...store.state.params, exposure: 1.5 });
      expect(noiseOf(store.state.params)).toEqual(autoNoiseSettings(noise, 0, 0, 0));
      vi.advanceTimersByTime(120);
      expect(noiseOf(store.state.params)).toEqual(autoNoiseSettings(noise, 0, 1.5, 0));
      expect(store.state.params.colorDenoise!).toBeGreaterThan(autoNoiseSettings(noise, 0, 0, 0)[1]!);

      // Undo brings back an edit that had the auto values: the toggle stays on.
      store.undo();
      expect(store.state.params.exposure).toBe(0);
      expect(store.state.autoDenoise).toBe(true);
      expect(noiseOf(store.state.params)).toEqual(autoNoiseSettings(noise, 0, 0, 0));

      // Sharpening set by hand turns it off, and Exposure no longer moves the denoise.
      store.update({ ...store.state.params, sharpening: 40 });
      expect(store.state.autoDenoise).toBe(false);
      const before = store.state.params.denoise;
      store.update({ ...store.state.params, exposure: 2 });
      vi.advanceTimersByTime(200);
      expect(store.state.params.denoise).toBe(before);
      expect(store.state.params.sharpening).toBe(40);
    } finally {
      vi.useRealTimers();
    }
  });
});
