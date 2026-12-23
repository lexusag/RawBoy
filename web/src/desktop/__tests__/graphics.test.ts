import { expect, test } from 'vitest';
import { stoppedMessage } from '../graphics';

test('says why the graphics stopped, and to restart only when they stay away', () => {
  expect(stoppedMessage({ reason: 5, exitCode: -536870904 }, true)).toBe('Windows stopped the graphics and started them again (out of memory, code -536870904)');
  expect(stoppedMessage({ reason: 0, exitCode: 34 }, false)).toBe('Windows stopped the graphics (no reason given, code 34). Restart RawBoy to see photos again');
});
