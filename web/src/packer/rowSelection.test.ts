import { describe, expect, it } from 'vitest';
import { clickRow, keepRows, moveRow, NO_ROWS } from './rowSelection';

const rows = [1, 2, 3, 4, 5];
const picked = (s: { ids: ReadonlySet<number> }) => [...s.ids].sort();

describe('picking rows', () => {
  it('follows Explorer’s clicks', () => {
    const two = clickRow(NO_ROWS, 2, 'plain', rows);
    expect(picked(clickRow(two, 4, 'range', rows))).toEqual([2, 3, 4]);
    // The run starts where the last click without Shift was.
    expect(picked(clickRow(clickRow(two, 4, 'range', rows), 1, 'range', rows))).toEqual([1, 2]);
    const both = clickRow(two, 5, 'toggle', rows);
    expect(picked(both)).toEqual([2, 5]);
    expect(picked(clickRow(both, 2, 'toggle', rows))).toEqual([5]);
    expect(picked(clickRow(both, 3, 'plain', rows))).toEqual([3]);
    expect(picked(clickRow(NO_ROWS, 3, 'range', rows))).toEqual([3]);
  });

  it('moves with the arrows, and stops at the ends', () => {
    expect(picked(moveRow(NO_ROWS, 1, false, rows))).toEqual([1]);
    expect(picked(moveRow(NO_ROWS, -1, false, rows))).toEqual([5]);
    const at4 = clickRow(NO_ROWS, 4, 'plain', rows);
    expect(picked(moveRow(moveRow(at4, 1, true, rows), 1, true, rows))).toEqual([4, 5]);
    expect(moveRow(at4, 1, false, [])).toBe(NO_ROWS);
  });

  it('forgets rows that left the list', () => {
    const some = clickRow(clickRow(NO_ROWS, 2, 'plain', rows), 4, 'range', rows);
    expect(keepRows(some, rows)).toBe(some);
    expect(keepRows(some, [1, 3, 5])).toEqual({ ids: new Set([3]), anchor: null, at: null });
  });
});
