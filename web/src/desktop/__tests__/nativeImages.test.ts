import { afterEach, beforeEach, expect, test, vi } from 'vitest';
import { invoke } from '@tauri-apps/api/core';
import { windowsPaths, type FileHost } from '@rawboy/viewer/host';
import type { SharedBuffers, SharedRef } from '@rawboy/viewer/host-tauri';
import type { ImageSpec } from '../../engine/export/ImageFile';
import { tiffLayout } from '../../engine/export/TiffWriter';
import { PathFile } from '../../platform/PathFile';
import type { Platform } from '../../platform/platform';
import { nativeImage } from '../NativeImages';
import { NativePacker } from '../NativePacker';
import { RowMemory } from '../RowMemory';

vi.mock('@tauri-apps/api/core', async (original) => ({
  ...(await original<object>()),
  invoke: vi.fn(),
  Channel: class { constructor(readonly told: (message: unknown) => void) {} },
}));

const files = { paths: windowsPaths, stat: async () => ({ kind: 'file', size: 3, modified: 0, onlineOnly: false }) } as unknown as FileHost;
const folder = { path: 'C:\\Київ', name: 'Київ' };
const nameFor = (c: number) => (c === 0 ? 'a.jpg' : `a-00${c}.jpg`);
const metadata = {
  make: 'Sony', model: 'A7 III', lensMake: '', lensModel: '', artist: '', copyright: '', dateTimeOriginal: '', subSecTimeOriginal: '',
  offsetTimeOriginal: '', exposureTime: 0.01, fNumber: NaN, exposureBias: NaN, focalLength: NaN, focalLength35mm: NaN, iso: 100, gps: null,
};
const jpeg: ImageSpec = { width: 2, height: 3, format: 'jpeg', jpegQuality: 90, tiffBits: 16, metadata };

/** The memory both sides see, by number. */
let blocks: Map<number, ArrayBuffer>;
const shared = {
  take: async ({ id }: SharedRef) => blocks.get(id)!,
  release: (buffer: ArrayBuffer) => void blocks.forEach((b, id) => b === buffer && blocks.delete(id)),
} as unknown as SharedBuffers;
const imageOf = (spec: ImageSpec) => nativeImage(files, folder, nameFor, new RowMemory(shared))(spec);

/** The commands in order, without those for memory: name, arguments (from the header when there is a body), body or rows. */
let calls: [string, Record<string, unknown>, Uint8Array?][];
let made: number;
let dropped: number[];
let answers: Record<string, (args: Record<string, unknown>) => unknown>;

afterEach(() => void vi.useRealTimers());
beforeEach(() => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
  calls = [];
  blocks = new Map();
  made = 0;
  dropped = [];
  answers = { begin_jpeg: () => 5, begin_tiff: () => 6, write_rows: () => [], keep_file: () => true };
  vi.mocked(invoke).mockImplementation(async (command, args, options) => {
    const header = (options?.headers as Record<string, string> | undefined)?.args;
    const name = command.replace('plugin:photos|', '');
    if (header) expect(header).toMatch(/^[\x20-\x7e]*$/);
    const all = header ? JSON.parse(header) : args;
    if (name === 'row_memory') {
      const id = ++made;
      blocks.set(id, new ArrayBuffer(all.length));
      return { id, length: all.length };
    }
    if (name === 'drop_row_memory') return dropped.push(all.id);
    const rows = name === 'write_rows' ? new Uint8Array(blocks.get(all.rows.id)!, 0, all.rows.length) : null;
    calls.push([name, all, (rows ?? (header ? (args as Uint8Array) : undefined))?.slice()]);
    return answers[name]?.(all);
  });
});
const names = () => calls.map(([name]) => name);

test('a JPEG goes to disk row by row and takes the first free name', async () => {
  answers.keep_file = ({ path }) => path !== 'C:\\Київ\\a.jpg';
  const image = await imageOf(jpeg);
  const band = Uint16Array.of(1, 2, 3, 4, 5, 6);
  await image.writeRows(band, 1);
  band.fill(9); // the caller's again
  await image.writeRows(band.subarray(), 1);
  await image.writeRows(band, 1);
  expect(await image.finish()).toBe('a-001.jpg');

  expect(names()).toEqual(['begin_jpeg', 'write_rows', 'write_rows', 'write_rows', 'finish_image', 'keep_file', 'keep_file']);
  expect(calls[0][1]).toEqual({ folder: 'C:\\Київ', width: 2, height: 3, quality: 90 });
  expect(new TextDecoder().decode(calls[0][2]!.subarray(0, 8))).toBe('Exif\0\0II');
  expect([...new Uint16Array(calls[1][2]!.buffer)]).toEqual([1, 2, 3, 4, 5, 6]);
  expect([...new Uint16Array(calls[2][2]!.buffer)]).toEqual([9, 9, 9, 9, 9, 9]);
  expect(calls.at(-1)![1]).toEqual({ file: 5, path: 'C:\\Київ\\a-001.jpg' });
});

test('a TIFF gets its header last, with the sizes of the strips', async () => {
  const spec: ImageSpec = { ...jpeg, format: 'tiff', width: 30000, height: 4 };
  const { rowsPerStrip } = tiffLayout(30000, 4, 16);
  expect(rowsPerStrip).toBe(1);
  let size = 1000;
  answers.write_rows = () => [size++, size++];
  const image = await imageOf(spec);
  await image.writeRows(new Uint16Array(6), 2);
  await image.writeRows(new Uint16Array(6), 2);
  await image.finish();
  const { headerLength, ...begun } = calls[0][1];
  expect(begun).toEqual({ folder: 'C:\\Київ', width: 30000, height: 4, bits: 16, rowsPerStrip });
  const header = calls.find(([name]) => name === 'finish_image')![2]!;
  expect(header.length).toBe(headerLength);
  const longs = new Set(Array.from({ length: header.length - 3 }, (_, i) => new DataView(header.buffer).getUint32(i, true)));
  for (const sizes of [1000, 1001, 1002, 1003]) expect(longs).toContain(sizes);
});

test('a failed write ends the export and leaves nothing', async () => {
  answers.write_rows = () => { throw { code: 'io', message: 'The disk is full' }; };
  const image = await imageOf(jpeg);
  await image.writeRows(new Uint16Array(6), 1);
  await expect(image.finish()).rejects.toThrow('The disk is full');
  await expect(image.writeRows(new Uint16Array(6), 1)).rejects.toThrow('The disk is full');
  await image.abort();
  expect(names()).toEqual(['begin_jpeg', 'write_rows', 'drop_file']);
});

test('no more than a few bands wait for the encoder', async () => {
  let release = () => {};
  answers.write_rows = () => new Promise((ok) => (release = () => ok([])));
  const image = await imageOf(jpeg);
  const band = new Uint16Array(75 * 2 ** 20); // 150 MB
  await image.writeRows(band, 1);
  let second = false;
  const more = Promise.resolve(image.writeRows(band, 1)).then(() => (second = true));
  await new Promise((ok) => setImmediate(ok));
  expect(second).toBe(false);
  release();
  await more;
  expect(made).toBe(1); // the first band's memory again
});

test('memory serves the next bands, and goes when nobody needs it', async () => {
  const memory = new RowMemory(shared);
  const [a, b] = [await memory.hold(new Uint16Array(8)), await memory.hold(new Uint16Array(8))];
  a.release();
  const small = await memory.hold(Uint16Array.of(7));
  expect(small.rows).toEqual({ id: a.rows.id, length: 2 });
  b.release();
  small.release();
  vi.advanceTimersByTime(4000);
  (await memory.hold(new Uint16Array(4))).release();
  vi.advanceTimersByTime(4000);
  expect(dropped).toEqual([]);
  vi.advanceTimersByTime(1000);
  expect(dropped.sort()).toEqual([1, 2]);
  expect(blocks.size).toBe(0);
});

test('one band fits, however large; a failure leaves room', async () => {
  const memory = new RowMemory({ ...shared, take: async () => { throw new Error('no memory'); } } as unknown as SharedBuffers);
  const large = new Uint16Array(150 * 2 ** 20);
  await expect(memory.hold(large)).rejects.toThrow('no memory');
  await expect(memory.hold(large)).rejects.toThrow('no memory');
});

test('the Packer packs by path and drops what it cannot name', async () => {
  answers.engine = () => ({ dngSdk: true });
  answers.pack_raw = () => ({ file: 8, size: 123, info: { make: 'Sony' } });
  const platform = { files, downloads: async () => folder } as unknown as Platform;
  const packer = new NativePacker(platform);
  const raw = await PathFile.open(files, 'D:\\a.ARW');
  const options = { mode: 'small' } as never;
  expect(await packer.pack(raw, options, { kind: 'downloads' }, nameFor)).toEqual({ name: 'a.jpg', size: 123, info: { make: 'Sony' } });
  expect(calls.slice(-2)).toEqual([
    ['pack_raw', { id: expect.any(String), path: 'D:\\a.ARW', folder: 'C:\\Київ', options, progress: expect.anything() }, undefined],
    ['keep_file', { file: 8, path: 'C:\\Київ\\a.jpg' }, undefined],
  ]);
  answers.keep_file = () => { throw { message: 'Access denied' }; };
  await expect(packer.pack(raw, options, { kind: 'folder', folder }, nameFor)).rejects.toThrow('Access denied');
  expect(calls.at(-1)).toEqual(['drop_file', { file: 8 }, undefined]);
});

test('the Packer gives no name to a file that was finished as Stop was pressed', async () => {
  answers.engine = () => ({ dngSdk: true });
  const packer = new NativePacker({ files } as unknown as Platform);
  const raw = await PathFile.open(files, 'D:\\a.ARW');
  // While its answer is on the way, and between two names.
  for (const during of ['pack_raw', 'keep_file']) {
    const stopping = new AbortController();
    const answer = (command: string, value: unknown) => () => {
      if (command === during) stopping.abort();
      return value;
    };
    answers.pack_raw = answer('pack_raw', { file: 8, size: 123, info: {} });
    answers.keep_file = answer('keep_file', false);
    calls = [];
    await expect(packer.pack(raw, {} as never, { kind: 'folder', folder }, nameFor, { signal: stopping.signal })).rejects.toMatchObject({ name: 'AbortError' });
    expect(names().filter((n) => n === 'keep_file')).toHaveLength(during === 'keep_file' ? 1 : 0);
    expect(calls.at(-1)).toEqual(['drop_file', { file: 8 }, undefined]);
  }
});

test('the Packer tells how far it is, and stops when asked', async () => {
  answers.engine = () => ({ dngSdk: true });
  let stop = () => {};
  answers.pack_raw = ({ progress }) => {
    (progress as { told(percent: number): void }).told(40);
    return new Promise((_, failed) => (stop = () => failed({ message: 'Cancelled' })));
  };
  answers.stop_packing = () => stop();
  const packer = new NativePacker({ files } as unknown as Platform);
  const told: number[] = [];
  const stopping = new AbortController();
  const packed = packer.pack(await PathFile.open(files, 'D:\\a.ARW'), {} as never, { kind: 'folder', folder }, nameFor, { signal: stopping.signal, onProgress: (f) => told.push(f) });
  await vi.waitFor(() => expect(told).toEqual([0.4]));
  stopping.abort();
  await expect(packed).rejects.toMatchObject({ name: 'AbortError' });
  const [pack, stopped] = calls.slice(-2);
  expect([pack[0], stopped]).toEqual(['pack_raw', ['stop_packing', { id: pack[1].id }, undefined]]);
  // One that was stopped before it began never starts.
  const before = calls.length;
  await expect(packer.pack(await PathFile.open(files, 'D:\\a.ARW'), {} as never, { kind: 'folder', folder }, nameFor, { signal: stopping.signal })).rejects.toMatchObject({ name: 'AbortError' });
  expect(calls.slice(before).map(([name]) => name)).not.toContain('pack_raw');
});
