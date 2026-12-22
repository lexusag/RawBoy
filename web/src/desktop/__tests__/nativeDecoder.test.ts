import { beforeEach, expect, test, vi } from 'vitest';
import { invoke } from '@tauri-apps/api/core';
import type { SharedBuffers, SharedRef } from '@rawboy/viewer/host-tauri';
import type { Decoder } from '../../engine/raw/RawWorker';
import { same, sameButLastBit, sameSpots } from '../compareDecoders';
import { lanesOf, NativeDecoder } from '../NativeDecoder';
import type { RowMemory } from '../RowMemory';

vi.mock('@tauri-apps/api/core', async (original) => ({ ...(await original<object>()), invoke: vi.fn() }));

const metadata = {
  make: 'Sony', model: 'A7 III', lensMake: '', lensModel: '', artist: '', copyright: '', dateTimeOriginal: '', subSecTimeOriginal: '',
  offsetTimeOriginal: '', exposureTime: 0.01, fNumber: null, exposureBias: null, focalLength: null, focalLength35mm: null, iso: 100, gps: null,
};
const opened = {
  photo: 7, width: 60, height: 40, fullWidth: 120, fullHeight: 80, description: 'd', camera: 'c', iso: 100, baselineExposure: null, clipLevel: 1, displayReferred: false,
  asShotWhite: [0.3, 0.3], lensName: '', lensInfo: [1, null], lensShading: [1.5], metadata, depthMap: null,
};

const answers: Record<string, unknown> = {};
const wasm = { ready: Promise.resolve({ dngSdk: false, threads: true }), call: vi.fn(async () => 'wasm') };
const shared = { take: vi.fn(async ({ length }: { length: number }) => new ArrayBuffer(length)) };
const held = { rows: { id: 3, length: 4 }, release: vi.fn() };
const memory = { hold: vi.fn(async (_: Uint16Array): Promise<{ rows: SharedRef; release(): void }> => held) };
const startWasm = vi.fn(() => wasm as unknown as Decoder);
const decoder = () => new NativeDecoder(startWasm, shared as unknown as SharedBuffers, memory as unknown as RowMemory);

beforeEach(() => {
  vi.clearAllMocks();
  for (const k of Object.keys(answers)) delete answers[k];
  Object.assign(answers, { engine: { dngSdk: true, memory: 16 * 2 ** 30 }, open: opened, downsample: { id: 1, length: 36 }, copy_tile: { id: 2, length: 24 } });
  vi.mocked(invoke).mockImplementation(async (command) => {
    const answer = answers[command.replace('plugin:photos|', '')];
    if (answer instanceof Error) throw { code: 'io', message: answer.message };
    return answer;
  });
});

const full = { extraBlack: 0, draft: false };

test('opens by path, with NaN where Rust sent null', async () => {
  const r = (await decoder().openPath('C:\\a.arw', full))!;
  expect(r).toMatchObject({ handle: -7, fullWidth: 120, fullHeight: 80, baselineExposure: NaN, depthMap: null });
  expect(r.lensInfo).toEqual(Float64Array.of(1, NaN));
  expect(r.lensShading).toEqual(Float32Array.of(1.5));
  expect(r.metadata).toMatchObject({ exposureTime: 0.01, fNumber: NaN, gps: null });
  expect(r).not.toHaveProperty('photo');
  expect(invoke).toHaveBeenLastCalledWith('plugin:photos|open', { path: 'C:\\a.arw', ...full });
  expect(startWasm).not.toHaveBeenCalled();
});

test('leaves the worker what the engine does not do', async () => {
  const d = decoder();
  expect(await d.openPath('C:\\a.HEIC', full)).toBe(null);
  expect(await d.openPath('C:\\a.png', full)).toBe(null);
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

/** The floats of the last request's body, and its header. */
function sent() {
  const [, body, options] = vi.mocked(invoke).mock.lastCall!;
  return [[...new Float32Array((body as Uint8Array).buffer)], JSON.parse((options!.headers as Record<string, string>).args)];
}

test('healing sends its lists as bytes and answers as the worker does', async () => {
  const d = decoder();
  const heal = { op: 'syncHeal', handle: -7, spots: Float32Array.of(1, 2, 3, 4), packedStrokes: Float32Array.of(5), mask: Float32Array.of(6, 7), maskW: 2, maskH: 1 } as const;
  answers.sync_heal = { dirty: [10, 20, 30, 40], sources: [[1.5, 2.5]] };
  expect(await d.call(heal)).toEqual(Float32Array.of(10, 20, 30, 40, 1.5, 2.5));
  expect(sent()).toEqual([[1, 2, 3, 4, 5, 6, 7], { photo: 7, spots: 4, strokes: 1, maskWidth: 2, maskHeight: 1 }]);
  answers.sync_heal = { dirty: null, sources: [] };
  expect(await d.call(heal)).toEqual(new Float32Array(4));

  answers.detect_blemishes = [1, 2, 3, 0.5];
  expect(await d.call({ op: 'detectBlemishes', handle: -7, mask: Float32Array.of(1, 0), maskW: 2, maskH: 1, faceDiameter: 300 })).toEqual(Float32Array.of(1, 2, 3, 0.5));
  expect(sent()).toEqual([[1, 0], { photo: 7, maskWidth: 2, maskHeight: 1, faceDiameter: 300 }]);
});

test('shrinks bands itself, others stay the worker\'s', async () => {
  const d = decoder();
  answers.downscaler = 4;
  const id = await d.call<number>({ op: 'downscalerCreate', inW: 4, inH: 4, outW: 2, outH: 2 });
  expect(id).toBe(-4);
  expect(invoke).toHaveBeenLastCalledWith('plugin:photos|downscaler', { from: [4, 4], to: [2, 2] });
  answers.downscaler_push = null; // nothing is finished yet
  const band = Uint16Array.of(0, 0, 1, 2).subarray(2);
  expect(await d.call({ op: 'downscalerPush', id, rows: band, count: 1 })).toEqual(new Uint16Array());
  expect(memory.hold).toHaveBeenCalledWith(band);
  expect(invoke).toHaveBeenLastCalledWith('plugin:photos|downscaler_push', { id: 4, rows: held.rows });
  expect(held.release).toHaveBeenCalledOnce();
  answers.downscaler_finish = { id: 9, length: 12 };
  expect(await d.call({ op: 'downscalerFinish', id })).toHaveLength(6);
  await d.call({ op: 'release', id });
  expect(invoke).toHaveBeenLastCalledWith('plugin:photos|downscaler_drop', { id: 4 });
  expect(await d.call({ op: 'jpegWrite', id: 3, rows: band, count: 1 })).toBe('wasm');
});

test('JPEG XL is its own with the DNG SDK, else the worker\'s', async () => {
  answers.decode_jxl = { width: 2, height: 1, rgba: { id: 3, length: 8 } };
  const jxl = { op: 'decodeJxl', bytes: new ArrayBuffer(4) } as const;
  expect(await decoder().call(jxl)).toEqual({ width: 2, height: 1, rgba: new Uint8Array(8) });
  answers.engine = { dngSdk: false, memory: 0 };
  expect(await decoder().call(jxl)).toBe('wasm');
});

test('Auto gets as many lanes as on the Mac', () => {
  const GB = 2 ** 30;
  expect(lanesOf(20, 31.7 * GB)).toBe(3);
  expect(lanesOf(20, 15.8 * GB)).toBe(2);
  expect(lanesOf(8, 64 * GB)).toBe(2);
  expect(lanesOf(2, 4 * GB)).toBe(1);
});

test('without the engine everything is the worker\'s; a photo it cannot read is an error', async () => {
  const warned = vi.spyOn(console, 'warn').mockImplementation(() => {});
  answers.engine = new Error('no DLL');
  const without = decoder();
  expect(await without.ready).toEqual({ dngSdk: false, threads: true });
  expect(await without.openPath('C:\\a.arw', full)).toBe(null);
  expect(warned).toHaveBeenCalled();
  expect(without.lanes).toBe(undefined);
  answers.engine = { dngSdk: true, memory: 0 };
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

test('spots may change places, not be others', () => {
  const spots = Float32Array.of(10, 20, 3, 5, 30, 40, 3, 5.00001);
  expect(sameSpots(spots, Float32Array.of(30, 40, 3, 5, 10, 20, 3, 5))).toBe(true);
  expect(sameSpots(spots, Float32Array.of(30, 41, 3, 5, 10, 20, 3, 5))).toBe(false);
  expect(sameSpots(spots, Float32Array.of(30, 40, 3, 5.1, 10, 20, 3, 5))).toBe(false);
  expect(sameSpots(spots, spots.subarray(0, 4))).toBe(false);
});

test('healed pixels may be one step apart', () => {
  expect(sameButLastBit(Uint16Array.of(100, 7), Uint16Array.of(101, 7))).toBe(true);
  expect(sameButLastBit(Uint16Array.of(100, 7), Uint16Array.of(102, 7))).toBe(false);
  expect(sameButLastBit(Uint16Array.of(100), Uint16Array.of(100, 7))).toBe(false);
});
