import { beforeEach, expect, test, vi } from 'vitest';
import { followWork, type Work } from '../workProgress';

const batchOf = (done: number, total: number) => ({ done, total, current: 0, startedAt: 0 });

let listeners: Set<() => void>;
let picked: ReturnType<typeof batchOf> | null;
let auto: ReturnType<typeof batchOf> | null;
/** How much of the Packer's one file is packed; null: it doesn't run. */
let packing: number | null;
let isInFront: boolean;
const setProgress = vi.fn(async (_fraction: number | null) => {});
const notify = vi.fn(async (_title: string, _body: string) => {});
const change = (set: () => void) => {
  set();
  for (const l of listeners) l();
};

beforeEach(() => {
  vi.clearAllMocks();
  listeners = new Set();
  picked = auto = packing = null;
  isInFront = false;
  const subscribe = (l: () => void) => {
    listeners.add(l);
    return () => void listeners.delete(l);
  };
  followWork({ setProgress, notify }, {
    pro: { state: { message: 'Saved by Pro' } },
    auto: { subscribe, state: { message: 'Saved by Auto', get export() { return auto; } } },
    batch: { subscribe, get progress() { return picked; } },
    packer: {
      subscribe,
      getState: () => ({
        running: packing != null, runIds: [1], runGone: [], items: [{ id: 1, status: 'packing', progress: packing ?? 0, file: { size: 100 } }],
      }),
    },
  } as unknown as Work, () => isInFront);
});

test('an export that ends while the Packer goes on is told of at once, and only once', () => {
  change(() => (packing = 0.1));
  change(() => (auto = batchOf(1, 2)));
  // The Packer is just as far as the export was.
  change(() => ([auto, packing] = [null, 0.5]));
  expect(notify.mock.calls).toEqual([['RawBoy Auto: export finished', 'Saved by Auto']]);
  change(() => (packing = null));
  expect(notify).toHaveBeenCalledTimes(1);
  expect(setProgress.mock.calls).toEqual([[0.1], [0.5], [null]]);
});

test('Pro’s and Auto’s exports are told of each by itself', () => {
  change(() => ([picked, auto] = [batchOf(0, 3), batchOf(0, 4)]));
  change(() => (picked = null));
  change(() => (auto = null));
  expect(notify.mock.calls).toEqual([['RawBoy: export finished', 'Saved by Pro'], ['RawBoy Auto: export finished', 'Saved by Auto']]);
});

test('single photos, packing and what ends in front are not told of', () => {
  change(() => (auto = batchOf(0, 1)));
  change(() => (auto = null));
  change(() => (packing = 0.5));
  change(() => (packing = null));
  isInFront = true;
  change(() => (picked = batchOf(0, 3)));
  change(() => (picked = null));
  expect(notify).not.toHaveBeenCalled();
});
