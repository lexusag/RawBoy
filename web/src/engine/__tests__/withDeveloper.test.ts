import { afterEach, beforeEach, expect, test, vi } from 'vitest';

const made = vi.hoisted(() => ({ count: 0, refused: 0 }));
vi.mock('../gl/OffscreenDeveloper', () => ({
  OffscreenDeveloper: class {
    readonly id = ++made.count;
    isLost = false;
    constructor() {
      if (made.refused > 0) {
        made.refused--;
        throw new Error('WebGL2 is not available in this browser');
      }
    }
  },
}));

type Developer = { id: number; isLost: boolean };
let gl: { withDeveloper: <T>(render: (d: Developer) => T) => T; withDeveloperWhenBack: <T>(render: (d: Developer) => T) => Promise<T> };

beforeEach(async () => {
  vi.resetModules();
  vi.useFakeTimers();
  Object.assign(made, { count: 0, refused: 0 });
  gl = (await import('../gl/ThumbnailRenderer')) as unknown as typeof gl;
});
afterEach(() => void vi.useRealTimers());

/** Loses the context of the developer numbered [lost], once it draws. */
const losing = (...lost: number[]) => (d: Developer) => {
  if (!lost.includes(d.id)) return d.id;
  d.isLost = true;
  throw new Error('Framebuffer incomplete: 0x8cdd');
};

test('a lost context is replaced and the picture drawn again', () => {
  expect(gl.withDeveloper((d) => d.id)).toBe(1);
  expect(gl.withDeveloper(losing(1))).toBe(2);
  expect(gl.withDeveloper((d) => d.id)).toBe(2);
});

test('other errors are not tried again', () => {
  const render = vi.fn(() => { throw new Error('no such LUT'); });
  expect(() => gl.withDeveloper(render)).toThrow('no such LUT');
  expect(render).toHaveBeenCalledTimes(1);
  expect(gl.withDeveloper((d) => d.id)).toBe(1);
});

test('it waits while there is no new context yet', async () => {
  gl.withDeveloper((d) => d.id);
  made.refused = 2;
  const drawn = gl.withDeveloperWhenBack(losing(1));
  await vi.advanceTimersByTimeAsync(1000);
  expect(await drawn).toBeGreaterThan(1);
});

test('and gives up after some seconds', async () => {
  gl.withDeveloper((d) => d.id);
  made.refused = 100;
  const drawn = expect(gl.withDeveloperWhenBack(losing(1))).rejects.toThrow('WebGL2 is not available');
  await vi.advanceTimersByTimeAsync(10_000);
  await drawn;
});
