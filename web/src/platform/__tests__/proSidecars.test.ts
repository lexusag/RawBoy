// RawBoy (Pro) saving every photo's edits beside it, as the Windows app has it.
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { developParams, type DevelopParams } from '../../engine/develop/DevelopParams';
import { writeEdits } from '../../engine/browse/XmpSidecar';
import { XmpSidecar } from '@rawboy/viewer/kit';
import { BrowserStore } from '../../ui/browser/BrowserStore';
import { ProStore } from '../../ui/pro/ProStore';
import { PathFile } from '../PathFile';
import { setPlatform, type Folder } from '../platform';
import { MemoryPlatform } from './MemoryPlatform';

const edits = (values: object) => JSON.stringify({ format: 'rawboy-edit', version: 1, values });

describe('edits beside the photo', () => {
  let disk: MemoryPlatform;
  let folder: Folder;
  let browser: BrowserStore;
  let store: ProStore;
  let write: ReturnType<typeof vi.spyOn>;

  beforeEach(async () => {
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
    vi.stubGlobal('window', globalThis);
    vi.stubGlobal('cancelAnimationFrame', () => {});
    vi.stubGlobal('localStorage', { getItem: () => null, setItem: () => undefined, removeItem: () => undefined });
    disk = new MemoryPlatform({ windows: true });
    setPlatform(disk);
    folder = await disk.folder('Shoot', { 'a.dng': 'a', 'b.CR2': 'b', 'c.dng': 'c' });
    write = vi.spyOn(disk.files, 'writeFileAtomic');
    browser = new BrowserStore();
    store = proStore();
  });
  afterEach(() => {
    setPlatform(null);
    vi.unstubAllGlobals();
    vi.useRealTimers();
  });

  function proStore() {
    const s = new ProStore();
    s.findSidecar = async (file) => (file instanceof PathFile ? browser.sidecarBeside(file.path) : null);
    vi.spyOn(s.session, 'open').mockImplementation(async (_, initial) => {
      const defaults = developParams({ temperature: 5500, tint: 10 });
      return { description: '', params: initial(defaults), defaults };
    });
    vi.spyOn(s.session, 'setParams').mockImplementation(() => {});
    vi.spyOn(s.session, 'selectLut').mockImplementation(() => {});
    vi.spyOn(s.session, 'selectFilm').mockImplementation(() => {});
    return s;
  }
  const path = (name: string) => disk.files.paths.join(folder.path, name);
  const open = async (name: string, params?: DevelopParams) => store.open(await PathFile.open(disk.files, path(name)), params);
  const edit = (change: Partial<DevelopParams>) => store.update({ ...store.state.params, ...change });
  const has = async (name: string) => (await disk.tree(folder)).includes(name);

  it('are written once they rest, and are back when it opens again', async () => {
    await open('a.dng');
    edit({ exposure: 1 });
    await vi.advanceTimersByTimeAsync(700);
    edit({ exposure: 1.5 });
    await vi.advanceTimersByTimeAsync(700);
    expect(write).not.toHaveBeenCalled();
    await vi.advanceTimersByTimeAsync(200);
    await store.flushSidecar();
    expect(write).toHaveBeenCalledTimes(1);
    expect(await disk.text(folder, 'a.xmp')).toContain('exposure');
    expect(store.unsavedEditsOf).toBeNull();
    store = proStore();
    await open('a.dng');
    expect(store.state.params.exposure).toBe(1.5);
    expect(store.state.message).toBe('Edits from a.xmp');
  });

  it('are written before the next photo opens, which starts as shot', async () => {
    await open('a.dng');
    edit({ exposure: 1 });
    await open('b.CR2');
    expect(store.state.params.exposure).toBe(0);
    expect(await has('a.xmp')).toBe(true);
    store.copyPreviousEdits();
    await store.flushSidecar();
    expect(await disk.text(folder, 'b.xmp')).toContain('exposure');
    await open('c.dng');
    expect(await has('c.xmp')).toBe(false);
  });

  it('go into the sidecar another app made, and share it with ratings', async () => {
    await disk.files.writeFileAtomic(path('b.CR2.xmp'), new TextEncoder().encode(writeEdits(null, null).replace('/>', ' darktable:x="1"/>')));
    await browser.openFolder(folder);
    await open('b.CR2');
    edit({ exposure: 2 });
    browser.setStars('b.CR2', 3);
    await Promise.all([store.flushSidecar(), browser.flushWrites()]);
    const text = await disk.text(folder, 'b.CR2.xmp');
    for (const part of ['darktable:x="1"', 'xmp:Rating="3"', 'exposure']) expect(text).toContain(part);
    expect(await has('b.xmp')).toBe(false);
  });

  it('that can’t be written are asked about at quitting, kept, and tried again', async () => {
    await open('a.dng');
    write.mockRejectedValue(new Error('read-only'));
    edit({ exposure: 1 });
    await store.flushSidecar();
    expect(store.state.message).toBe("Couldn't save the edits to a.xmp: read-only");
    await open('b.CR2');
    expect([store.unsavedEditsOf, store.leaveWarning]).toEqual(['a.dng', true]);
    await open('a.dng');
    expect(store.state.params.exposure).toBe(1);
    write.mockRestore();
    await store.flushSidecar();
    expect(store.unsavedEditsOf).toBeNull();
    expect(await disk.text(folder, 'a.xmp')).toContain('exposure');
  });

  it('make no sidecar where the photo no longer is', async () => {
    await open('a.dng');
    await disk.files.recycle([path('a.dng')]);
    edit({ exposure: 1 });
    await store.flushSidecar();
    expect(await has('a.xmp')).toBe(false);
    expect(store.unsavedEditsOf).toBe('a.dng');
  });

  it('that were saved win over the develop in Auto’s batch', async () => {
    store.startingEdits = (file) => (file.name === 'a.dng' ? developParams({ exposure: 0.5 }) : null);
    await open('a.dng');
    expect(store.state.params.exposure).toBe(0.5);
    expect(await has('a.xmp')).toBe(false);
    edit({ contrast: 10 });
    await open('b.CR2');
    expect(store.state.params.exposure).toBe(0);
    store.startingEdits = () => developParams({ exposure: -1 });
    await open('a.dng');
    expect(store.state.params).toMatchObject({ exposure: 0.5, contrast: 10 });
  });

  it('give way to Edit in Pro, and Undo brings them back', async () => {
    await open('a.dng');
    edit({ contrast: 10 });
    await store.flushSidecar();
    await open('a.dng', { ...store.state.params, exposure: -1, contrast: 0 });
    expect(store.state).toMatchObject({ canUndo: true, params: { exposure: -1, contrast: 0 } });
    await store.flushSidecar();
    expect(await disk.text(folder, 'a.xmp')).not.toContain('exposure'); // nothing was changed yet
    store.undo();
    expect(store.state.params).toMatchObject({ exposure: 0, contrast: 10 });
    await open('a.dng', store.state.params);
    expect(store.state.canUndo).toBe(false); // the same edits
  });

  it('take the turn the Viewer saved, unless they turn the photo themselves', async () => {
    const save = (text: string) => disk.files.writeFileAtomic(path('a.xmp'), new TextEncoder().encode(text));
    const turned = XmpSidecar.writeOrientation(null, 5); // mirrored, then turned
    await save(turned);
    await open('a.dng');
    expect(store.state.params).toMatchObject({ rotation: 3, flipHorizontal: true });
    await save(writeEdits(turned, edits({ exposure: 1 })));
    await open('b.CR2');
    await open('a.dng');
    expect(store.state.params).toMatchObject({ exposure: 1, rotation: 3, flipHorizontal: true });
    await save(writeEdits(turned, edits({ rotation: 1 })));
    await open('b.CR2');
    await open('a.dng');
    expect(store.state.params).toMatchObject({ rotation: 1, flipHorizontal: false });
  });
});
