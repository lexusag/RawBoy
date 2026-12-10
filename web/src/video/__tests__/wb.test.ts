import { describe, expect, it } from 'vitest';
import { TINT_RANGE, WARMTH_RANGE, warmthMatrix } from '../wb';

const apply = (m: number[], v: number[]) => [0, 1, 2].map((r) => m[r * 3] * v[0] + m[r * 3 + 1] * v[1] + m[r * 3 + 2] * v[2]);

describe('warmthMatrix', () => {
  it('is the identity at 0 / 0', () => {
    expect(warmthMatrix(0, 0)).toEqual([1, 0, 0, 0, 1, 0, 0, 0, 1]);
  });
  it('warmer adds red and takes blue away from grey', () => {
    const [r, , b] = apply(warmthMatrix(20, 0), [1, 1, 1]);
    expect(r).toBeGreaterThan(1);
    expect(b).toBeLessThan(1);
  });
  it('cooler does the opposite', () => {
    const [r, , b] = apply(warmthMatrix(-20, 0), [1, 1, 1]);
    expect(r).toBeLessThan(1);
    expect(b).toBeGreaterThan(1);
  });
  it('+ tint is more magenta (green down against red and blue)', () => {
    const [r, g, b] = apply(warmthMatrix(0, 30), [1, 1, 1]);
    expect(g).toBeLessThan(Math.min(r, b));
  });
  it('clamps to the slider ranges', () => {
    expect(warmthMatrix(WARMTH_RANGE * 3, TINT_RANGE * 3)).toEqual(warmthMatrix(WARMTH_RANGE, TINT_RANGE));
  });
});
