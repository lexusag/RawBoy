import { beforeEach, expect, test, vi } from 'vitest';
import { invoke } from '@tauri-apps/api/core';
import type { SharedBuffers } from '@rawboy/viewer/host-tauri';
import type { Decoder } from '../../engine/raw/RawWorker';
import { same } from '../compareDecoders';
import { NativeDecoder } from '../NativeDecoder';

vi.mock('@tauri-apps/api/core', async (original) => ({ ...(await original<object>()), invoke: vi.fn() }));

const metadata = {
  make: 'Sony', model: 'A7 III', lensMake: '', lensModel: '', artist: '', copyright: '', dateTimeOriginal: '', subSecTimeOriginal: '',
  offsetTimeOriginal: '', exposureTime: 0.01, fNumber: null, exposureBias: null, focalLength: null, focalLength35mm: null, iso: 100, gps: null,
};
const opened = {
  photo: 7, width: 60, height: 40, description: 'd', camera: 'c', iso: 100, baselineExposure: null, clipLevel: 1, displayReferred: false,
  asShotWhite: [0.3, 0.3], lensName: '', lensInfo: [1, null], lensShading: [1.5], metadata, depthMap: null,
};

const answers: Record<string, unknown> = {};
const wasm = { ready: Promise.resolve({ dngSdk: false, threads: true }), call: vi.fn(async () => 'wasm') };
const shared = { take: vi.fn(async ({ length }: { length: number }) => new ArrayBuffer(length)) };
const decoder = () => new NativeDecoder(wasm as unknown as Decoder, shared as unknown as SharedBuffers);

beforeEach(() => {
  vi.clearAllMocks();
  for (const k of Object.keys(answers)) delete answers[k];
  Object.assign(answers, { engine: { dngSdk: true }, open: opened, downsample: { id: 1, length: 36 }, copy_tile: { id: 2, length: 24 } });
  vi.mocked(invoke).mockImplementation(async (command) => {
    const answer = answers[command.replace('plugin:photos|', '')];
    if (answer instanceof Error) throw { code: 'io', message: answer.message };
    return answer;
  });
});

const full = { extraBlack: 0, draft: false };

test('opens by path, with NaN where Rust sent null', async () => {
  const r = (await decoder().openPath('C:\\a.arw', full))!;
  expect(r).toMatchObject({ handle: -7, fullWidth: 60, fullHeight: 40, baselineExposure: NaN, depthMap: null });
  expect(r.lensInfo).toEqual(Float64Array.of(1, NaN));
  expect(r.lensShading).toEqual(Float32Array.of(1.5));
  expect(r.metadata).toMatchObject({ exposureTime: 0.01, fNumber: NaN, gps: null });
  expect(r).not.toHaveProperty('photo');
});

test('leaves the worker what the engine does not do', async () => {
  const d = decoder();
  expect(await d.openPath('C:\\a.HEIC', full)).toBe(null);
  expect(await d.openPath('C:\\a.png', full)).toBe(null);
  expect(await d.openPath('C:\\a.arw', { extraBlack: 0, draft: true })).toBe(null);
  expect(await d.call({ op: 'noiseLevel', handle: 7 })).toBe('wasm');
  expect(await d.call({ op: 'release', id: 1 })).toBe('wasm');
});

test('pixels of its own photos come in shared memory', async () => {
  const d = decoder();
  const small = await d.call<Uint16Array>({ op: 'downsample', handle: -7, width: 3, height: 2, boost: true });
  expect(small).toHaveLength(18);
  expect(invoke).toHaveBeenLastCalledWith('plugin:photos|downsample', {
    photo: 7, width: 3, height: 2, boost: true, region: { x: 0, y: 0, width: 3, height: 2 },
  });
  await d.call({ op: 'copyTile', handle: -7, x: 5, y: 6, width: 2, height: 2 });
  expect(invoke).toHaveBeenLastCalledWith('plugin:photos|copy_tile', { photo: 7, region: { x: 5, y: 6, width: 2, height: 2 } });
  expect(wasm.call).not.toHaveBeenCalled();
});

test('without the engine everything is the worker\'s; a photo it cannot read is an error', async () => {
  const warned = vi.spyOn(console, 'warn').mockImplementation(() => {});
  answers.engine = new Error('no DLL');
  const without = decoder();
  expect(await without.ready).toEqual({ dngSdk: false, threads: true });
  expect(await without.openPath('C:\\a.arw', full)).toBe(null);
  expect(warned).toHaveBeenCalled();
  answers.engine = { dngSdk: true };
  answers.open = new Error('Cannot decode file');
  await expect(decoder().openPath('C:\\a.arw', full)).rejects.toThrow('Cannot decode file');
});

test('same compares to the last bit', () => {
  expect(same({ a: Float32Array.of(1, NaN), b: null }, { a: Float32Array.of(1, NaN), b: null })).toBe(true);
  expect(same({ a: Uint16Array.of(1) }, { a: Uint16Array.of(2) })).toBe(false);
  expect(same({ a: 1 }, { a: 1, b: undefined })).toBe(true);
  expect(same([1, 2], [1])).toBe(false);
  expect(same(0, NaN)).toBe(false);
});
