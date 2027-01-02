import { MemoryFileHost } from '@rawboy/viewer/host';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { inMemory, PathFile } from '../../platform/PathFile';
import { chordFrom, eventOf } from '../../hotkeys/chord';
import { commandsFor } from '../../hotkeys/Hotkeys';
import { KeyMap } from '../../hotkeys/KeyMap';
import { changesBetween, commandFor, menuBar, menus, statesOf, type CommandActions, type DesktopControls } from '../commands';
import { browseHelp, helpOf, OTHERWISE } from '../help';
import { handOff, openActions } from '../openRequest';
import { rawsIn } from '../packFiles';
import { PHOTO_ACCEPT } from '../../ui/common/files';
import { quitQuestion, type QuitWork } from '../quitWork';
import { Updates, type FoundUpdate } from '../Updates';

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

  it('go to the mode they are for', async () => {
    const [raw, jpg, lut, folder] = [at('Київ', 'a.CR3'), at('Київ', 'b.jpg'), at('Київ', 'film.cube'), at('Київ')];
    const open = (tab: 'pro' | 'auto' | 'browser', paths: string[], options = {}) => openActions(files, tab, paths, options);
    expect(await open('pro', [raw, jpg])).toEqual([{ kind: 'pro', path: raw }]);
    // Whatever Explorer opens.
    expect(await open('browser', [raw, jpg])).toEqual([{ kind: 'browser', path: raw }]);
    expect(await open('browser', [raw, folder])).toEqual([{ kind: 'browser', path: folder }]);
    expect(await open('browser', [])).toEqual([]);
    expect(await open('pro', [raw, folder])).toEqual([{ kind: 'browser', path: folder }]);
    expect(await open('pro', [lut])).toEqual([{ kind: 'luts', paths: [lut] }]);
    expect(await open('auto', [folder, lut])).toEqual([{ kind: 'luts', paths: [lut] }, { kind: 'auto', paths: [raw, jpg] }]);
    expect(await open('pro', [], { auto: [folder], 'import-as': ['film'] })).toEqual([{ kind: 'auto', paths: [raw, jpg], mode: 'film' }]);
    expect(await open('pro', [], { auto: [raw], 'import-as': ['sepia'] })).toEqual([{ kind: 'auto', paths: [raw], mode: undefined }]);
    expect(await open('auto', [], { browse: [raw] })).toEqual([{ kind: 'browser', path: raw }]);
    expect(await open('auto', [], { open: [raw] })).toEqual([{ kind: 'pro', path: raw }]);
    await expect(open('pro', [at('gone.dng')])).rejects.toMatchObject({ code: 'notFound' });
  });

  it('the Packer takes raws from folders however deep, each with its folder', async () => {
    await files.writeFileAtomic(at('Київ', 'sub', 'a.CR3'), text('deep'));
    const [raw, folder, sub] = [at('Київ', 'a.CR3'), at('Київ'), at('Київ', 'sub')];
    expect(await openActions(files, 'pack', [raw, at('Київ', 'film.cube'), folder], {})).toEqual([{ kind: 'luts', paths: [at('Київ', 'film.cube')] }, { kind: 'pack', paths: [raw, folder] }]);
    files.reads.length = 0;
    const found = await rawsIn(files, [folder, raw]);
    expect(found.files.map((f) => (f instanceof File ? null : [(f.file as PathFile).path, f.folder]))).toEqual([[raw, folder], [at('Київ', 'sub', 'a.CR3'), sub], [raw, folder]]);
    // Where they go in an output that keeps the folders.
    expect(found.files.map((f) => (f instanceof File ? null : f.under))).toEqual([['Київ'], ['Київ', 'sub'], []]);
    expect(found.skipped).toBe(3); // b.jpg, notes.txt, film.cube
    expect(files.reads).toEqual([]);

    const real = files.listFolder.bind(files);
    vi.spyOn(files, 'listFolder').mockImplementation(async (p) => (await real(p)).map((e) => ({ ...e, onlineOnly: e.name === 'a.CR3' && p === folder })));
    expect(await rawsIn(files, [folder])).toMatchObject({ files: [{ folder, onlineOnly: true }, { folder: sub, onlineOnly: false }] });
    expect(files.reads).toEqual([]);
  });

  it('RawBoy Viewer hands photos over with a link', async () => {
    const link = (rest: string) => handOff(`rawboy-desktop://${rest}`);
    expect(link('auto?as=film&path=D%3A%5C%D0%9A%D0%B8%D1%97%D0%B2%5Ca%20%26%201.CR3&path=C:/b')).toEqual({ paths: ['D:\\Київ\\a & 1.CR3', 'C:/b'], mode: 'film' });
    expect(link('auto/?path=C%3A%5Ca.dng&as=sepia')).toEqual({ paths: ['C:\\a.dng'], mode: undefined });
    // Any website can send one: nothing that makes Windows talk to a server.
    expect(link('auto?path=%5C%5Cevil%5Cshare&path=//evil/share&path=%5C%5C%3F%5CUNC%5Cevil%5Cshare&path=a.dng')).toBeNull();
    for (const other of ['video?path=C:/a.mov', 'auto', 'auto?path=']) expect(link(other)).toBeNull();
    expect(handOff('C:\\a.dng')).toBeNull();

    const [raw, jpg, folder] = [at('Київ', 'a.CR3'), at('Київ', 'b.jpg'), at('Київ')];
    const actions = await openActions(files, 'pro', [], { link: [`rawboy-desktop://auto?as=plain&path=${encodeURIComponent(folder)}`, 'nonsense'] });
    expect(actions).toEqual([{ kind: 'auto', paths: [raw, jpg], mode: 'plain', sidecarOnly: true }]);

    // Developing a whole folder must not download what is only in the cloud; a photo named by itself may.
    const list = files.listFolder.bind(files);
    files.listFolder = async (p) => (await list(p)).map((e) => ({ ...e, onlineOnly: e.name === 'b.jpg' }));
    expect(await openActions(files, 'auto', [folder], {})).toEqual([{ kind: 'auto', paths: [raw], onlineOnly: 1 }]);
    expect(await openActions(files, 'auto', [jpg], {})).toEqual([{ kind: 'auto', paths: [jpg] }]);
  });

  it('the installer offers the app for the types it opens', () => {
    const hooks = readFileSync(resolve(__dirname, '../../../../windows/src-tauri/installer/hooks.nsh'), 'utf8');
    const offered = [...hooks.matchAll(/\$\{DO\} "(\w+)"/g)].map((m) => `.${m[1]}`);
    expect(offered).toEqual(PHOTO_ACCEPT.split(',').filter((e) => !['.heic', '.heif'].includes(e)));
  });
});

describe('updates', () => {
  const found = () => ({
    version: '1.40.0',
    download: vi.fn(async (on?: Parameters<FoundUpdate['download']>[0]) => {
      on?.({ event: 'Started', data: { contentLength: 200 } });
      on?.({ event: 'Progress', data: { chunkLength: 50 } });
      on?.({ event: 'Finished' });
    }),
    install: vi.fn(async () => {}),
  });
  const watched = (updates: Updates) => {
    const steps: string[] = [];
    updates.subscribe(() => steps.push(updates.state.step === 'loading' ? `loading ${updates.state.percent}` : updates.state.step));
    return steps;
  };

  it('are quiet at the start, and answer when asked', async () => {
    const none = new Updates(async () => null, async () => null);
    await none.look();
    expect(none.state.step).toBe('none');
    await none.look(true);
    expect(none.state).toEqual({ step: 'message', text: 'This is the newest version.' });

    const offline = new Updates(async () => { throw new Error('offline'); }, async () => null);
    await offline.look();
    expect(offline.state.step).toBe('none');
    await offline.look(true);
    expect(offline.state).toMatchObject({ step: 'message', text: expect.stringContaining('Couldn’t check') });
  });

  it('are installed when asked, and never over work', async () => {
    const update = found();
    let lost: { message: string; confirmLabel: string } | null = { message: 'The photo is still exporting.', confirmLabel: 'Quit Anyway' };
    const updates = new Updates(async () => update, async () => lost);
    await updates.look();
    expect(updates.state).toEqual({ step: 'offered', version: '1.40.0' });
    expect(update.download).not.toHaveBeenCalled();

    const steps = watched(updates);
    await updates.install();
    expect(steps).toEqual(['loading null', 'loading 0', 'loading 25', 'offered']);
    expect(updates.state).toMatchObject({ problem: 'The photo is still exporting.' });
    expect(update.install).not.toHaveBeenCalled();

    lost = null;
    await updates.install();
    expect(update.download).toHaveBeenCalledTimes(1);
    expect(update.install).toHaveBeenCalledTimes(1);
  });

  it('can be tried again after a broken download', async () => {
    const update = found();
    update.download.mockRejectedValueOnce(new Error('signature'));
    const updates = new Updates(async () => update, async () => null);
    await updates.look();
    await updates.install();
    expect(updates.state).toMatchObject({ step: 'offered', problem: expect.stringContaining('couldn’t be installed') });
    expect(update.install).not.toHaveBeenCalled();
    await updates.install();
    expect(update.install).toHaveBeenCalledTimes(1);
  });
});

describe('the menu bar', () => {
  const actions = new Proxy({}, { get: () => () => {} }) as CommandActions;
  const app = (over: { tab?: DesktopControls['tab']; photo?: boolean; folder?: string; browsed?: number; immersive?: boolean; packing?: boolean; exporting?: boolean }) => ({
    tab: over.tab ?? 'pro',
    stores: {
      pro: { hasImage: over.photo ?? false, busy: false, state: { canUndo: true, canRedo: false, previousFileName: null } },
      auto: { state: { export: null, photos: [], selected: null } },
    },
    browse: {
      browser: { folder: over.folder ?? null },
      actions: { targets: { photos: Array.from({ length: over.browsed ?? 0 }), folders: [] }, canExport: !!over.browsed },
      culling: { canUndo: !!over.browsed },
      viewer: { isOpen: false }, compare: { isOpen: false },
      hosts: { settings: { bool: () => over.immersive ?? false } },
    },
    packer: { getState: () => ({ running: over.packing ?? false, items: over.packing ? [{}] : [] }) },
    batch: { exporting: over.exporting ?? false },
  }) as unknown as DesktopControls;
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
    expect(key({ key: '4', code: 'Digit4', ctrlKey: true })).toBe('pack');
    expect(key({ key: ',', code: 'Comma', ctrlKey: true })).toBe('settings');
    expect(key({ key: 'б', code: 'Comma', ctrlKey: true })).toBe('settings');
    expect(key({ key: 'P', code: 'KeyP', ctrlKey: true, shiftKey: true })).toBe('packRaws');
    expect(key({ key: 'F11', code: 'F11' })).toBe('fullScreen');
    expect(key({ key: 'z', code: 'KeyZ', ctrlKey: true })).toBeUndefined();
    expect(key({ key: 'o', code: 'KeyO' })).toBeUndefined();
  });

  it('presses the page’s keys', () => {
    expect(eventOf(chordFrom('Ctrl+Shift+Z'), false)).toMatchObject({ key: 'Z', code: 'KeyZ', ctrlKey: true, shiftKey: true, altKey: false });
    expect(eventOf(chordFrom('C'), false)).toMatchObject({ key: 'c', code: 'KeyC', ctrlKey: false, shiftKey: false });
    expect(eventOf(chordFrom('\\'), false)).toMatchObject({ key: '\\', code: 'Backslash' });
  });

  const keys = KeyMap.of(commandsFor('win'));

  it('has the key map’s keys, and the user’s once they are changed', () => {
    for (const c of all.flatMap((m) => m.items)) {
      if (c === 'separator' || !c.hotkey) continue;
      const hotkey = keys.command(c.hotkey);
      expect(hotkey, c.hotkey).toBeDefined();
      if (c.keys) expect(hotkey!.keys, c.id).toContain(chordFrom(c.keys));
    }
    const mine = keys.adding('pro.presets', 'Mod+Alt+p').removing('pro.crop', 'c').removing('app.export', 'Mod+e').adding('app.export', 'Mod+Shift+e');
    const shown = (tab: 'pro' | 'auto') => menuBar(all, app({ tab }), mine).flatMap((m) => ('items' in m ? m.items : []) as { id: string; keys?: string }[]).filter((i) => ['presets', 'crop', 'export'].includes(i.id)).map((i) => i.keys);
    expect(shown('pro')).toEqual(['Ctrl+Shift+E', undefined, 'Ctrl+Alt+P']);
    // Auto's C is its own.
    expect(shown('auto')).toEqual(['Ctrl+Shift+E', 'C', undefined]);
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
    expect(changesBetween(empty, statesOf(all, app({ tab: 'browser' })))).toMatchObject({ pro: { checked: false }, browser: { checked: true } });
    expect(menuBar(all, app({}), keys)[0]).toMatchObject({ label: '&File', items: [{ id: 'open', keys: 'Ctrl+O', enabled: true }, {}, { id: 'showInExplorer', enabled: false }, { id: 'newFolder', enabled: false }, { id: 'rename' }, { separator: true }, { id: 'export', enabled: false }, { id: 'collage' }, { id: 'editInPro', enabled: false }, {}, {}, { id: 'packRaws' }, {}, { id: 'settings', enabled: true }] });
    const forBrowse = ['showInExplorer', 'newFolder', 'otherWay', 'export', 'collage', 'editInPro', 'sendToAuto', 'rotateLeft', 'undo'];
    const enabledIn = (over: Parameters<typeof app>[0]) => forBrowse.filter((id) => statesOf(all, app(over))[id].enabled);
    expect(enabledIn({ tab: 'browser', folder: 'C:\\Shoot' })).toEqual(['showInExplorer', 'newFolder', 'otherWay']);
    expect(enabledIn({ tab: 'browser', folder: 'C:\\Shoot', browsed: 2 })).toEqual(forBrowse);
    expect(enabledIn({ tab: 'pack', folder: 'C:\\Shoot', browsed: 2 })).toEqual([]);
    expect([statesOf(all, app({})).immersive, statesOf(all, app({ immersive: true })).immersive]).toEqual([{ enabled: true, checked: false }, { enabled: true, checked: true }]);
    const packing = statesOf(all, app({ tab: 'pack', photo: true, packing: true }));
    expect([packing.open, packing.packRaws, packing.pack, packing.export, packing.undo, packing.crop]).toEqual([{ enabled: true }, { enabled: true }, { enabled: true, checked: true }, { enabled: false }, { enabled: false }, { enabled: false }]);
  });
});

describe('the help', () => {
  const actions = new Proxy({}, { get: () => () => {} }) as CommandActions;
  const all = menus(actions, '');
  const helps = (['pro', 'auto', 'pack'] as const).map((tab) => helpOf(tab, all));

  it('starts with the menu’s keys, each told once', () => {
    for (const { sections } of helps) {
      const [first, ...rest] = sections;
      const keys = first.items.flatMap((i) => i.keys!);
      expect(keys).toEqual(expect.arrayContaining(['Ctrl+O', 'Ctrl+4', 'Ctrl+,', 'F1']));
      const told = rest.flatMap((s) => s.items.flatMap((i) => i.keys ?? [])).map((k) => k.replace('Mod', 'Ctrl'));
      expect(keys.filter((k) => told.includes(k))).toEqual([]);
    }
    expect(helps[0].sections[0].items).toContainEqual({ keys: ['Ctrl+Shift+P'], text: 'Pack Raws' });
  });

  it('in Browse, adds RawBoy’s keys to the Viewer’s', () => {
    const [{ title, items }] = browseHelp(all);
    expect(title).toBe('RawBoy Desktop');
    expect(items).toEqual(expect.arrayContaining([{ keys: 'Ctrl+1', text: 'Pro: One Photo' }, { keys: 'Ctrl+Alt+Enter', text: 'Open Photo the Other Way' }]));
    expect(new Set(items.map((i) => i.keys)).size).toBe(items.length);
  });

  it('says nothing that is true of a website only', () => {
    const items = helps.flatMap((h) => h.sections.flatMap((s) => s.items));
    expect(items.map((i) => `${i.how}: ${i.text}`).filter((t) => /(this|your) browser|Safari|Firefox|Chrome|iPhone|Google Drive/.test(t))).toEqual([]);
    for (const [how, own] of Object.entries(OTHERWISE)) if (own) expect(items).toContainEqual(expect.objectContaining({ how, ...own }));
  });
});

// The Mac's QuitGuardTests.
describe('quitting', () => {
  const idle: QuitWork = { proExporting: false, proBatchLeft: 0, proAutoRunning: false, unsavedEditsOf: null, autoExporting: false, autoPhotosInProgress: 0, packerRunning: false };
  it('asks only when something would be lost', () => {
    expect(quitQuestion(idle)).toBeNull();
    expect(quitQuestion({ ...idle, autoPhotosInProgress: 1 })).toEqual({ message: 'Auto is still working on 1 photo.', confirmLabel: 'Quit Anyway' });
    expect(quitQuestion({ ...idle, autoPhotosInProgress: 3 })?.message).toBe('Auto is still working on 3 photos.');
    // Said once: a running export is the reason its photos are in progress.
    expect(quitQuestion({ ...idle, autoExporting: true, autoPhotosInProgress: 3 })?.message).not.toContain('3 photos');
    expect(quitQuestion({ ...idle, proBatchLeft: 1 })?.message).toBe('1 of the picked photos is not exported yet.');
    expect(quitQuestion({ ...idle, packerRunning: true })?.message).toContain('Packer');
    expect(quitQuestion({ ...idle, proExporting: true, unsavedEditsOf: 'a.dng' })?.message.split('\n')).toHaveLength(2);
  });
});
