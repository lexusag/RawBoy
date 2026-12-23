import { MemoryFileHost } from '@rawboy/viewer/host';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { Output, PackerEngine, PackRunning } from '../../packer/PackerEngine';
import { PackerStore, runProgress } from '../../packer/PackerStore';
import type { PackInfo, PackOptions } from '../../packer/protocol';
import { DEFAULT_SETTINGS } from '../../packer/settings';
import { PathFile } from '../../platform/PathFile';
import { rawsIn } from '../packFiles';
import { PlacedPacker } from '../PlacedPacker';

const text = (s: string) => new TextEncoder().encode(s);
const PLACED: Extract<Output, { kind: 'placed' }> = { kind: 'placed', root: null, subfolder: '', copySidecars: true, recycleSources: false };

let files: MemoryFileHost;
let at: (...names: string[]) => string;
/** The raws being packed, each to be finished by the test. */
let packing: { name: string; running: PackRunning; finish: () => void }[];
let isHeld: boolean;
let packer: PlacedPacker;

/** Writes "dng" where it is told to, as the native engine. */
const engine: PackerEngine = {
  ready: Promise.resolve({ dngSdk: true, threads: true }),
  inspect: async () => ({ format: 'RAF' }) as PackInfo,
  async pack(file, _options, output, nameFor, running = {}) {
    if (output.kind !== 'folder') throw new Error('no folder');
    if (isHeld) {
      await new Promise<void>((finish, stop) => {
        packing.push({ name: file.name, running, finish });
        running.signal?.addEventListener('abort', () => stop(running.signal!.reason));
      });
    }
    let name = nameFor(0);
    for (let i = 1; (await names(output.folder.path)).includes(name); i++) name = nameFor(i);
    await files.writeFileAtomic(files.paths.join(output.folder.path, name), text('dng'));
    return { name, size: 3, info: { format: 'RAF' } as PackInfo };
  },
  terminate() {},
};

const names = async (folder: string) => (await files.listFolder(folder)).map((e) => e.name).sort();
const write = (path: string, contents = 'raw!') => files.writeFileAtomic(path, text(contents));

beforeEach(async () => {
  files = new MemoryFileHost({ windows: true });
  at = (...parts) => parts.reduce((p, n) => files.paths.join(p, n), files.root);
  await files.mkdir(at('Trip', 'Day 1'));
  await write(at('Trip', 'a.RAF'));
  await write(at('Trip', 'Day 1', 'b.RAF'));
  packing = [];
  isHeld = false;
  packer = new PlacedPacker(engine, files);
});

describe('where packed files go', () => {
  const pack = async (path: string, output: Partial<typeof PLACED> = {}, under: string[] = []) =>
    packer.pack(await PathFile.open(files, path), {} as PackOptions, { ...PLACED, ...output }, (c) => `a-packed${c ? `-${c}` : ''}.dng`, { under });

  it('beside the raw, or in a folder there', async () => {
    expect((await pack(at('Trip', 'a.RAF'))).path).toBe(at('Trip', 'a-packed.dng'));
    expect((await pack(at('Trip', 'a.RAF'))).path).toBe(at('Trip', 'a-packed-1.dng'));
    expect((await pack(at('Trip', 'a.RAF'), { subfolder: ' packed/x ' })).path).toBe(at('Trip', 'packed-x', 'a-packed.dng'));
  });

  it('in a chosen folder, with the folders the raws came in', async () => {
    await files.mkdir(at('Out'));
    expect((await pack(at('Trip', 'Day 1', 'b.RAF'), { root: at('Out'), subfolder: 'dng' }, ['Trip', 'Day 1'])).path).toBe(at('Out', 'Trip', 'Day 1', 'dng', 'a-packed.dng'));
    expect((await pack(at('Trip', 'a.RAF'), { root: at('Out') })).path).toBe(at('Out', 'a-packed.dng'));
  });

  it('with the sidecar, never over one that is there', async () => {
    await write(at('Trip', 'a.RAF.xmp'), 'darktable');
    expect((await pack(at('Trip', 'a.RAF'))).notes).toEqual([]);
    const sidecar = async () => new TextDecoder().decode(await files.readFile(at('Trip', 'a-packed.xmp')));
    expect(await sidecar()).toBe('darktable');
    // NAME.xmp is Adobe's and RawBoy's, and goes first.
    await write(at('Trip', 'a.xmp'), 'rawboy');
    await files.recycle([at('Trip', 'a-packed.dng')]);
    expect((await pack(at('Trip', 'a.RAF'))).notes).toEqual([]);
    expect(await sidecar()).toBe('darktable');
    await files.recycle([at('Trip', 'a-packed.xmp'), at('Trip', 'a-packed.dng')]);
    await pack(at('Trip', 'a.RAF'), { copySidecars: false });
    expect(await names(at('Trip'))).not.toContain('a-packed.xmp');
    await files.recycle([at('Trip', 'a-packed.dng')]);
    await pack(at('Trip', 'a.RAF'));
    expect(await sidecar()).toBe('rawboy');
  });

  it('the raw goes into the Recycle Bin only if asked, and stays where there is none', async () => {
    await pack(at('Trip', 'a.RAF'), { recycleSources: true });
    expect(await names(at('Trip'))).toEqual(['Day 1', 'a-packed.dng']);
    vi.spyOn(files, 'recycle').mockImplementation(async ([path]) => ({ recycled: [], failed: [{ path, error: Object.assign(new Error('x'), { code: 'noRecycleBin' }) }] }));
    expect((await pack(at('Trip', 'Day 1', 'b.RAF'), { recycleSources: true })).notes).toEqual(['the raw stayed: there is no Recycle Bin here']);
  });
});

describe('the app’s list', () => {
  const newStore = async (...paths: string[]) => {
    const store = new PackerStore(() => packer, true);
    store.add((await rawsIn(files, paths)).files);
    return store;
  };
  const statuses = (store: PackerStore) => Object.fromEntries(store.getState().items.map((it) => [it.file.name, it.status]));
  const one = { ...DEFAULT_SETTINGS, filesAtOnce: 1 };

  it('lists placeholders of a cloud folder without reading them, also when tried again', async () => {
    const stat = files.stat.bind(files);
    let isAway = true;
    vi.spyOn(files, 'stat').mockImplementation(async (p) => ({ ...(await stat(p)), onlineOnly: isAway }));
    const store = await newStore(at('Trip', 'a.RAF'));
    const [{ id }] = store.getState().items;
    const failed = { status: 'error', error: 'Online only: download it first', onlineOnly: true };
    expect(store.getState().items).toMatchObject([failed]);
    expect(await store.start(one, PLACED)).toBeNull();
    store.retry(new Set([id]));
    await vi.waitFor(() => expect(store.getState().items).toMatchObject([failed]));
    expect(files.reads).toEqual([]);
    isAway = false;
    store.retry(new Set([id]));
    await vi.waitFor(() => expect(store.getState().items).toMatchObject([{ status: 'ready', onlineOnly: false, error: undefined }]));
  });

  it('stops at once: what was being packed waits again, and nothing is written', async () => {
    isHeld = true;
    const store = await newStore(at('Trip'));
    const run = store.start(one, PLACED);
    await vi.waitFor(() => expect(packing).toHaveLength(1));
    packing[0].running.onProgress!(0.5);
    expect(runProgress(store.getState())).toMatchObject({ files: 2, packing: 1, fraction: 0.25, processed: 2 });
    store.cancel();
    expect(await run).toMatchObject({ done: 0, failed: 0, stopped: true });
    await vi.waitFor(() => expect(statuses(store)).toEqual({ 'a.RAF': 'ready', 'b.RAF': 'ready' }));
    expect(await names(at('Trip'))).toEqual(['Day 1', 'a.RAF']);
    // And packs them all the next time.
    isHeld = false;
    expect(await store.start(one, PLACED)).toMatchObject({ done: 2, stopped: false });
  });

  it('files added during a run join it, up to the files at once', async () => {
    isHeld = true;
    const store = await newStore(at('Trip', 'a.RAF'));
    const run = store.start({ ...one, filesAtOnce: 2 }, PLACED);
    await vi.waitFor(() => expect(packing).toHaveLength(1));
    store.add((await rawsIn(files, [at('Trip', 'Day 1')])).files);
    await vi.waitFor(() => expect(packing.map((p) => p.name)).toEqual(['a.RAF', 'b.RAF']));
    for (const p of packing) p.finish();
    expect(await run).toMatchObject({ done: 2 });
  });

  it('packs a file again only when asked', async () => {
    const store = await newStore(at('Trip', 'a.RAF'));
    await store.start(one, PLACED);
    expect(await store.start(one, PLACED)).toBeNull();
    const [{ id }] = store.getState().items;
    store.packAgain(new Set([id]));
    expect(store.getState().items).toMatchObject([{ status: 'ready', outName: undefined }]);
    await store.start(one, PLACED);
    expect(store.getState().items).toMatchObject([{ status: 'done', outPath: at('Trip', 'a-packed-1.dng') }]);
  });

  it('takes files off the list during a run, but not one being packed', async () => {
    isHeld = true;
    const store = await newStore(at('Trip'));
    const run = store.start(one, PLACED);
    await vi.waitFor(() => expect(packing).toHaveLength(1));
    store.remove(...store.getState().items.map((it) => it.id));
    expect(statuses(store)).toEqual({ 'a.RAF': 'packing' });
    packing[0].finish();
    expect(await run).toMatchObject({ done: 1, stopped: false });
  });
});
