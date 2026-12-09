/** The part of a clip to export: seconds from the start of the clip; null = to the end. */
export interface ExportRange { start: number; end: number | null }

/** Smallest range worth exporting, in seconds. */
export const MIN_RANGE = 0.1;

/** Keeps a range inside [0, duration] with at least [MIN_RANGE] between its ends. A whole-clip range comes back untouched. */
export function clampRange(start: number, end: number, duration: number): { start: number; end: number } {
  const d = Math.max(0, duration);
  const min = Math.min(MIN_RANGE, d);
  const s = Math.min(Math.max(0, start), Math.max(0, d - min));
  const e = Math.min(d, Math.max(end, s + min));
  return { start: s, end: e };
}

/** True when [start, end] is the whole clip (so nothing needs trimming). */
export const isWhole = (start: number, end: number, duration: number) => start <= 0.001 && end >= duration - 0.001;

/**
 * The frames of a take that fall in [start, end) seconds: `[first, last)` indices. [timeOf] is the take's own clock
 * (dropped frames leave gaps). A range that holds no frame still returns the nearest one, so an export is never empty.
 */
export function frameRange(count: number, timeOf: (i: number) => number, start: number, end: number | null): [number, number] {
  if (count === 0) return [0, 0];
  let first = 0;
  while (first < count - 1 && timeOf(first) < start - 1e-9) first++;
  let last = first;
  while (last < count && (end === null || timeOf(last) < end - 1e-9)) last++;
  return [first, Math.max(first + 1, last)];
}

export const formatTime = (t: number) => {
  const s = Math.max(0, t);
  return `${Math.floor(s / 60)}:${(s % 60).toFixed(1).padStart(4, '0')}`;
};
