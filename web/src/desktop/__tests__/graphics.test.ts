import { expect, test, vi } from 'vitest';
import { isMemoryLow, noteLowMemory } from '../../engine/util/lowMemory';
import { stoppedMessage } from '../graphics';

test('says why the graphics stopped, and to restart only when they stay away', () => {
  expect(stoppedMessage({ reason: 5, exitCode: -536870904 }, true)).toBe('Windows stopped the graphics and started them again (out of memory, code -536870904)');
  expect(stoppedMessage({ reason: 0, exitCode: 34 }, false)).toBe('Windows stopped the graphics (no reason given, code 34). Restart RawBoy to see photos again');
});

test('low memory lasts a minute after the last word about it', () => {
  vi.useFakeTimers();
  try {
    expect(isMemoryLow()).toBe(false);
    noteLowMemory();
    vi.advanceTimersByTime(59_000);
    expect(isMemoryLow()).toBe(true);
    noteLowMemory();
    vi.advanceTimersByTime(59_000);
    expect(isMemoryLow()).toBe(true);
    vi.advanceTimersByTime(2_000);
    expect(isMemoryLow()).toBe(false);
  } finally {
    vi.useRealTimers();
  }
});
