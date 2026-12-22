import { MemoryFileHost } from '@rawboy/viewer/host';
import { beforeEach, describe, expect, it } from 'vitest';
import type { AppControls } from '../../App';
import { inMemory, PathFile } from '../../platform/PathFile';
import { changesBetween, commandFor, keyEventOf, menuBar, menus, statesOf, type CommandActions } from '../commands';
import { openActions } from '../openRequest';
import { quitQuestion, type QuitWork } from '../quitWork';

const text = (s: string) => new TextEncoder().encode(s);

describe('files opened by path', () => {
  let files: MemoryFileHost;
  let at: (...names: string[]) => string;
  beforeEach(async () => {
    files = new MemoryFileHost({ windows: true });
    at = (...names) => names.reduce((p, n) => files.paths.join(p, n), files.root);
    await files.mkdir(at('Київ', 'sub'));
    for (const name of ['a.CR3', 'b.jpg', 'notes.txt', '.hidden.dng', 'film.cube']) await files.writeFileAtomic(at('Київ', name), text(`<${name}>`));
  });

  it('a file reads like the browser’s, and only when asked', async () => {
    files.reads.length = 0;
    const file = await PathFile.open(files, at('Київ', 'a.CR3'));
    expect([file.name, file.size, file instanceof File]).toEqual(['a.CR3', 7, true]);
    const part = file.slice(1, -1, 'image/jpeg');
    expect([part.size, part.type, part.slice(2).size]).toEqual([5, 'image/jpeg', 3]);
    expect(files.reads).toEqual([]);
    expect(await part.text()).toBe('a.CR3');
    expect(await part.slice(2, 99).text()).toBe('CR3');
    expect(await part.slice(4, 1).text()).toBe('');
    expect(await file.text()).toBe('<a.CR3>');
    expect(await new Response(file.stream()).text()).toBe('<a.CR3>');
    const read = await inMemory(part);
    expect(read).not.toBe(part);
    expect([read.type, await read.text()]).toEqual(['image/jpeg', 'a.CR3']);
    const plain = new Blob(['x']);
    expect(await inMemory(plain)).toBe(plain);
  });

  it('go to the tab they are for', async () => {
    const [raw, jpg, lut, folder] = [at('Київ', 'a.CR3'), at('Київ', 'b.jpg'), at('Київ', 'film.cube'), at('Київ')];
    const open = (tab: 'pro' | 'auto' | 'browser', paths: string[], options = {}) => openActions(files, tab, paths, options);
    expect(await open('pro', [raw, jpg])).toEqual([{ kind: 'pro', path: raw }]);
    expect(await open('browser', [raw])).toEqual([{ kind: 'pro', path: raw }]);
    expect(await open('pro', [raw, folder])).toEqual([{ kind: 'browser', folder }]);
    expect(await open('pro', [lut])).toEqual([{ kind: 'luts', paths: [lut] }]);
    expect(await open('auto', [folder, lut])).toEqual([{ kind: 'luts', paths: [lut] }, { kind: 'auto', paths: [raw, jpg] }]);
    expect(await open('pro', [], { auto: [folder], 'import-as': ['film'] })).toEqual([{ kind: 'auto', paths: [raw, jpg], mode: 'film' }]);
    expect(await open('pro', [], { auto: [raw], 'import-as': ['sepia'] })).toEqual([{ kind: 'auto', paths: [raw], mode: undefined }]);
    expect(await open('auto', [], { browse: [raw] })).toEqual([{ kind: 'browser', folder }]);
    expect(await open('auto', [], { open: [raw] })).toEqual([{ kind: 'pro', path: raw }]);
    await expect(open('pro', [at('gone.dng')])).rejects.toMatchObject({ code: 'notFound' });
  });
});

describe('the menu bar', () => {
  const actions = new Proxy({}, { get: () => () => {} }) as CommandActions;
  const app = (over: { tab?: AppControls['tab']; photo?: boolean }) => ({
    tab: over.tab ?? 'pro',
    stores: {
      pro: { hasImage: over.photo ?? false, busy: false, state: { canUndo: true, canRedo: false, previousFileName: null } },
      auto: { state: { export: null, photos: [], selected: null } },
      browser: {},
    },
  }) as unknown as AppControls;
  const all = menus(actions, 'Version 1 & more');
  const key = (e: Partial<KeyboardEvent>) => commandFor(all, { key: '', code: '', ctrlKey: false, shiftKey: false, altKey: false, ...e } as KeyboardEvent)?.id;

  it('has one command per id and per key', () => {
    const commands = all.flatMap((m) => m.items).filter((i) => i !== 'separator');
    expect(new Set(commands.map((c) => c.id)).size).toBe(commands.length);
    const keys = commands.flatMap((c) => c.keys ?? []);
    expect(new Set(keys).size).toBe(keys.length);
    // Nothing to do would be a dead line.
    expect(commands.filter((c) => !c.run && !c.keys)).toEqual([]);
  });

  it('picks every line of a menu with a letter of its own', () => {
    for (const lines of [all, ...all.map((m) => m.items.filter((i) => i !== 'separator' && i.id !== 'version'))]) {
      const letters = lines.map((l) => /&([^&])/.exec((l as { label: string }).label.replaceAll('&&', ''))?.[1].toLowerCase());
      expect(letters).not.toContain(undefined);
      expect(new Set(letters).size).toBe(letters.length);
    }
  });

  it('knows its keys on any layout, and leaves the page’s to the page', () => {
    expect(key({ key: 'o', code: 'KeyO', ctrlKey: true })).toBe('open');
    expect(key({ key: 'щ', code: 'KeyO', ctrlKey: true })).toBe('open');
    expect(key({ key: 'Щ', code: 'KeyO', ctrlKey: true, shiftKey: true })).toBe('openFolder');
    expect(key({ key: '2', code: 'Digit2', ctrlKey: true })).toBe('auto');
    expect(key({ key: 'F11', code: 'F11' })).toBe('fullScreen');
    expect(key({ key: 'z', code: 'KeyZ', ctrlKey: true })).toBeUndefined();
    expect(key({ key: 'o', code: 'KeyO' })).toBeUndefined();
  });

  it('presses the page’s keys', () => {
    expect(keyEventOf('Ctrl+Shift+Z')).toMatchObject({ key: 'Z', code: 'KeyZ', ctrlKey: true, shiftKey: true, altKey: false });
    expect(keyEventOf('C')).toMatchObject({ key: 'c', code: 'KeyC', ctrlKey: false, shiftKey: false });
    expect(keyEventOf('\\')).toMatchObject({ key: '\\', code: 'Backslash' });
  });

  it('follows the app', () => {
    const empty = statesOf(all, app({}));
    const photo = statesOf(all, app({ photo: true }));
    expect([empty.export, empty.open, empty.pro, empty.auto]).toEqual([{ enabled: false }, { enabled: true }, { enabled: true, checked: true }, { enabled: true, checked: false }]);
    expect(changesBetween(photo, photo)).toEqual({});
    const changes = changesBetween(empty, photo);
    expect(changes.undo).toEqual({ enabled: true });
    expect(changes).not.toHaveProperty('redo');
    expect(changes).not.toHaveProperty('open');
    expect(changesBetween(empty, statesOf(all, app({ tab: 'browser' })))).toMatchObject({ pro: { checked: false }, browser: { checked: true }, undo: { enabled: true } });
    expect(menuBar(all, app({}))[0]).toMatchObject({ label: '&File', items: [{ id: 'open', keys: 'Ctrl+O', enabled: true }, {}, { separator: true }, { id: 'export', enabled: false }, {}] });
  });
});

// The Mac's QuitGuardTests.
describe('quitting', () => {
  const idle: QuitWork = { proExporting: false, proAutoRunning: false, unsavedEditsOf: null, autoExporting: false, autoPhotosInProgress: 0 };
  it('asks only when something would be lost', () => {
    expect(quitQuestion(idle)).toBeNull();
    expect(quitQuestion({ ...idle, autoPhotosInProgress: 1 })).toEqual({ message: 'Auto is still working on 1 photo.', confirmLabel: 'Quit Anyway' });
    expect(quitQuestion({ ...idle, autoPhotosInProgress: 3 })?.message).toBe('Auto is still working on 3 photos.');
    // Said once: a running export is the reason its photos are in progress.
    expect(quitQuestion({ ...idle, autoExporting: true, autoPhotosInProgress: 3 })?.message).not.toContain('3 photos');
    expect(quitQuestion({ ...idle, proExporting: true, unsavedEditsOf: 'a.dng' })?.message.split('\n')).toHaveLength(2);
  });
});
