export type StripClick = 'plain' | 'ctrl' | 'shift';

/**
 * Which photos of the strip are picked for an export (port of the Mac's FilmstripSelection.swift, over paths), with
 * Explorer's clicks: a plain click opens the photo and clears the pick, Ctrl-click adds or removes one (starting from the
 * open photo), Shift-click picks the run from the last clicked photo (or the open one) to this one. Never changed: every
 * click makes another.
 */
export class FilmstripSelection {
  /** [anchor]: where a Shift-click's run starts, the last photo clicked. */
  constructor(private readonly picked: ReadonlySet<string> = new Set(), private readonly anchor: string | null = null) {}

  /** After a click on [path] among [files] while [current] is open. Only a plain click opens the photo. */
  click(path: string, kind: StripClick, files: readonly string[], current: string | null): FilmstripSelection {
    if (kind === 'plain') return new FilmstripSelection(new Set(), path);
    if (kind === 'ctrl') {
      const picked = new Set(this.picked);
      if (!picked.size && current != null && current !== path && files.includes(current)) picked.add(current);
      if (!picked.delete(path)) picked.add(path);
      return new FilmstripSelection(picked, path);
    }
    const to = files.indexOf(path);
    if (to < 0) return this;
    const from = [this.anchor, current].map((p) => (p == null ? -1 : files.indexOf(p))).find((i) => i >= 0);
    if (from == null) return new FilmstripSelection(new Set([path]), path);
    return new FilmstripSelection(new Set(files.slice(Math.min(from, to), Math.max(from, to) + 1)), this.anchor);
  }

  all(files: readonly string[]): FilmstripSelection {
    return new FilmstripSelection(new Set(files), this.anchor);
  }

  /** Only photos still in the folder (after it is listed again). */
  keep(files: readonly string[]): FilmstripSelection {
    const there = new Set(files);
    return new FilmstripSelection(new Set([...this.picked].filter((p) => there.has(p))), this.anchor != null && there.has(this.anchor) ? this.anchor : null);
  }

  /** The photos an export takes, in the strip's order: two or more picked, else none (one photo is the plain export). */
  batch(files: readonly string[]): string[] {
    return this.picked.size < 2 ? [] : files.filter((p) => this.picked.has(p));
  }

  has(path: string): boolean {
    return this.picked.has(path);
  }
}
