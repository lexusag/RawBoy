// The Browser, exports, the LUT folder and Auto's preview cache on a disk in memory, with the browser's paths and Windows'.
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { LutRepository } from '../../engine/lut/LutRepository';
import { PreviewCache } from '../../ui/auto/PreviewCache';
import { BrowserStore } from '../../ui/browser/BrowserStore';
import { localFolder } from '../../ui/common/files';
import { setPlatform } from '../platform';
import { MemoryPlatform } from './MemoryPlatform';

const REJECT = '<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
  + '<rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="-1"/></rdf:RDF></x:xmpmeta>';

describe.each([{ windows: false }, { windows: true }])('on a disk (windows: $windows)', (options) => {
  let disk: MemoryPlatform;
  beforeEach(() => {
    disk = new MemoryPlatform(options);
    setPlatform(disk);
    vi.stubGlobal('window', globalThis);
    vi.stubGlobal('localStorage', { getItem: () => null, setItem: () => undefined, removeItem: () => undefined });
  });
  afterEach(() => {
    setPlatform(null);
    vi.unstubAllGlobals();
  });

  async function open(files: Record<string, string>) {
    const folder = await disk.folder('Shoot', files);
    const store = new BrowserStore();
    await store.openFolder(folder);
    return { folder, store };
  }

  it('lists a folder with its ratings and its bin', async () => {
    const { store } = await open({ 'a.dng': 'a', 'a.jpg': 'a', 'a.xmp': REJECT, 'b.cr3': 'b', 'notes.txt': '', '_bin/c.dng': 'c', '_bin/c.xmp': '' });
    expect(store.state.photos.map((p) => [p.id, p.companions, p.rating.flag])).toEqual([['a.dng', ['a.jpg'], 'reject'], ['b.cr3', [], null]]);
    expect(store.state.binCount).toBe(1);
    expect(store.state.lastFolder).toBe('Shoot');
    expect(disk.remembered.get('browseFolder')?.name).toBe('Shoot');
  });

  it('shows photos and the folder in Explorer, where there is one', async () => {
    const { store } = await open({ 'a.dng': 'a', 'b.dng': 'b' });
    expect(store.state.folder).toEqual({ name: 'Shoot', writable: true });
    const reveal = vi.spyOn(disk.files, 'reveal').mockResolvedValue();
    await store.reveal('b.dng');
    expect(reveal).not.toHaveBeenCalled();

    Object.assign(disk.files.can, { reveal: true });
    const { folder, store: app } = await open({});
    expect(app.state.folder?.path).toBe(folder.path);
    const path = (name: string) => disk.files.paths.join(folder.path, name);
    await app.reveal('b.dng');
    await app.reveal(null); // the folder, open
    app.setMinStars(3); // shows none
    await app.reveal(null);
    expect(reveal.mock.calls).toEqual([[path('b.dng')], [path('a.dng')], [path('a.dng')]]);
    reveal.mockRejectedValue(new Error('gone'));
    await app.reveal('b.dng');
    expect(app.state.message).toBe("Couldn't show b.dng in Explorer: gone");

    const empty = await disk.folder('Empty', {});
    await app.openFolder(empty);
    reveal.mockClear().mockResolvedValue();
    await app.reveal(null);
    expect(reveal).toHaveBeenCalledWith(empty.path);
  });

  it('writes ratings into the sidecar, and makes none for an unrated photo', async () => {
    const { folder, store } = await open({ 'a.dng': 'a', 'b.dng': 'b' });
    store.setStars('a.dng', 4);
    store.setStars('b.dng', 2);
    store.setStars('b.dng', 2);
    await vi.waitFor(async () => expect(await disk.tree(folder)).toEqual(['a.dng', 'a.xmp', 'b.dng']), { timeout: 3000 });
    expect(await disk.text(folder, 'a.xmp')).toContain('xmp:Rating="4"');
  });

  it('keeps edits in the sidecar next to the rating', async () => {
    const { folder, store } = await open({ 'a.dng': 'a', 'a.xmp': REJECT });
    expect(store.editsSidecar('a.dng')).toBeNull();
    store.setEditsInSidecars(true);
    const sidecar = store.editsSidecar('a.dng')!;
    expect(await sidecar.read()).toBeNull();
    await sidecar.write('{"exposure":1}');
    expect(await sidecar.read()).toBe('{"exposure":1}');
    expect(await disk.text(folder, 'a.xmp')).toContain('xmp:Rating="-1"');
  });

  it('moves rejects to the bin without overwriting, and brings them back', async () => {
    const before = { 'a.dng': 'new', 'a.xmp': REJECT, 'b.dng': 'b', '_bin/a.dng': 'old' };
    const { folder, store } = await open(before);
    await store.moveRejectsToBin();
    expect(await disk.tree(folder)).toEqual(['_bin/a-1.dng', '_bin/a-1.xmp', '_bin/a.dng', 'b.dng']);
    expect(store.state.message).toBe('Moved 1 reject to _bin');
    await store.undo();
    expect(await disk.tree(folder)).toEqual(Object.keys(before).sort());
    expect(await disk.text(folder, 'a.dng')).toBe('new');
    await store.restoreBin();
    expect(await disk.tree(folder)).toEqual(['a-1.dng', 'a.dng', 'a.xmp', 'b.dng']);
    expect(await disk.text(folder, 'a-1.dng')).toBe('old');
  });

  it('reopens the last folder, and forgets one that is gone', async () => {
    const { store } = await open({ 'a.dng': 'a' });
    expect((await store.reopenLastFolder()).result).toBe('opened');
    disk.refuse = 'denied';
    expect(await store.reopenLastFolder()).toMatchObject({ result: 'denied', folder: { name: 'Shoot' } });
    expect(store.state.lastFolder).toBe('Shoot');
    disk.refuse = 'unanswered';
    expect((await store.reopenLastFolder()).result).toBe('unanswered');
    expect(store.state.lastFolder).toBeNull();
    expect((await store.reopenLastFolder()).result).toBe('gone');
    expect(store.state.photos).toHaveLength(1);
  });

  it('exports under free names, in subfolders too', async () => {
    const folder = await disk.folder('Out', { 'a.jpg': 'old' });
    const out = localFolder(folder);
    const nameFor = (k: number) => (k ? `a-${k}.jpg` : 'a.jpg');
    expect(await out.write(nameFor, new Blob(['1']))).toBe('a-1.jpg');
    const web = await out.child('web');
    expect(await web.write(nameFor, new Blob(['2']))).toBe('a.jpg');
    await (await out.child('web')).write(nameFor, new Blob(['3']));
    expect(await disk.tree(folder)).toEqual(['a-1.jpg', 'a.jpg', 'web/a-1.jpg', 'web/a.jpg']);
    expect(await disk.text(folder, 'a.jpg')).toBe('old');
  });

  it('reads a LUT folder, and keeps the old one when the picker is cancelled', async () => {
    disk.picks = await disk.folder('LUTs', { 'warm.cube': '', 'hald.png': '', 'read me.txt': '' });
    expect(await LutRepository.chooseFolder()).toBe(true);
    const names = () => LutRepository.library().user.map((e) => e.id.split('/').pop()).sort();
    expect(names()).toEqual(['hald.png', 'warm.cube']);
    disk.picks = null;
    expect(await LutRepository.chooseFolder()).toBe(false);
    disk.picks = await disk.folder('Others', { 'cold.cube': '' });
    await LutRepository.chooseFolder();
    expect(names()).toEqual(['cold.cube']);
    expect(disk.remembered.get('lutFolder')?.name).toBe('Others');
  });
});

it('keeps Auto’s previews on disk', async () => {
  setPlatform(new MemoryPlatform());
  try {
    const cache = new PreviewCache();
    const image = { width: 2, height: 1, pixels: new Uint16Array([1, 2, 3, 4, 5, 6]), fullWidth: 20, fullHeight: 10 };
    // More than the few kept in memory where there is no disk.
    for (let i = 0; i < 10; i++) await cache.put(`${i}`, image);
    expect(await cache.get('0')).toEqual(image);
    await cache.remove('0');
    expect(await cache.get('0')).toBeNull();
  } finally {
    setPlatform(null);
  }
});
