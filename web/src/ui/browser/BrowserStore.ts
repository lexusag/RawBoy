import { PhotoSidecar, XmpSidecar } from '@rawboy/viewer/kit';
import { isRated, NO_RATING, readEdits, readXmp, writeEdits, writeXmp, type EditsSidecar, type Flag, type Rating } from '../../engine/browse/XmpSidecar';
import { findCaptureDate } from '../../engine/browse/CaptureDate';
import { fileDate, saveSort, savedSort, sortPhotos, type PhotoSort } from '../../engine/auto/PhotoOrder';
import { exists, platform, readText, writeText, type Folder, type Reopened } from '../../platform/platform';
import { zipFiles } from '../common/files';
import { groupPhotos, isPhotoName, stemOf, withSuffix, type PhotoGroup } from './PhotoGroups';
import { jxlViewImageOf, thumbnailOf, viewImageOf, type ViewImage } from './Previews';

/** The subfolder rejects are moved into: nothing is ever deleted, and Restore brings them back. */
export const BIN = '_bin';

export interface BrowsePhoto extends PhotoGroup {
  /** The main file's name (unique in the folder). */
  id: string;
  rating: Rating;
  /** When it was shot, else the file's date, as an EXIF date (CaptureDate); null until read, or if unknown. */
  date: string | null;
  /** Object URL of the grid thumbnail. */
  thumbnail: string | null;
  status: 'queued' | 'ready' | 'failed';
  error: string | null;
}

export type Filter = 'all' | 'picks' | 'unflagged' | 'rejects';

export interface BrowserState {
  /**
   * The open folder; [writable] when the browser lets RawBoy write to it (sidecars, bin). [path]: where it is, when that
   * means something to the user (the Windows app; a website never learns it).
   */
  folder: { name: string; writable: boolean; path?: string } | null;
  photos: BrowsePhoto[];
  filter: Filter;
  /** Shows only photos with at least this many stars (0 = any). */
  minStars: number;
  /** How the grid is ordered: by shoot date (the default) or file name (remembered in this browser). */
  sort: PhotoSort;
  /** The photo the keyboard acts on (highlighted in the grid, shown in the viewer). */
  current: string | null;
  viewing: boolean;
  /** Photos in the bin folder. */
  binCount: number;
  /** After a rating, the viewer goes on to the next photo (remembered in this browser). */
  autoAdvance: boolean;
  /**
   * RawBoy keeps the edits of photos opened from here in their XMP sidecars and reopens them from there (folders
   * only; remembered in this browser, off until turned on).
   */
  editsInSidecars: boolean;
  /**
   * RawBoy develops raws as shot in the viewer instead of showing the camera's embedded JPEG preview (remembered
   * in this browser, off until turned on).
   */
  realPreviews: boolean;
  /** The folder opened last time (the platform keeps it), for Reopen; null when there is none. */
  lastFolder: string | null;
  canUndo: boolean;
  busy: boolean;
  message: string | null;
}

const AUTO_ADVANCE_KEY = 'rawboy.browser.autoAdvance';
const SORT_KEY = 'rawboy.browser.sort';
const EDITS_IN_SIDECARS_KEY = 'rawboy.browser.editsInSidecars';
const REAL_PREVIEWS_KEY = 'rawboy.browser.realPreviews';
const LAST_FOLDER_KEY = 'rawboy.browser.lastFolder';

/**
 * Arc (Chromium) never shows its access prompt for a remembered folder, so the request waits forever, and opening that
 * folder again from the picker hung too. There RawBoy doesn't remember folders: Arc puts its colours in CSS variables.
 */
export function isArc(): boolean {
  try {
    return getComputedStyle(document.documentElement).getPropertyValue('--arc-palette-title').trim() !== '';
  } catch {
    return false;
  }
}

function savedLastFolder(): string | null {
  try {
    return localStorage.getItem(LAST_FOLDER_KEY);
  } catch {
    return null;
  }
}

function saveLastFolder(name: string | null) {
  try {
    if (name == null) localStorage.removeItem(LAST_FOLDER_KEY);
    else localStorage.setItem(LAST_FOLDER_KEY, name);
  } catch {
    // Not remembered: no Reopen button next visit.
  }
}
const THUMBNAIL = 400;
/** Thumbnails made at once: each decodes a full embedded JPEG. */
const THUMB_WORKERS = 3;

/** A rating change (one photo, or a selection rated at once) undoes in one step. */
type Undo = { kind: 'rating'; ratings: { id: string; rating: Rating }[] } | { kind: 'bin'; moves: { from: string; to: string }[] };

/**
 * [ratings] after [stars] is given to them all: a number every one of them already has clears the stars (as the same
 * number again does on one photo), and stars take a reject out of the rejects, as in Lightroom.
 */
export function withStars(ratings: Rating[], stars: number): Rating[] {
  const clear = ratings.every((r) => r.stars === stars);
  return ratings.map((r) => ({ stars: clear ? 0 : stars, flag: r.flag === 'reject' ? null : r.flag }));
}

/** [ratings] after [flag] is toggled on them all: set on each, or cleared when every one already has it. */
export function withFlag(ratings: Rating[], flag: Exclude<Flag, null>): Rating[] {
  const clear = ratings.every((r) => r.flag === flag);
  return ratings.map((r) => ({ ...r, flag: clear ? null : flag }));
}

/** True when [photo] passes the grid's filter. */
export function visible(photo: BrowsePhoto, filter: Filter, minStars: number): boolean {
  const f = photo.rating.flag;
  const flagOk = filter === 'all' || (filter === 'picks' && f === 'pick') || (filter === 'rejects' && f === 'reject') || (filter === 'unflagged' && f == null);
  return flagOk && photo.rating.stars >= minStars;
}

/**
 * Which photos Send to Auto takes: the picks, those with [stars] stars ([exact]) or at least that many (rejects left
 * out, though they keep their stars), or what the grid shows now.
 */
export type SendCriteria = { kind: 'picks' } | { kind: 'stars'; stars: number; exact: boolean } | { kind: 'shown' };

/** The photos [criteria] takes, in grid order. */
export function photosToSend(photos: BrowsePhoto[], criteria: SendCriteria, filter: Filter, minStars: number): BrowsePhoto[] {
  switch (criteria.kind) {
    case 'picks':
      return photos.filter((p) => p.rating.flag === 'pick');
    case 'stars':
      return photos.filter((p) => p.rating.flag !== 'reject'
        && (criteria.exact ? p.rating.stars === criteria.stars : p.rating.stars >= criteria.stars));
    case 'shown':
      return photos.filter((p) => visible(p, filter, minStars));
  }
}

function savedEditsInSidecars(): boolean {
  try {
    return localStorage.getItem(EDITS_IN_SIDECARS_KEY) === '1';
  } catch {
    return false;
  }
}

function savedAutoAdvance(): boolean {
  try {
    return localStorage.getItem(AUTO_ADVANCE_KEY) !== '0';
  } catch {
    return true;
  }
}

function savedRealPreviews(): boolean {
  try {
    return localStorage.getItem(REAL_PREVIEWS_KEY) === '1';
  } catch {
    return false;
  }
}

const pathIn = (folder: Folder, name: string) => platform().files.paths.join(folder.path, name);
const binOf = (folder: Folder): Folder => ({ path: pathIn(folder, BIN), name: BIN });

/**
 * RawBoy Browser: a folder of photos to cull. Thumbnails come from the raws' embedded previews; ratings, picks and
 * rejects are written to XMP sidecars as they change; rejects move into [BIN] on request.
 * Without folder access (Safari, Firefox) photos are picked as files: rating works, sidecars are downloaded instead.
 */
export class BrowserStore {
  private _state: BrowserState = {
    folder: null, photos: [], filter: 'all', minStars: 0, sort: savedSort(SORT_KEY), current: null, viewing: false, binCount: 0,
    autoAdvance: savedAutoAdvance(), editsInSidecars: savedEditsInSidecars(), realPreviews: savedRealPreviews(), lastFolder: null, canUndo: false, busy: false, message: null,
  };
  private readonly listeners = new Set<() => void>();
  private dir: Folder | null = null;
  /** Picked files by name (no folder access). */
  private files = new Map<string, File>();
  private readonly embeddedViews = new Map<string, Promise<ViewImage>>();
  private readonly realViews = new Map<string, Promise<ViewImage>>();
  private readonly undoStack: Undo[] = [];
  private readonly writeTimers = new Map<string, number>();
  private writes: Promise<unknown> = Promise.resolve();
  /** Bumped on every open, so work for an earlier folder is dropped. */
  private generation = 0;
  private thumbQueue: string[] = [];
  private thumbWorkers = 0;
  /**
   * Called after a folder opens with Edits in sidecars on, with its photos that have RawBoy Auto settings in their
   * sidecars (the page sends them back to Auto).
   */
  onAutoEdited: ((photos: { file: File; sidecar: EditsSidecar }[]) => void) | null = null;

  constructor() {
    // Only the name: the folder itself is looked up on Reopen, not on every visit.
    this._state.lastFolder = savedLastFolder();
  }

  get state() {
    return this._state;
  }

  subscribe = (l: () => void) => {
    this.listeners.add(l);
    return () => this.listeners.delete(l);
  };

  private update(patch: Partial<BrowserState>) {
    this._state = { ...this._state, ...patch };
    for (const l of this.listeners) l();
  }

  private photo(id: string | null) {
    return id == null ? undefined : this._state.photos.find((p) => p.id === id);
  }

  private updatePhoto(id: string, change: (p: BrowsePhoto) => BrowsePhoto) {
    this.update({ photos: this._state.photos.map((p) => (p.id === id ? change(p) : p)) });
  }

  consumeMessage() {
    this.update({ message: null });
  }

  showMessage(message: string) {
    this.update({ message });
  }

  // ---- Opening ----

  /** Opens a folder RawBoy can write to. */
  async openFolder(dir: Folder) {
    await this.flushWrites();
    this.reset();
    this.dir = dir;
    this.update({ folder: { name: dir.name, writable: true, ...(platform().files.can.reveal && { path: dir.path }) }, busy: true });
    this.remember(isArc() ? null : dir);
    try {
      await this.scan();
    } catch (e) {
      this.update({ message: `Couldn't read ${dir.name}: ${e instanceof Error ? e.message : String(e)}` });
    } finally {
      this.update({ busy: false });
    }
    if (this.dir === dir && this._state.editsInSidecars) await this.sendAutoEdited();
  }

  /**
   * Opens the folder opened last time after checking it can still be used (call from a click): read-write access is
   * asked for again when the browser no longer grants it, and a folder that was moved, renamed or deleted is forgotten.
   * Anything but 'opened' leaves the current state as it was; [reopenFolder] then falls back to picking the folder.
   */
  async reopenLastFolder(): Promise<Reopened> {
    const reopened = await platform().reopen('browseFolder', { write: true, ask: true });
    if (reopened.result === 'opened') await this.openFolder(reopened.folder);
    else if (reopened.result !== 'denied') this.remember(null);
    return reopened;
  }

  /** Remembers [dir] for Reopen, or forgets the remembered folder (null). */
  private remember(dir: Folder | null) {
    void platform().remember('browseFolder', dir);
    saveLastFolder(dir?.name ?? null);
    this.update({ lastFolder: dir?.name ?? null });
  }

  /**
   * Shows the photo [id] in Explorer, selected in its folder; without one, the folder open on its first photo (an empty
   * folder selected where it is). Only where the folder has a path.
   */
  async reveal(id: string | null) {
    if (!this.dir || !this._state.folder?.path) return;
    const name = id ?? this.shown()[0]?.id ?? this._state.photos[0]?.id;
    try {
      await platform().files.reveal(name ? pathIn(this.dir, name) : this.dir.path);
    } catch (e) {
      this.showMessage(`Couldn't show ${name ?? this.dir.name} in Explorer: ${e instanceof Error ? e.message : String(e)}`);
    }
  }

  /** Hands the photos whose sidecars hold RawBoy Auto settings to [onAutoEdited]. */
  private async sendAutoEdited() {
    const found: { file: File; sidecar: EditsSidecar }[] = [];
    for (const p of this._state.photos) {
      const sidecar = this.editsSidecar(p.id);
      try {
        if (sidecar && p.sidecars.includes(sidecar.name) && (await sidecar.read('Auto')) != null) found.push({ file: await this.fileOf(p.id), sidecar });
      } catch {
        // unreadable: left out
      }
    }
    if (found.length) this.onAutoEdited?.(found);
  }

  /** Adds picked or dropped files (no folder access): photos and any .xmp sidecars among them. */
  async addFiles(files: File[]) {
    if (this.dir) {
      await this.flushWrites();
      this.reset();
    }
    for (const f of files) this.files.set(f.name, f);
    const groups = groupPhotos([...this.files.keys()]);
    const known = new Map(this._state.photos.map((p) => [p.id, p]));
    const photos: BrowsePhoto[] = [];
    for (const g of groups) {
      const old = known.get(g.main);
      photos.push(old ? { ...old, ...g } : await this.newPhoto(g));
    }
    this.update({ folder: { name: 'Picked photos', writable: false }, photos: this.sorted(photos) });
    this.queueThumbnails(this._state.photos.filter((p) => !known.has(p.id)).map((p) => p.id));
    void this.readDates(this.generation);
  }

  private reset() {
    this.generation++;
    for (const p of this._state.photos) if (p.thumbnail) URL.revokeObjectURL(p.thumbnail);
    this.dir = null;
    this.files = new Map();
    this.embeddedViews.clear();
    this.realViews.clear();
    this.undoStack.length = 0;
    this.thumbQueue = [];
    this.update({ folder: null, photos: [], current: null, viewing: false, binCount: 0, canUndo: false });
  }

  /** (Re)reads the folder: photos, sidecar ratings and the bin's size; thumbnails already made are kept. */
  private async scan() {
    const dir = this.dir!;
    const generation = this.generation;
    const { files } = platform();
    const entries = await files.listFolder(dir.path);
    const names = entries.filter((e) => e.kind === 'file').map((e) => e.name);
    let binCount = 0;
    if (entries.some((e) => e.kind === 'folder' && e.name === BIN)) {
      binCount = (await files.listFolder(pathIn(dir, BIN))).filter((e) => e.kind === 'file' && isPhotoName(e.name)).length;
    }
    const known = new Map(this._state.photos.map((p) => [p.id, p]));
    const photos: BrowsePhoto[] = [];
    for (const g of groupPhotos(names)) {
      const old = known.get(g.main);
      photos.push(old ? { ...old, ...g, rating: await this.readRating(g) } : await this.newPhoto(g));
      if (generation !== this.generation) return;
    }
    for (const [id, p] of known) if (p.thumbnail && !photos.some((q) => q.id === id)) URL.revokeObjectURL(p.thumbnail);
    const current = photos.some((p) => p.id === this._state.current) ? this._state.current : null;
    this.update({ photos: this.sorted(photos), binCount, current, viewing: this._state.viewing && current != null });
    this.queueThumbnails(this._state.photos.filter((p) => !p.thumbnail).map((p) => p.id));
    void this.readDates(generation);
  }

  private async newPhoto(g: PhotoGroup): Promise<BrowsePhoto> {
    return { ...g, id: g.main, rating: await this.readRating(g), date: null, thumbnail: null, status: 'queued', error: null };
  }

  private sorted(photos: BrowsePhoto[]): BrowsePhoto[] {
    return sortPhotos(photos, this._state.sort, (p) => p.main);
  }

  /**
   * Reads the dates of the photos that have none yet (capture date, else the file's) after the grid shows them in name
   * order, then reorders the grid once: a folder opens as fast as before and moves at most once.
   */
  private async readDates(generation: number) {
    const dates = new Map<string, string>();
    for (const p of this._state.photos) {
      if (p.date != null) continue;
      try {
        const file = await this.fileOf(p.id);
        const date = (await findCaptureDate(file)) ?? fileDate(file.lastModified);
        if (date) dates.set(p.id, date);
      } catch {
        // unreadable: stays undated, after the dated photos
      }
      if (generation !== this.generation) return;
    }
    if (!dates.size) return;
    this.update({ photos: this.sorted(this._state.photos.map((p) => (dates.has(p.id) ? { ...p, date: dates.get(p.id)! } : p))) });
  }

  /** Orders the grid by [sort] from now on (remembered in this browser). */
  setSort(sort: PhotoSort) {
    saveSort(SORT_KEY, sort);
    this._state = { ...this._state, sort };
    this.update({ photos: this.sorted(this._state.photos) });
  }

  /** The rating in the photo's first sidecar that has one. */
  private async readRating(g: PhotoGroup): Promise<Rating> {
    for (const name of g.sidecars) {
      try {
        const text = await (await this.fileOf(name)).text();
        if (/xmp:Rating|rawboy:Pick/.test(text)) return readXmp(text);
      } catch {
        // unreadable sidecar: ignored
      }
    }
    return NO_RATING;
  }

  private async fileOf(name: string): Promise<File> {
    if (this.dir) return platform().file(pathIn(this.dir, name));
    const f = this.files.get(name);
    if (!f) throw new Error(`${name} is gone`);
    return f;
  }

  /** The main file of photo [id], e.g. for opening it in RawBoy or Auto. */
  file(id: string): Promise<File> {
    return this.fileOf(id);
  }

  /**
   * The sidecar RawBoy keeps photo [id]'s edits in: its NAME.xmp, else darktable's NAME.EXT.xmp, else a new NAME.xmp.
   * null without folder access or with editsInSidecars off.
   */
  editsSidecar(id: string): EditsSidecar | null {
    const dir = this.dir;
    const p = this.photo(id);
    if (!dir || !p || !this._state.editsInSidecars) return null;
    return this.sidecarOf(dir, p.main, PhotoSidecar.nameFor(p.main, p.sidecars));
  }

  /** Where RawBoy keeps the edits of the photo at [path], whichever way it was opened (the Windows app). */
  async sidecarBeside(path: string): Promise<EditsSidecar> {
    return (await this.sidecarsBeside([path]))[0];
  }

  /** [sidecarBeside] for several photos, each folder listed once. */
  async sidecarsBeside(paths: string[]): Promise<EditsSidecar[]> {
    const { files } = platform();
    const listed = new Map<string, Promise<string[]>>();
    const namesIn = async (folder: string) => (await files.listFolder(folder)).filter((e) => e.kind === 'file').map((e) => e.name);
    return Promise.all(paths.map(async (path) => {
      const folder = files.paths.parent(path)!;
      if (!listed.has(folder)) listed.set(folder, namesIn(folder));
      const photo = files.paths.name(path);
      return this.sidecarOf({ path: folder, name: files.paths.name(folder) }, photo, PhotoSidecar.nameFor(photo, await listed.get(folder)!));
    }));
  }

  private sidecarOf(folder: Folder, photo: string, name: string): EditsSidecar {
    const { files } = platform();
    const path = pathIn(folder, name);
    const read = async () => {
      await this.writes;
      return readText(files, path);
    };
    return {
      name,
      path,
      read: async (field) => {
        const text = await read();
        return text == null ? null : readEdits(text, field);
      },
      readOrientation: async () => {
        const text = await read();
        return text == null ? null : XmpSidecar.readOrientation(text);
      },
      // Queued with the rating writes, each reading the file afresh, so neither undoes the other.
      write: (edits, field) => {
        const done = this.writes.then(async () => {
          const text = await readText(files, path);
          if (text == null && edits == null) return;
          // Moved to the bin meanwhile, say: its sidecar went with it.
          if (text == null && !(await exists(files, pathIn(folder, photo)))) throw new Error(`${photo} is no longer there`);
          const out = writeEdits(text, edits, field);
          if (out !== text) await writeText(files, path, out);
          if (!this.dir || !files.paths.same(this.dir.path, folder.path)) return;
          const shown = this._state.photos.find((p) => p.main === photo || p.companions.includes(photo));
          if (shown) this.updatePhoto(shown.id, (q) => (q.sidecars.includes(name) ? q : { ...q, sidecars: [...q.sidecars, name].sort() }));
        });
        this.writes = done.catch(() => undefined);
        return done;
      },
    };
  }

  // ---- Thumbnails and the viewer's image ----

  /** What the viewer shows for [id]; kept, so going back and forth is instant. */
  viewImage(id: string, forceReal = this._state.realPreviews): Promise<ViewImage> {
    const cache = forceReal ? this.realViews : this.embeddedViews;
    let v = cache.get(id);
    if (!v) {
      v = this.fileOf(id).then((file) => viewImageOf(file, forceReal));
      v.catch(() => cache.delete(id));
      cache.set(id, v);
    }
    return v;
  }

  /**
   * What [id]'s thumbnail is made from: the viewer's image, except that a DNG with JPEG XL previews decodes its
   * small one (a full-size JXL preview takes ~10× as long), not kept.
   */
  private async thumbnailSource(id: string): Promise<ViewImage> {
    const cached = this.realViews.get(id) ?? this.embeddedViews.get(id);
    if (cached) return cached;
    return (await jxlViewImageOf(await this.fileOf(id), THUMBNAIL)) ?? this.viewImage(id, false);
  }

  /** Makes [ids]' thumbnails next (the viewer's neighbours, photos scrolled into view). */
  prioritize(ids: string[]) {
    const wanted = ids.filter((id) => this.thumbQueue.includes(id));
    if (!wanted.length) return;
    this.thumbQueue = [...wanted, ...this.thumbQueue.filter((id) => !wanted.includes(id))];
  }

  private queueThumbnails(ids: string[]) {
    this.thumbQueue.push(...ids);
    while (this.thumbWorkers < THUMB_WORKERS && this.thumbQueue.length) {
      this.thumbWorkers++;
      void this.thumbWorker(this.generation).finally(() => this.thumbWorkers--);
    }
  }

  private async thumbWorker(generation: number) {
    while (this.thumbQueue.length && generation === this.generation) {
      const id = this.thumbQueue.shift()!;
      try {
        const blob = await thumbnailOf(await this.thumbnailSource(id), THUMBNAIL);
        if (generation !== this.generation) return;
        const url = URL.createObjectURL(blob);
        this.updatePhoto(id, (p) => ({ ...p, thumbnail: url, status: 'ready', error: null }));
      } catch (e) {
        if (generation !== this.generation) return;
        const error = e instanceof Error ? e.message : String(e);
        this.updatePhoto(id, (p) => ({ ...p, status: 'failed', error: /HEIC/i.test(id) ? 'HEIC needs Safari' : error }));
      }
    }
  }

  // ---- Rating ----

  // Each takes one photo or several (the grid's selection); several are rated together and undo in one step.

  setStars(ids: string | string[], stars: number) {
    const photos = this.photosOf(ids);
    this.rate(photos, withStars(photos.map((p) => p.rating), stars));
  }

  /** Sets [flag], or clears it when the photos already have it. */
  toggleFlag(ids: string | string[], flag: Exclude<Flag, null>) {
    const photos = this.photosOf(ids);
    this.rate(photos, withFlag(photos.map((p) => p.rating), flag));
  }

  clearFlag(ids: string | string[]) {
    const photos = this.photosOf(ids);
    this.rate(photos, photos.map((p) => ({ ...p.rating, flag: null })));
  }

  private photosOf(ids: string | string[]): BrowsePhoto[] {
    const wanted = new Set(typeof ids === 'string' ? [ids] : ids);
    return this._state.photos.filter((p) => wanted.has(p.id));
  }

  private rate(photos: BrowsePhoto[], ratings: Rating[], undoable = true) {
    const changed = photos
      .map((p, i) => ({ p, rating: ratings[i] }))
      .filter(({ p, rating }) => p.rating.stars !== rating.stars || p.rating.flag !== rating.flag);
    if (!changed.length) return;
    if (undoable) this.pushUndo({ kind: 'rating', ratings: changed.map(({ p }) => ({ id: p.id, rating: p.rating })) });
    const next = new Map(changed.map(({ p, rating }) => [p.id, rating]));
    this.update({ photos: this._state.photos.map((q) => (next.has(q.id) ? { ...q, rating: next.get(q.id)! } : q)) });
    for (const id of next.keys()) this.scheduleWrite(id);
  }

  private pushUndo(u: Undo) {
    this.undoStack.push(u);
    if (this.undoStack.length > 200) this.undoStack.shift();
    this.update({ canUndo: true });
  }

  /** Undoes the last rating change or move to the bin. */
  async undo() {
    const u = this.undoStack.pop();
    this.update({ canUndo: this.undoStack.length > 0 });
    if (!u) return;
    if (u.kind === 'rating') {
      const ratings = new Map(u.ratings.map((r) => [r.id, r.rating]));
      const photos = this._state.photos.filter((p) => ratings.has(p.id));
      this.rate(photos, photos.map((p) => ratings.get(p.id)!), false);
      if (u.ratings.length === 1) this.update({ current: u.ratings[0].id });
      return;
    }
    await this.moveBack(u.moves);
  }

  private scheduleWrite(id: string) {
    if (!this.dir) return;
    clearTimeout(this.writeTimers.get(id));
    this.writeTimers.set(id, window.setTimeout(() => this.write(id), 400));
  }

  private write(id: string) {
    this.writeTimers.delete(id);
    const dir = this.dir;
    if (!dir) return;
    const { files } = platform();
    this.writes = this.writes.then(async () => {
      const p = this.photo(id);
      if (!p || this.dir !== dir) return;
      try {
        const names = p.sidecars.length ? p.sidecars : [`${p.stem}.xmp`];
        for (const name of names) {
          const path = pathIn(dir, name);
          const text = await readText(files, path);
          if (text == null && !isRated(p.rating)) continue;
          await writeText(files, path, writeXmp(text, p.rating));
        }
        if (!p.sidecars.length && isRated(p.rating)) this.updatePhoto(id, (q) => ({ ...q, sidecars: names }));
      } catch (e) {
        this.update({ message: `Couldn't save the rating of ${p.main}: ${e instanceof Error ? e.message : String(e)}` });
      }
    });
  }

  /** Writes every pending sidecar now. */
  async flushWrites() {
    for (const [id, t] of this.writeTimers) {
      clearTimeout(t);
      this.write(id);
    }
    await this.writes;
  }

  /** The ratings as sidecars in one ZIP (no folder access): copy them next to the raws for other apps to read. */
  async downloadSidecars(): Promise<Blob | null> {
    const rated = this._state.photos.filter((p) => isRated(p.rating));
    if (!rated.length) return null;
    const files: { name: string; blob: Blob }[] = [];
    for (const p of rated) {
      const existing = p.sidecars[0];
      const text = existing ? await (await this.fileOf(existing)).text() : null;
      files.push({ name: existing ?? `${p.stem}.xmp`, blob: new Blob([writeXmp(text, p.rating)], { type: 'application/rdf+xml' }) });
    }
    return zipFiles(files);
  }

  // ---- Bin ----

  /** Moves every reject (its raw, companions and sidecars) into the bin folder; undoable. */
  async moveRejectsToBin() {
    const dir = this.dir;
    if (!dir || this._state.busy) return;
    this.update({ busy: true });
    // After the pending writes: a reject's sidecar may only just have been created.
    await this.flushWrites();
    const rejects = this._state.photos.filter((p) => p.rating.flag === 'reject');
    const moves: { from: string; to: string }[] = [];
    let failed = 0;
    const { files } = platform();
    const bin = binOf(dir);
    try {
      await files.mkdir(bin.path);
      for (const p of rejects) {
        const names = [p.main, ...p.companions, ...p.sidecars];
        // One suffix for the whole photo, so its sidecars keep matching it in the bin.
        let suffix = '';
        for (let k = 1; (await Promise.all(names.map((n) => exists(files, pathIn(bin, withSuffix(n, p.stem, suffix)))))).some(Boolean); k++) suffix = `-${k}`;
        try {
          for (const name of names) {
            const to = withSuffix(name, p.stem, suffix);
            await files.move(pathIn(dir, name), pathIn(bin, to));
            moves.push({ from: name, to });
          }
        } catch {
          failed++;
        }
      }
    } catch (e) {
      this.update({ message: `Couldn't create the ${BIN} folder: ${e instanceof Error ? e.message : String(e)}` });
    }
    if (moves.length) this.pushUndo({ kind: 'bin', moves });
    const moved = rejects.length - failed;
    await this.scan();
    this.update({
      busy: false,
      message: failed ? `Moved ${moved} to ${BIN}; ${failed} couldn't be moved` : `Moved ${moved} reject${moved === 1 ? '' : 's'} to ${BIN}`,
    });
  }

  /** Moves everything in the bin back into the folder. */
  async restoreBin() {
    const dir = this.dir;
    if (!dir || this._state.busy) return;
    let names: string[];
    try {
      names = (await platform().files.listFolder(pathIn(dir, BIN))).filter((e) => e.kind === 'file').map((e) => e.name);
    } catch {
      return;
    }
    const moves = names.map((name) => ({ from: name, to: name }));
    await this.moveBack(moves);
  }

  /** Moves bin files [moves].to back to [moves].from (another name if that is taken now), then rereads the folder. */
  private async moveBack(moves: { from: string; to: string }[]) {
    const dir = this.dir;
    if (!dir || !moves.length) return;
    this.update({ busy: true });
    let failed = 0;
    const { files } = platform();
    const bin = binOf(dir);
    for (const m of moves) {
      try {
        let target = m.from;
        for (let k = 1; await exists(files, pathIn(dir, target)); k++) target = withSuffix(m.from, stemOf(m.from), `-${k}`);
        await files.move(pathIn(bin, m.to), pathIn(dir, target));
      } catch {
        failed++;
      }
    }
    await this.scan();
    const back = moves.filter((m) => isPhotoName(m.from)).length;
    this.update({ busy: false, message: failed ? `${failed} file${failed === 1 ? '' : 's'} couldn't be moved back` : `${back} photo${back === 1 ? '' : 's'} back from ${BIN}` });
  }

  // ---- Navigation ----

  setFilter(filter: Filter) {
    this.update({ filter });
  }

  setMinStars(minStars: number) {
    this.update({ minStars });
  }

  setAutoAdvance(autoAdvance: boolean) {
    this.update({ autoAdvance });
    try {
      localStorage.setItem(AUTO_ADVANCE_KEY, autoAdvance ? '1' : '0');
    } catch {
      // not remembered
    }
  }

  setEditsInSidecars(editsInSidecars: boolean) {
    this.update({ editsInSidecars });
    try {
      localStorage.setItem(EDITS_IN_SIDECARS_KEY, editsInSidecars ? '1' : '0');
    } catch {
      // not remembered
    }
  }

  setRealPreviews(realPreviews: boolean) {
    this.update({ realPreviews });
    try {
      localStorage.setItem(REAL_PREVIEWS_KEY, realPreviews ? '1' : '0');
    } catch {
      // not remembered
    }
  }

  /** Photos passing the filter, in folder order. */
  shown(): BrowsePhoto[] {
    const { photos, filter, minStars } = this._state;
    return photos.filter((p) => visible(p, filter, minStars));
  }

  select(id: string | null) {
    this.update({ current: id });
  }

  open(id: string) {
    this.update({ current: id, viewing: true });
  }

  closeViewer() {
    this.update({ viewing: false });
  }

  /**
   * Moves [delta] photos through the filtered list. The current photo may have just left it (rated out of the
   * filter): then the step starts from its place in the folder.
   */
  step(delta: number) {
    const { photos, current, filter, minStars } = this._state;
    if (!photos.length) return;
    const shown = this.shown();
    if (!shown.length) return;
    const at = photos.findIndex((p) => p.id === current);
    if (at < 0) return this.select(shown[0].id);
    const dir = Math.sign(delta);
    let left = Math.abs(delta);
    let i = at;
    let last = visible(photos[at], filter, minStars) ? at : -1;
    while (left > 0) {
      i += dir;
      if (i < 0 || i >= photos.length) break;
      if (visible(photos[i], filter, minStars)) {
        last = i;
        left--;
      }
    }
    if (last >= 0) this.select(photos[last].id);
  }

  /** After a rating in the viewer: on to the next photo when auto-advance is on. */
  advance() {
    if (this._state.autoAdvance && this._state.viewing) this.step(1);
  }
}
