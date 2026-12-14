import { describe, expect, it } from 'vitest';
import { SPLIT_MARGIN, clampSplit, splitFractionAt } from './SplitCompare';

describe('split compare maths', () => {
  it('keeps the divider off the edges so it can be grabbed again', () => {
    expect(clampSplit(-1)).toBe(SPLIT_MARGIN);
    expect(clampSplit(2)).toBe(1 - SPLIT_MARGIN);
    expect(clampSplit(0.4)).toBe(0.4);
  });

  it('turns a pointer position into a fraction of the box', () => {
    expect(splitFractionAt(300, 100, 400)).toBeCloseTo(0.5);
    expect(splitFractionAt(0, 100, 400)).toBe(SPLIT_MARGIN);
    expect(splitFractionAt(900, 100, 400)).toBe(1 - SPLIT_MARGIN);
    expect(splitFractionAt(50, 0, 0)).toBe(0.5);
  });
});
