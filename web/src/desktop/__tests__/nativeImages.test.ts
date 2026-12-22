import { beforeEach, expect, test, vi } from 'vitest';
import { invoke } from '@tauri-apps/api/core';
import { windowsPaths, type FileHost } from '@rawboy/viewer/host';
import type { ImageSpec } from '../../engine/export/ImageFile';
import { tiffLayout } from '../../engine/export/TiffWriter';
import { PathFile } from '../../platform/PathFile';
import type { Platform } from '../../platform/platform';
import { nativeImage } from '../NativeImages';
import { NativePacker } from '../NativePacker';

vi.mock('@tauri-apps/api/core', async (original) => ({ ...(await original<object>()), invoke: vi.fn() }));

const files = { paths: windowsPaths, stat: async () => ({ kind: 'file', size: 3, modified: 0, onlineOnly: false }) } as unknown as FileHost;
const folder = { path: 'C:\\Київ', name: 'Київ' };
const nameFor = (c: number) => (c === 0 ? 'a.jpg' : `a-00${c}.jpg`);
const metadata = {
  make: 'Sony', model: 'A7 III', lensMake: '', lensModel: '', artist: '', copyright: '', dateTimeOriginal: '', subSecTimeOriginal: '',
  offsetTimeOriginal: '', exposureTime: 0.01, fNumber: NaN, exposureBias: NaN, focalLength: NaN, focalLength35mm: NaN, iso: 100, gps: null,
};
const jpeg: ImageSpec = { width: 2, height: 3, format: 'jpeg', jpegQuality: 90, tiffBits: 16, metadata };

/** The commands in order: name, arguments (from the header when there is a body), body. */
let calls: [string, Record<string, unknown>, Uint8Array?][];
let answers: Record<string, (args: Record<string, unknown>) => unknown>;

beforeEach(() => {
  calls = [];
  answers = { begin_jpeg: () => 5, begin_tiff: () => 6, write_rows: () => [], keep_file: () => true };
  vi.mocked(invoke).mockImplementation(async (command, args, options) => {
    const header = (options?.headers as Record<string, string> | undefined)?.args;
    const name = command.replace('plugin:photos|', '');
    if (header) expect(header).toMatch(/^[\x20-\x7e]*$/);
    const all = header ? JSON.parse(header) : args;
    calls.push([name, all, header ? (args as Uint8Array).slice() : undefined]);
    return answers[name]?.(all);
  });
});
const names = () => calls.map(([name]) => name);

test('a JPEG goes to disk row by row and takes the first free name', async () => {
  answers.keep_file = ({ path }) => path !== 'C:\\Київ\\a.jpg';
  const image = await nativeImage(files, folder, nameFor)(jpeg);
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
  const image = await nativeImage(files, folder, nameFor)(spec);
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
  const image = await nativeImage(files, folder, nameFor)(jpeg);
  await image.writeRows(new Uint16Array(6), 1);
  await expect(image.finish()).rejects.toThrow('The disk is full');
  await expect(image.writeRows(new Uint16Array(6), 1)).rejects.toThrow('The disk is full');
  await image.abort();
  expect(names()).toEqual(['begin_jpeg', 'write_rows', 'drop_file']);
});

test('no more than a few bands wait for the encoder', async () => {
  let release = () => {};
  answers.write_rows = () => new Promise((ok) => (release = () => ok([])));
  const image = await nativeImage(files, folder, nameFor)(jpeg);
  const band = new Uint16Array(75 * 2 ** 20); // 150 MB
  await image.writeRows(band, 1);
  let second = false;
  const more = Promise.resolve(image.writeRows(band, 1)).then(() => (second = true));
  await new Promise((ok) => setTimeout(ok, 20));
  expect(second).toBe(false);
  release();
  await more;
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
    ['pack_raw', { path: 'D:\\a.ARW', folder: 'C:\\Київ', options }, undefined],
    ['keep_file', { file: 8, path: 'C:\\Київ\\a.jpg' }, undefined],
  ]);
  answers.keep_file = () => { throw { message: 'Access denied' }; };
  await expect(packer.pack(raw, options, { kind: 'folder', folder }, nameFor)).rejects.toThrow('Access denied');
  expect(calls.at(-1)).toEqual(['drop_file', { file: 8 }, undefined]);
});
