import { afterEach, beforeEach, expect, test, vi } from 'vitest';
import { invoke } from '@tauri-apps/api/core';
import type { SharedBuffers, SharedRef } from '@rawboy/viewer/host-tauri';
import { aiDenoiseFast, runAiDenoise } from '../../engine/retouch/AiDenoiser';
import { setAiHost } from '../../engine/retouch/AiHost';
import { estimateDepth } from '../../engine/retouch/DepthEstimator';
import { NativeAi } from '../NativeAi';
import { RowMemory } from '../RowMemory';

vi.mock('@tauri-apps/api/core', async (original) => ({
  ...(await original<object>()),
  invoke: vi.fn(),
  Channel: class {
    constructor(readonly onmessage: (message: unknown) => void) {}
  },
}));

let blocks: Map<number, ArrayBuffer>;
let released: number;
const shared = {
  take: async ({ id }: SharedRef) => blocks.get(id)!,
  release: () => void released++,
} as unknown as SharedBuffers;
/** What the app gives back, as shared memory. */
function answer(data: ArrayBufferView<ArrayBuffer>): SharedRef {
  const id = 1000 + blocks.size;
  blocks.set(id, data.buffer);
  return { id, length: data.byteLength };
}
const sent = ({ id, length }: SharedRef) => blocks.get(id)!.slice(0, length);

type Args = Record<string, unknown> & { rows: SharedRef; progress: { onmessage(p: unknown): void } };
let calls: [string, Args][];
let answers: Record<string, (args: Args) => unknown>;

beforeEach(() => {
  blocks = new Map();
  released = 0;
  calls = [];
  answers = { ai: () => ({ graphics: true }) };
  vi.mocked(invoke).mockImplementation(async (command, args) => {
    const name = command.replace('plugin:photos|', '');
    if (name === 'row_memory') return answer(new Uint8Array((args as { length: number }).length));
    calls.push([name, args as Args]);
    if (!answers[name]) throw { message: `no ${name}` };
    return answers[name](args as Args);
  });
  vi.spyOn(console, 'info').mockImplementation(() => {});
  vi.spyOn(console, 'warn').mockImplementation(() => {});
});
afterEach(() => {
  setAiHost(null);
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});
const start = () => {
  const ai = new NativeAi(shared, new RowMemory(shared));
  setAiHost(ai);
  return ai;
};

test('the app denoises, and tells how far it is', async () => {
  start();
  answers.ai_denoise = ({ rows, progress }) => {
    progress.onmessage({ done: 1, total: 1, provider: 'directml' });
    const pixels = new Uint16Array(sent(rows)).map((v) => v + 1);
    return { pixels: answer(pixels), provider: 'directml', tiles: 1, milliseconds: 5 };
  };
  const heard = vi.fn();
  const { pixels, provider, tiles } = await runAiDenoise(Uint16Array.of(1, 2, 3), 1, 1, heard).promise;
  expect([...pixels]).toEqual([2, 3, 4]);
  expect([provider, tiles]).toEqual(['directml', 1]);
  expect(heard).toHaveBeenCalledWith({ done: 1, total: 1, provider: 'directml' });
  expect(calls.at(-1)![1]).toMatchObject({ width: 1, height: 1, rows: { length: 6 } });
  expect(released).toBe(1);
});

test('a cancelled job stops in the app, says no more and is not done again by the page', async () => {
  start();
  let end = (_: unknown) => {};
  answers.ai_denoise = () => new Promise((_, no) => (end = no));
  answers.ai_cancel = () => null;
  const heard = vi.fn();
  const run = runAiDenoise(new Uint16Array(3), 1, 1, heard);
  await vi.waitFor(() => expect(calls.at(-1)![0]).toBe('ai_denoise'));
  const { job, progress } = calls.at(-1)![1];
  run.cancel();
  await expect(run.promise).rejects.toThrow('cancelled');
  expect(calls.at(-1)).toEqual(['ai_cancel', { job }]);
  progress.onmessage({ done: 1, total: 2, provider: 'directml' });
  expect(heard).not.toHaveBeenCalled();
  end({ message: 'cancelled' });
  expect(console.warn).not.toHaveBeenCalled();
});

test('a job cancelled at once never reaches the app', async () => {
  start();
  const run = runAiDenoise(new Uint16Array(3), 1, 1);
  run.cancel();
  await expect(run.promise).rejects.toThrow('cancelled');
  expect(calls.map(([name]) => name)).toEqual(['ai']);
});

test('depth goes to the network as floats and comes back as a map', async () => {
  vi.stubGlobal('ImageData', class { constructor(readonly data: Uint8ClampedArray) {} });
  start();
  answers.ai_depth = ({ rows, width, height }) => {
    const [w, h] = [Number(width), Number(height)];
    const input = new Float32Array(sent(rows));
    expect(input.length).toBe(3 * w * h);
    // Black, normalised by the network's mean and deviation of red.
    expect(input[0]).toBeCloseTo(-0.485 / 0.229);
    // Nearer (larger) to the right.
    const data = Float32Array.from({ length: w * h }, (_, i) => (i % w) / w);
    return { width: w, height: h, data: answer(data), provider: 'directml', milliseconds: 5 };
  };
  const map = await estimateDepth({ width: 4, height: 2, fullWidth: 4, fullHeight: 2, pixels: new Uint16Array(4 * 2 * 3) }, null);
  expect([map.width, map.height, map.subjectDetected]).toEqual([518, 266, false]);
  expect([map.data[0], map.data[517]]).toEqual([255, 0]);
});

test('AI denoise is offered with a graphics card', async () => {
  start();
  expect(await aiDenoiseFast()).toBe(true);
});

test('without ONNX Runtime the page runs the networks', async () => {
  delete answers.ai;
  const ai = start();
  expect(await ai.ready).toBeNull();
  await expect(runAiDenoise(new Uint16Array(3), 1, 1).promise).rejects.not.toThrow('no ai_denoise');
  expect(calls.map(([name]) => name)).toEqual(['ai']);
});
