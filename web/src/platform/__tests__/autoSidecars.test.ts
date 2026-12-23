// RawBoy Auto saving every photo's settings beside it, as the Windows app has it.
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { FilmLooks } from '../../engine/auto/looks/FilmLooks';
import { Looks } from '../../engine/auto/looks/Look';
import { developParams } from '../../engine/develop/DevelopParams';
import { BrowserStore } from '../../ui/browser/BrowserStore';
import { PathFile } from '../PathFile';
import { setPlatform, type Folder } from '../platform';
import { MemoryPlatform } from './MemoryPlatform';

// The analysis needs the WASM decoder: photos here stay unanalysed.
vi.mock('../../engine/auto/AutoAnalysis', () => ({ decodeForAnalysis: () => new Promise(() => {}), finishAnalysis: () => new Promise(() => {}) }));
const { AutoStore } = await import('../../ui/auto/AutoStore');

describe('Auto’s settings beside the photo', () => {
  let disk: MemoryPlatform;
  let shoot: Folder;
  let copies: Folder;
  let browser: BrowserStore;

  beforeEach(async () => {
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
    vi.stubGlobal('window', globalThis);
    vi.stubGlobal('localStorage', { getItem: () => null, setItem: () => undefined, removeItem: () => undefined });
    disk = new MemoryPlatform({ windows: true });
    const folderOf = (file: File) => (file instanceof PathFile ? { path: disk.files.paths.parent(file.path)!, name: '' } : null);
    setPlatform(Object.assign(disk, { folderOf }));
    shoot = await disk.folder('Shoot', { 'a.dng': 'a', 'b.dng': 'b' });
    copies = await disk.folder('Copies', { 'a.dng': 'a' });
    browser = new BrowserStore();
  });
  afterEach(() => {
    setPlatform(null);
    vi.unstubAllGlobals();
    vi.useRealTimers();
  });

  function autoStore() {
    const s = new AutoStore();
    s.findSidecars = (files) => browser.sidecarsBeside(files.map((f) => (f as PathFile).path));
    return s;
  }
  const file = (folder: Folder, name: string) => PathFile.open(disk.files, disk.files.paths.join(folder.path, name));
  const rest = () => vi.advanceTimersByTimeAsync(1000);

  it('are written once they rest, and are back when it is added again', async () => {
    const first = autoStore();
    first.add([await file(shoot, 'a.dng'), await file(shoot, 'b.dng')]);
    await rest();
    expect(await disk.tree(shoot)).toEqual(['a.dng', 'b.dng']);
    first.setAdjust(first.state.photos[0].id, { warmth: 12 });
    first.setMode(first.state.photos[0].id, 'film');
    await rest();
    expect(await disk.tree(shoot)).toEqual(['a.dng', 'a.xmp', 'b.dng']);

    const again = autoStore();
    again.add([await file(shoot, 'a.dng'), await file(shoot, 'b.dng')]);
    await rest();
    expect(again.state.photos.map((p) => [p.mode, p.adjust.warmth, p.looksApplied])).toEqual([['film', 12, true], ['looks', 0, false]]);
  });

  it('list each folder once, whatever the size of the batch', async () => {
    const list = vi.spyOn(disk.files, 'listFolder');
    const store = autoStore();
    store.add([await file(shoot, 'a.dng'), await file(shoot, 'b.dng'), await file(copies, 'a.dng')]);
    await rest();
    expect(store.state.photos.map((p) => p.sidecar?.name)).toEqual(expect.arrayContaining(['a.xmp', 'b.xmp', 'a.xmp']));
    expect(list).toHaveBeenCalledTimes(2);
  });

  it('do not undo a change made before they were read, such as edits coming from Pro', async () => {
    const first = autoStore();
    first.add([await file(shoot, 'a.dng')]);
    await rest();
    first.setAdjust(first.state.photos[0].id, { warmth: 12 });
    await rest();

    const again = autoStore();
    again.receiveEdits(await file(shoot, 'a.dng'), developParams({ exposure: 1 }), null);
    await rest();
    expect(again.state.photos[0]).toMatchObject({ edits: { exposure: 1 }, adjust: { warmth: 0 } });
    expect(await disk.text(shoot, 'a.xmp')).toContain('exposure');
  });

  it('Reset all photos clears what they carry, as one undo step each, and saves it', async () => {
    const store = autoStore();
    store.add([await file(shoot, 'a.dng'), await file(shoot, 'b.dng')]);
    await rest();
    const [a, b] = store.state.photos.map((p) => p.id);
    store.setAdjust(a, { warmth: 12, rotation: 1 }, true);
    store.setStrength(b, 30);
    store.resetAll({ kind: 'film', look: FilmLooks.PORTRA_400 });
    expect(store.state.photos.map((p) => [p.mode, p.strength === 30, p.adjust.warmth, p.adjust.rotation])).toEqual([['film', false, 0, 0], ['film', false, 0, 0]]);
    expect(store.state.message).toBe(`2 photos reset to ${FilmLooks.PORTRA_400.name}`);
    store.undo(a);
    expect(store.state.photos[0]).toMatchObject({ mode: 'looks', adjust: { warmth: 12, rotation: 1 } });
    store.resetAll({ kind: 'asIs' });
    expect(store.state.photos.map((p) => p.look)).toEqual([Looks.NATURAL, Looks.NATURAL]);
    await rest();
    expect(await disk.tree(shoot)).toContain('b.xmp');
  });
});
