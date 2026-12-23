/**
 * The photo an arrow key goes to in a grid whose rows are told by the photos' [tops]: ← and → one on, ↑ and ↓ the same place
 * in the next row (or its last photo). From nowhere (-1) the first; at an edge it stays.
 */
export function gridStep(tops: readonly number[], from: number, key: 'ArrowLeft' | 'ArrowRight' | 'ArrowUp' | 'ArrowDown'): number {
  if (from < 0) return 0;
  if (key === 'ArrowLeft') return Math.max(0, from - 1);
  if (key === 'ArrowRight') return Math.min(tops.length - 1, from + 1);
  const starts = tops.flatMap((top, i) => (i === 0 || top !== tops[i - 1] ? [i] : []));
  const row = starts.findLastIndex((s) => s <= from);
  const next = row + (key === 'ArrowUp' ? -1 : 1);
  if (next < 0 || next >= starts.length) return from;
  return Math.min(starts[next] + from - starts[row], (starts[next + 1] ?? tops.length) - 1);
}
