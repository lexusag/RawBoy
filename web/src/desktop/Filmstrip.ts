import type { FileHost } from '@rawboy/viewer/host';
import type { ProStore } from '../ui/pro/ProStore';
import { groupPhotos } from '../ui/browser/PhotoGroups';
import { FilmstripSelection, type StripClick } from './FilmstripSelection';
import { PathFile } from '../platform/PathFile';

export interface StripPhoto {
  path: string;
  name: string;
  /** The JPEG of a RAW + JPEG pair. */
  companions: string[];
  /** Only a placeholder is here: reading it would download it. */
  onlineOnly: boolean;
}

interface StripState {
  photos: StripPhoto[];
  /** The photo open in Pro, or on its way there. */
  at: string | null;
  selection: FilmstripSelection;
}

type Pro = Pick<ProStore, 'file' | 'busy' | 'state' | 'open' | 'subscribe' | 'showMessage'>;

/** Thumbnails made at the same time. */
const WORKERS = 2;

/**
 * The photos in the folder of the photo open in Pro, for the strip under it and ← / → (the Mac's ProFilmstrip.swift): in
 * name order, a RAW + JPEG pair once. Only names are read; a photo itself is once its place in the strip is in view.
 */
export class Filmstrip {
  private _state: StripState = { photos: [], at: null, selection: new FilmstripSelection() };
  private readonly listeners = new Set<() => void>();
  private folder: string | null = null;
  private opening = false;
  private readonly thumbnails = new Map<string, string>();
  /** What is in view and has no thumbnail yet. */
  private wanted: string[] = [];
  /** Made already, or tried. */
  private readonly begun = new Set<string>();
  private workers = 0;

  constructor(private readonly pro: Pro, private readonly files: FileHost, private readonly makeThumbnail: (photo: File) => Promise<Blob>) {}

  get state() {
    return this._state;
  }

  subscribe = (l: () => void) => {
    this.listeners.add(l);
    return () => void this.listeners.delete(l);
  };

  private set(patch: Partial<StripState>) {
    this._state = { ...this._state, ...patch };
    this.changed();
  }

  private changed() {
    for (const l of this.listeners) l();
  }

  /** Follows the photo open in Pro, whichever way it was opened; returns what stops that. */
  follow(): () => void {
    let shown: File | null = null;
    const look = () => {
      const { file } = this.pro;
      if (!file || file === shown) return;
      shown = file;
      void this.show(file);
    };
    look();
    return this.pro.subscribe(look);
  }

  private async show(file: File) {
    const { paths } = this.files;
    const folder = file instanceof PathFile ? paths.parent(file.path) : null;
    const listed = file instanceof PathFile && this.photoOf(file.path);
    if (listed && !this.opening) this.set({ at: listed.path });
    if (listed) return;
    if (folder == null || this.folder == null || !paths.same(folder, this.folder)) this.clear();
    this.folder = folder;
    await this.reload();
    const { file: open } = this.pro;
    if (!this.opening && open instanceof PathFile) this.set({ at: this.photoOf(open.path)?.path ?? null });
  }

  /** The photo in the strip that the file at [path] belongs to. */
  private photoOf(path: string) {
    const { paths } = this.files;
    const [folder, name] = [paths.parent(path), paths.name(path)];
    if (folder == null || this.folder == null || !paths.same(folder, this.folder)) return undefined;
    return this._state.photos.find((p) => paths.same(p.path, path) || p.companions.includes(name));
  }

  private clear() {
    for (const url of this.thumbnails.values()) URL.revokeObjectURL(url);
    this.thumbnails.clear();
    this.begun.clear();
    this.wanted = [];
    this.set({ photos: [], at: null, selection: new FilmstripSelection() });
  }

  /** Lists the folder again: photos may have come or gone while another window was in front. */
  async reload() {
    const { folder } = this;
    if (folder == null) return;
    const entries = await this.files.listFolder(folder).catch(() => null);
    if (!entries || folder !== this.folder) return; // a drive that is away for a moment keeps its strip
    const there = new Map(entries.filter((e) => e.kind === 'file' && !e.hidden).map((e) => [e.name, e]));
    const photos = groupPhotos([...there.keys()]).map(({ main, companions }) =>
      ({ path: this.files.paths.join(folder, main), name: main, companions, onlineOnly: there.get(main)!.onlineOnly }));
    if (JSON.stringify(photos) !== JSON.stringify(this._state.photos)) this.set({ photos, selection: this._state.selection.keep(photos.map((p) => p.path)) });
  }

  // ---- Picking photos for an export ----

  /** A click on the photo at [path]: opens it, or with Ctrl or Shift picks. */
  click(path: string, kind: StripClick) {
    const { photos, at, selection } = this._state;
    let next = selection.click(path, kind, photos.map((p) => p.path), at);
    // A run doesn't download what lies in it.
    if (kind === 'shift') next = next.keep(photos.filter((p) => !p.onlineOnly || p.path === path).map((p) => p.path));
    this.set({ selection: next });
    if (kind === 'plain') void this.open(path);
  }

  /** Picks every photo that is on this computer. */
  pickAll() {
    this.set({ selection: this._state.selection.all(this._state.photos.filter((p) => !p.onlineOnly).map((p) => p.path)) });
  }

  /** The photos an export takes, in order; none unless two or more are picked. */
  get batch(): string[] {
    return this._state.selection.batch(this._state.photos.map((p) => p.path));
  }

  // ---- Opening ----

  /** Opens the photo [delta] places on, past those that are only in the cloud. */
  step(delta: 1 | -1) {
    const { photos, at } = this._state;
    let i = photos.findIndex((p) => p.path === at);
    if (i < 0) return;
    do i += delta; while (photos[i]?.onlineOnly);
    if (photos[i]) void this.open(photos[i].path);
  }

  /** Opens the photo at [path]. While one is loading the strip moves on already, and only the last one asked for follows. */
  async open(path: string) {
    if (!this.opening && this.pro.busy) return this.pro.showMessage('RawBoy is busy; try again when it has finished');
    this.set({ at: path });
    if (this.opening) return;
    this.opening = true;
    try {
      let done = this.pro.file instanceof PathFile ? this.pro.file.path : null;
      while (this._state.at != null && this._state.at !== done) {
        done = this._state.at;
        await this.pro.open(await PathFile.open(this.files, done));
      }
    } catch (e) {
      this.pro.showMessage(`Couldn't open it: ${e instanceof Error ? e.message : String(e)}`);
    } finally {
      this.opening = false;
    }
  }

  // ---- Thumbnails ----

  thumbnail = (path: string) => this.thumbnails.get(path);

  /** The place of [path] came into view, or left it. */
  inView(path: string, visible: boolean) {
    this.wanted = this.wanted.filter((p) => p !== path);
    if (!visible || this.begun.has(path) || this._state.photos.find((p) => p.path === path)?.onlineOnly !== false) return;
    this.wanted.push(path);
    if (this.workers < WORKERS) void this.work();
  }

  private async work() {
    this.workers++;
    for (let path = this.wanted.shift(); path != null; path = this.wanted.shift()) {
      const { folder } = this;
      this.begun.add(path);
      try {
        const blob = await this.makeThumbnail(await PathFile.open(this.files, path));
        if (folder !== this.folder) continue;
        this.thumbnails.set(path, URL.createObjectURL(blob));
        this.changed();
      } catch {
        // stays without one; its name still shows
      }
    }
    this.workers--;
  }
}
