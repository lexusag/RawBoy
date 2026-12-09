import { describe, expect, it } from 'vitest';
import { clampRange, formatTime, frameRange, isWhole } from '../range';

describe('range', () => {
  it('keeps a range inside the clip with a minimum length', () => {
    expect(clampRange(-1, 50, 10)).toEqual({ start: 0, end: 10 });
    expect(clampRange(9.99, 9.99, 10)).toEqual({ start: 9.9, end: 10 });
    expect(clampRange(4, 3, 10)).toEqual({ start: 4, end: 4.1 });
  });
  it('knows a whole clip', () => {
    expect(isWhole(0, 10, 10)).toBe(true);
    expect(isWhole(0.5, 10, 10)).toBe(false);
  });
  it('picks the take frames in range, gaps included', () => {
    const t = [0, 0.1, 0.2, 0.5, 0.6, 0.7];
    const at = (i: number) => t[i];
    expect(frameRange(6, at, 0, null)).toEqual([0, 6]);
    expect(frameRange(6, at, 0.15, 0.6)).toEqual([2, 4]);
    expect(frameRange(6, at, 0.3, 0.4)).toEqual([3, 4]); // nothing inside: nearest frame after
    expect(frameRange(6, at, 9, null)).toEqual([5, 6]);
    expect(frameRange(0, at, 0, null)).toEqual([0, 0]);
  });
  it('formats times', () => {
    expect(formatTime(75.34)).toBe('1:15.3');
    expect(formatTime(5)).toBe('0:05.0');
  });
});
