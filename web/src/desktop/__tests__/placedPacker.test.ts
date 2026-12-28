import { MemoryFileHost } from '@rawboy/viewer/host';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { PackerWorker, type Output, type PackerEngine, type PackRunning } from '../../packer/PackerEngine';
import { PackerStore, runProgress } from '../../packer/PackerStore';
import type { PackInfo, PackOptions } from '../../packer/protocol';
import { DEFAULT_SETTINGS } from '../../packer/settings';
import { previewSources } from '../../packer/PreviewModal';
import { PathFile } from '../../platform/PathFile';
import { setPlatform, type Platform } from '../../platform/platform';
import { rawsIn } from '../packFiles';
import { menuOf } from '../PackTab';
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

  it('the raw stays when its DNG isn’t whole on the disk', async () => {
    const recycle = vi.spyOn(files, 'recycle');
    for (const contents of [null, 'dn']) {
      vi.spyOn(engine, 'pack').mockImplementationOnce(async () => {
        if (contents) await write(at('Trip', 'x.dng'), contents);
        return { name: 'x.dng', size: 3, info: {} as PackInfo };
      });
      expect(await pack(at('Trip', 'a.RAF'), { recycleSources: true })).toMatchObject({ recycled: false, notes: ['the raw stayed: its DNG couldn’t be checked'] });
    }
    expect(recycle).not.toHaveBeenCalled();
  });

  it('nothing is made or moved once Stop is pressed', async () => {
    const recycle = vi.spyOn(files, 'recycle');
    const output = { ...PLACED, subfolder: 'packed', recycleSources: true };
    const raw = await PathFile.open(files, at('Trip', 'a.RAF'));
    const early = new AbortController();
    const stat = files.stat.bind(files);
    vi.spyOn(files, 'stat').mockImplementationOnce(async (p) => {
      early.abort();
      return stat(p);
    });
    await expect(packer.pack(raw, {} as PackOptions, output, () => 'x.dng', { signal: early.signal })).rejects.toMatchObject({ name: 'AbortError' });
    expect(await names(at('Trip'))).toEqual(['Day 1', 'a.RAF']);
    // Too late to take the DNG back: it stays, and so does the raw.
    const late = new AbortController();
    const done = engine.pack;
    vi.spyOn(engine, 'pack').mockImplementationOnce(async (...args) => {
      const packed = await done(...args);
      late.abort();
      return packed;
    });
    expect(await packer.pack(raw, {} as PackOptions, output, () => 'x.dng', { signal: late.signal })).toMatchObject({ recycled: false, notes: ['the raw stayed: packing was stopped'] });
    expect(await names(at('Trip', 'packed'))).toEqual(['x.dng']);
    expect(recycle).not.toHaveBeenCalled();
  });
});

describe('without the native engine', () => {
  /** Finishes the packs under way; each DNG has its raw's own bytes. */
  let work: (() => void)[];
  beforeEach(() => {
    work = [];
    vi.stubGlobal('document', { baseURI: 'http://localhost/' });
    vi.stubGlobal('Worker', class {
      onmessage: ((ev: MessageEvent) => void) | null = null;
      postMessage({ id, req }: { id: number; req: { op: string; bytes?: ArrayBuffer } }) {
        const answer = () => this.onmessage?.({ data: { id, ok: true, result: { dng: new Uint8Array(req.bytes ?? new ArrayBuffer(0)), info: {} } } } as MessageEvent);
        if (req.op === 'pack') work.push(answer);
        else queueMicrotask(answer);
      }
      terminate() {}
    });
    setPlatform({ files, write: async (path: string, blob: Blob) => files.writeFileAtomic(path, new Uint8Array(await blob.arrayBuffer())) } as unknown as Platform);
  });
  afterEach(() => {
    vi.unstubAllGlobals();
    setPlatform(null);
  });
  const pack = async (path: string, name: string, signal?: AbortSignal) =>
    new PlacedPacker(new PackerWorker(true), files).pack(
      await PathFile.open(files, path), {} as PackOptions, { ...PLACED, recycleSources: true }, (c) => `${name}${c ? `-${c}` : ''}.dng`, { signal },
    );

  it('files packed at once never take each other’s names, and each raw goes only for its own DNG', async () => {
    const raws = ['c.CR3', 'c.DNG', 'C.ARW'];
    for (const raw of raws) await write(at('Trip', raw), `picture of ${raw}`);
    const packed = raws.map((raw) => pack(at('Trip', raw), `${raw[0]}-packed`));
    await vi.waitFor(() => expect(work).toHaveLength(3));
    for (const finish of work) finish();
    const paths = (await Promise.all(packed)).map((p) => p.path!);
    expect(new Set(paths.map((p) => p.toLowerCase())).size).toBe(3);
    const contents = await Promise.all(paths.map(async (p) => new TextDecoder().decode(await files.readFile(p))));
    expect(contents).toEqual(raws.map((raw) => `picture of ${raw}`));
    expect((await names(at('Trip'))).filter((n) => raws.includes(n))).toEqual([]);
  });

  it('Stop leaves no DNG and the raw where it is', async () => {
    const stop = new AbortController();
    const packed = pack(at('Trip', 'a.RAF'), 'a-packed', stop.signal);
    await vi.waitFor(() => expect(work).toHaveLength(1));
    stop.abort();
    work[0]();
    await expect(packed).rejects.toMatchObject({ name: 'AbortError' });
    expect(await names(at('Trip'))).toEqual(['Day 1', 'a.RAF']);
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

  it('counts finished files that were cleared during the run', async () => {
    isHeld = true;
    const store = await newStore(at('Trip'));
    const run = store.start(one, PLACED);
    await vi.waitFor(() => expect(packing).toHaveLength(1));
    packing[0].finish();
    await vi.waitFor(() => expect(packing).toHaveLength(2));
    const before = runProgress(store.getState());
    expect(before).toMatchObject({ files: 2, finished: 1, saved: 1 });
    store.clearDone();
    expect(statuses(store)).toEqual({ 'b.RAF': 'packing' });
    expect(runProgress(store.getState())).toEqual(before);
    store.cancel();
    expect(await run).toMatchObject({ done: 1, before: 4, after: 3, stopped: true });
    expect(store.getState().runGone).toEqual([]);
  });

  it('a file added just as the run ends is not packed behind the user’s back', async () => {
    // Whenever it comes in the moments after the last file is done.
    for (let moment = 0; moment < 8; moment++) {
      const store = await newStore(at('Trip', 'a.RAF'));
      const late = (await rawsIn(files, [at('Trip', 'Day 1')])).files;
      const add = (after: number) => (after ? queueMicrotask(() => add(after - 1)) : store.add(late));
      const unsubscribe = store.subscribe(() => {
        if (store.getState().items[0].status !== 'done') return;
        unsubscribe();
        add(moment);
      });
      expect(await store.start(one, PLACED)).toMatchObject({ failed: 0, stopped: false });
      expect(store.getState().running).toBe(false);
      expect(Object.values(statuses(store))).not.toContain('packing');
      await vi.waitFor(() => expect(['ready', 'done']).toContain(statuses(store)['b.RAF']));
    }
  });

  it('a raw in the Recycle Bin shows its DNG and isn’t packed again', async () => {
    const store = await newStore(at('Trip', 'a.RAF'));
    await store.start(one, { ...PLACED, recycleSources: true });
    const [item] = store.getState().items;
    expect(item).toMatchObject({ status: 'done', recycled: true });
    expect(previewSources(item).map((f) => (f as PathFile).path)).toEqual([at('Trip', 'a-packed.dng')]);
    const labels = (s: PackerStore) => menuOf(s.getState().items, {} as never, () => {}).map((m) => m?.label);
    expect(labels(store)).toEqual(['Show in Explorer', 'Preview', undefined, 'Remove']);
    store.packAgain(new Set([item.id]));
    expect(store.getState().items).toEqual([item]);
    // One whose raw stayed has both.
    const other = await newStore(at('Trip', 'Day 1', 'b.RAF'));
    await other.start(one, PLACED);
    expect(previewSources(other.getState().items[0]).map((f) => f.name)).toEqual(['b-packed.dng', 'b.RAF']);
    expect(labels(other)).toContain('Pack Again');
  });

  it('a file that went to the cloud after it was read isn’t tried until asked, and then read again', async () => {
    const store = await newStore(at('Trip', 'a.RAF'));
    await vi.waitFor(() => expect(statuses(store)).toEqual({ 'a.RAF': 'ready' }));
    const stat = files.stat.bind(files);
    let isAway = true;
    vi.spyOn(files, 'stat').mockImplementation(async (p) => ({ ...(await stat(p)), onlineOnly: isAway }));
    expect(await store.start(one, PLACED)).toMatchObject({ failed: 1 });
    expect(store.getState().items).toMatchObject([{ status: 'error', onlineOnly: true, info: { format: 'RAF' } }]);
    expect(await store.start(one, PLACED)).toBeNull();
    const ids = new Set([store.getState().items[0].id]);
    store.retry(ids);
    await vi.waitFor(() => expect(store.getState().items).toMatchObject([{ status: 'error', onlineOnly: true }]));
    isAway = false;
    store.retry(ids);
    await vi.waitFor(() => expect(store.getState().items).toMatchObject([{ status: 'ready', onlineOnly: false }]));
  });
});
