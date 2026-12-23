/** The rows picked in the list, with Explorer's clicks and keys. Never changed: every click makes another. */
export interface RowSelection {
  readonly ids: ReadonlySet<number>;
  /** Where a Shift-click's run starts. */
  readonly anchor: number | null;
  /** The row the keys are at. */
  readonly at: number | null;
}

export const NO_ROWS: RowSelection = { ids: new Set(), anchor: null, at: null };

export type RowClick = 'plain' | 'toggle' | 'range';

/** After a click on row [id] among [rows], as shown. */
export function clickRow(before: RowSelection, id: number, kind: RowClick, rows: readonly number[]): RowSelection {
  if (kind === 'toggle') {
    const ids = new Set(before.ids);
    if (!ids.delete(id)) ids.add(id);
    return { ids, anchor: id, at: id };
  }
  const from = before.anchor == null ? -1 : rows.indexOf(before.anchor);
  if (kind === 'plain' || from < 0) return { ids: new Set([id]), anchor: id, at: id };
  const to = rows.indexOf(id);
  return { ids: new Set(rows.slice(Math.min(from, to), Math.max(from, to) + 1)), anchor: before.anchor, at: id };
}

/** After ↑ or ↓ ([by] rows); [extends_]: with Shift. */
export function moveRow(before: RowSelection, by: number, extends_: boolean, rows: readonly number[]): RowSelection {
  if (!rows.length) return NO_ROWS;
  const at = before.at == null ? -1 : rows.indexOf(before.at);
  const next = at < 0 ? (by > 0 ? 0 : rows.length - 1) : Math.min(rows.length - 1, Math.max(0, at + by));
  return clickRow(before, rows[next], extends_ ? 'range' : 'plain', rows);
}

/** Only rows that are still in the list. */
export function keepRows(before: RowSelection, rows: readonly number[]): RowSelection {
  const there = new Set(rows);
  if ([...before.ids].every((id) => there.has(id))) return before;
  const known = (id: number | null) => (id != null && there.has(id) ? id : null);
  return { ids: new Set([...before.ids].filter((id) => there.has(id))), anchor: known(before.anchor), at: known(before.at) };
}
