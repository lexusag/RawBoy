import { fileDate, saveSort, savedSort, sortPhotos, type PhotoSort } from '../engine/auto/PhotoOrder';
import { findCaptureDate } from '../engine/browse/CaptureDate';
import { OnlineOnlyError, PackerWorker, type EngineInitResult, type Output, type PackerEngine } from './PackerEngine';
import type { PackInfo } from './protocol';
import { autoFilesAtOnce, outputName, packOptions, settingsSuffix, threadsPerFile, type PackRun, type PackSettings } from './settings';

export type ItemStatus = 'inspecting' | 'ready' | 'waiting' | 'packing' | 'done' | 'error';

export interface PackItem {
  id: number;
  file: File;
  folder?: string;
  /** When it was shot, else the file's date, as an EXIF date (CaptureDate); null if unknown. Orders the queue. */
  date: string | null;
  status: ItemStatus;
  info?: PackInfo;
  /** After packing: the DNG's size, name and what was written. */
  outSize?: number;
  outName?: string;
  result?: PackInfo;
  error?: string;
  /** How far packing is, 0 to 1, where the engine tells. */
  progress?: number;
  /** Where the DNG is, where that is known, and what didn't work beside the packing. */
  outPath?: string;
  notes?: string[];
  /** The names of the folders it came in, from the one that was added on. */
  under?: readonly string[];
  /** Only a placeholder of a cloud sync folder is here: nothing may read it. */
  onlineOnly?: boolean;
}

/** What packing says about a file. */
const UNPACKED = { error: undefined, progress: undefined, outSize: undefined, outName: undefined, outPath: undefined, notes: undefined, result: undefined } satisfies Partial<PackItem>;

/** Whether a run takes the file without being asked to pack it again. */
export const isPackable = (it: PackItem) => it.status === 'inspecting' || it.status === 'ready' || (it.status === 'error' && it.info != null);

export type PackItemInput = File | { file: File; folder?: string; under?: readonly string[]; onlineOnly?: boolean };

export function folderOf(file: File): string | undefined {
  if ('folder' in file && typeof (file as { folder?: unknown }).folder === 'string') {
    return (file as { folder: string }).folder;
  }
  if (file.webkitRelativePath) {
    const idx = file.webkitRelativePath.lastIndexOf('/');
    if (idx > 0) return file.webkitRelativePath.slice(0, idx);
  }
  return undefined;
}

/** The full relative path and file size used to identify duplicates in the queue. */
export function fileKey(file: File, folder?: string): string {
  const path = file.webkitRelativePath || (folder ? `${folder}/${file.name}` : file.name);
  return `${path}/${file.size}`;
}

export interface FolderGroup {
  folder: string | null;
  items: PackItem[];
}

/** Groups queue items by their folder, preserving the order folders first appeared, with items in each folder sorted by [sort]. */
export function groupByFolder(items: PackItem[], sort: PhotoSort = 'date'): FolderGroup[] {
  const groups: FolderGroup[] = [];
  const map = new Map<string | null, FolderGroup>();

  for (const item of items) {
    const key = item.folder ?? null;
    let g = map.get(key);
    if (!g) {
      g = { folder: key, items: [] };
      map.set(key, g);
      groups.push(g);
    }
    g.items.push(item);
  }
  for (const g of groups) {
    g.items = sortPhotos(g.items, sort, (it) => it.file.name);
  }
  return groups;
}

/**
 * Orders items by folder (by first appearance), and within each folder by [sort]: 'date' by shoot date
 * (oldest first; those without one after the rest, by file name), then file name; 'name' by file name.
 */
export function sortPackItems(items: readonly PackItem[], sort: PhotoSort = 'date'): PackItem[] {
  return groupByFolder(items as PackItem[], sort).flatMap((g) => g.items);
}

export interface FolderStatusSummary {
  text: string;
  kind: 'busy' | 'error' | 'done';
}

/** Summarises a folder's packing progress for display when the folder is collapsed. */
export function folderStatusSummary(items: PackItem[]): FolderStatusSummary | null {
  const total = items.length;
  if (total === 0) return null;

  const doneCount = items.filter((it) => it.status === 'done').length;
  const packingCount = items.filter((it) => it.status === 'packing').length;
  const errorCount = items.filter((it) => it.status === 'error').length;

  if (packingCount > 0) {
    const parts = [`${packingCount} packing…`];
    if (doneCount > 0) parts.push(`${doneCount} done`);
    if (errorCount > 0) parts.push(`${errorCount} failed`);
    return { text: parts.join(' · '), kind: 'busy' };
  }

  if (errorCount > 0) {
    const parts = [`${errorCount} failed`];
    if (doneCount > 0) parts.push(`${doneCount} done`);
    return { text: parts.join(' · '), kind: 'error' };
  }

  if (doneCount === total) {
    return { text: 'all done', kind: 'done' };
  }

  if (doneCount > 0) {
    return { text: `${doneCount} of ${total} done`, kind: 'done' };
  }

  return null;
}

export interface PackerState {
  items: PackItem[];
  running: boolean;
  /** The files in the current run, in order; empty when nothing runs. Drives the pinned progress bar. */
  runIds: number[];
  /** Stop was pressed: the run ends after the files being packed now. */
  stopping: boolean;
  /** The engine failed to load (e.g. a build without the DNG SDK). */
  engineError: string | null;
  /** How queue items are ordered: by shoot date (default) or file name. */
  sort: PhotoSort;
}

/** How far a run is. Files removed from the list drop out of it. */
export function runProgress({ items, runIds }: Pick<PackerState, 'items' | 'runIds'>) {
  const ids = new Set(runIds);
  const run = items.filter((it) => ids.has(it.id));
  const isFinished = (it: PackItem) => it.status === 'done' || it.status === 'error';
  const sum = (part: (it: PackItem) => number) => run.reduce((s, it) => s + it.file.size * part(it), 0);
  const total = sum(() => 1);
  // By size: a 60 MB file takes longer than a 20 MB one.
  const processed = sum((it) => (isFinished(it) ? 1 : it.status === 'packing' ? it.progress ?? 0 : 0));
  // A file whose engine doesn't tell counts half, so the bar moves from the start.
  const shown = sum((it) => (isFinished(it) ? 1 : it.status === 'packing' ? it.progress ?? 0.5 : 0));
  return {
    files: run.length,
    finished: run.filter(isFinished).length,
    failed: run.filter((it) => it.status === 'error').length,
    packing: run.filter((it) => it.status === 'packing').length,
    saved: run.reduce((s, it) => s + (it.status === 'done' ? it.file.size - (it.outSize ?? 0) : 0), 0),
    total,
    processed,
    fraction: total ? Math.min(1, shown / total) : 0,
  };
}

/** A run going on. */
interface Run {
  settings: PackSettings;
  output: Output;
  /** The workers without a file. */
  lanes: number[];
  atOnce: number;
  active: number;
  ended: () => void;
}

export const SORT_KEY = 'rawboy.packer.sort';

/** RawBoy Packer's file list and queue. Files are inspected when added and packed by up to filesAtOnce workers. */
export class PackerStore {
  private state: PackerState = {
    items: [],
    running: false,
    runIds: [],
    stopping: false,
    engineError: null,
    sort: savedSort(SORT_KEY),
  };
  private readonly listeners = new Set<() => void>();
  private nextId = 1;
  private workers: PackerEngine[] = [];
  private inspector: PackerEngine | null = null;
  private inspecting: Promise<void> = Promise.resolve();
  private cancelled = false;
  private run: Run | null = null;
  /** Of the files being packed. */
  private readonly stops = new Set<AbortController>();

  /** [asApp]: as the Mac's Packer; files added during a run join it, and packed ones aren't packed again unless asked. */
  constructor(private readonly newEngine: () => PackerEngine = () => new PackerWorker(), private readonly asApp = false) {}

  /** Whether files can join the run. */
  private get joins() {
    return this.asApp && this.run != null && !this.cancelled;
  }

  readonly subscribe = (l: () => void) => {
    this.listeners.add(l);
    return () => void this.listeners.delete(l);
  };
  readonly getState = () => this.state;

  get engineReady(): Promise<EngineInitResult> {
    this.inspector ??= this.worker(0);
    return this.inspector.ready;
  }

  private set(patch: Partial<PackerState>) {
    this.state = { ...this.state, ...patch };
    for (const l of this.listeners) l();
  }

  private update(id: number, patch: Partial<PackItem>) {
    this.set({ items: this.state.items.map((it) => (it.id === id ? { ...it, ...patch } : it)) });
  }

  private worker(i: number): PackerEngine {
    while (this.workers.length <= i) this.workers.push(this.newEngine());
    return this.workers[i];
  }

  /** Adds files (duplicates by full relative path and size skipped) and reads what each is, one after another. */
  add(files: PackItemInput[]) {
    const known = new Set(this.state.items.map((it) => fileKey(it.file, it.folder)));
    const added: PackItem[] = [];
    for (const raw of files) {
      const file = 'file' in raw ? raw.file : raw;
      if (file.name.startsWith('.')) continue;
      const folder = ('folder' in raw && raw.folder != null) ? raw.folder : folderOf(file);
      const key = fileKey(file, folder);
      if (known.has(key)) continue;
      known.add(key);
      added.push({
        id: this.nextId++,
        file,
        folder,
        date: fileDate(file.lastModified),
        status: 'inspecting',
        ...('file' in raw && {
          under: raw.under,
          ...(raw.onlineOnly && { onlineOnly: true, status: 'error', error: new OnlineOnlyError().message }),
        }),
      });
    }
    if (!added.length) return;
    this.set({ items: [...this.state.items, ...added] });
    const here = added.filter((it) => !it.onlineOnly);
    void this.readDates(here);
    if (this.joins) this.enqueue(here.map((it) => it.id));
    else for (const item of here) this.inspect(item.id);
  }

  /**
   * Gives [items] their capture dates (they start with their files' dates) and updates item dates once for all of them.
   */
  private async readDates(items: PackItem[]) {
    const dates = new Map<number, string>();
    for (const it of items) {
      try {
        const date = await findCaptureDate(it.file);
        if (date && date !== it.date) dates.set(it.id, date);
      } catch {
        // keep fileDate
      }
    }
    if (!dates.size) return;
    this.set({
      items: this.state.items.map((it) => (dates.has(it.id) ? { ...it, date: dates.get(it.id)! } : it)),
    });
  }

  /** Orders files by [sort] from now on (remembered in this browser). */
  setSort(sort: PhotoSort) {
    saveSort(SORT_KEY, sort);
    this.set({ sort });
  }

  /**
   * Queues reading what a file is. Packing does not need it (pack() reports the same info), so a file that a run
   * picked up before its turn here is skipped.
   */
  private inspect(id: number) {
    this.inspector ??= this.worker(0);
    this.inspecting = this.inspecting.then(async () => {
      const item = this.state.items.find((it) => it.id === id);
      if (item?.status !== 'inspecting') return;
      try {
        const info = await this.inspector!.inspect(item.file);
        const now = this.state.items.find((it) => it.id === id);
        if (now?.status === 'inspecting') this.update(id, { status: 'ready', info, onlineOnly: false });
        else if (now && !now.info) this.update(id, { info });
      } catch (e) {
        const message = e instanceof Error ? e.message : String(e);
        if (/DNG SDK|rawboy-full|Failed to fetch|import/i.test(message)) this.set({ engineError: message });
        if (this.state.items.find((it) => it.id === id)?.status === 'inspecting') this.update(id, { status: 'error', error: message, onlineOnly: e instanceof OnlineOnlyError });
      }
    });
  }

  /** Takes files off the list, except those being packed. */
  remove(...ids: number[]) {
    const gone = new Set(ids);
    this.set({ items: this.state.items.filter((it) => !gone.has(it.id) || it.status === 'packing') });
  }

  /** Removes every file in [folder] that is not currently being packed. */
  removeFolder(folder: string | null | undefined) {
    const target = folder ?? undefined;
    this.set({
      items: this.state.items.filter((it) => (it.folder ?? undefined) !== target || it.status === 'packing'),
    });
  }

  /** Drops finished and failed files from the list. */
  clearDone() {
    this.set({ items: this.state.items.filter((it) => it.status !== 'done' && it.status !== 'error') });
  }

  clearAll() {
    if (this.state.running) return;
    this.set({ items: [] });
  }

  /**
   * Packs every file that is ready, still being read, or failed before (on the web also those that are done), writing each DNG as
   * soon as it is done. It does not wait for files to be read: a file not read yet is packed when its turn comes. Resolves with
   * what the run did, or null when nothing was started.
   */
  async start(settings: PackSettings, output: Output): Promise<PackRun | null> {
    if (this.state.running) return null;
    const ids = this.state.items.filter((it) => isPackable(it) || (!this.asApp && it.status === 'done')).map((it) => it.id);
    if (!ids.length) return null;
    this.cancelled = false;
    this.set({ running: true, runIds: [], stopping: false });
    await new Promise<void>((ended) => {
      const lanes = Array.from({ length: settings.filesAtOnce || autoFilesAtOnce() }, (_, i) => i);
      this.run = { settings, output, lanes, atOnce: lanes.length, active: 0, ended };
      this.enqueue(ids);
    });
    this.run = null;
    const inRun = new Set(this.state.runIds);
    const run: PackRun = { done: 0, failed: 0, stopped: false, before: 0, after: 0 };
    for (const it of this.state.items) {
      if (!inRun.has(it.id)) continue;
      if (it.status === 'done') {
        run.done++;
        run.before += it.file.size;
        run.after += it.outSize ?? 0;
      } else if (it.status === 'error') run.failed++;
      else if (it.status === 'waiting') {
        run.stopped = true;
        this.setBack(it);
      }
    }
    this.set({ running: false, runIds: [], stopping: false });
    return run;
  }

  /** Puts files into the run's queue. */
  private enqueue(ids: readonly number[]) {
    const added = new Set(ids);
    this.set({
      items: this.state.items.map((it) => (added.has(it.id) ? { ...it, ...UNPACKED, status: 'waiting' } : it)),
      runIds: [...new Set([...this.state.runIds, ...ids])],
    });
    this.packNext();
  }

  /** Gives free lanes the next files, in the list's order. */
  private packNext() {
    const { run } = this;
    if (!run) return;
    const waiting = this.cancelled ? [] : sortPackItems(this.state.items, this.state.sort).filter((it) => it.status === 'waiting');
    while (waiting.length && run.lanes.length) {
      const threads = threadsPerFile(Math.min(run.atOnce, run.active + waiting.length));
      const lane = run.lanes.shift()!;
      run.active++;
      void this.packOne(waiting.shift()!, lane, threads, run).then(() => {
        run.lanes.unshift(lane);
        run.active--;
        this.packNext();
      });
    }
    if (!run.active) run.ended();
  }

  private async packOne(item: PackItem, lane: number, threads: number, { settings, output }: Run) {
    const stop = new AbortController();
    this.stops.add(stop);
    this.update(item.id, { status: 'packing' });
    try {
      const suffix = settings.nameSuffix ? settingsSuffix(settings) : '';
      const { name, size, info, path, notes } = await this.worker(lane).pack(
        item.file, packOptions(settings, threads), output, (c) => outputName(item.file.name, c, suffix),
        { signal: stop.signal, under: item.under, onProgress: (progress) => this.update(item.id, { progress }) },
      );
      const now = this.state.items.find((it) => it.id === item.id);
      this.update(item.id, { status: 'done', outSize: size, outName: name, outPath: path, notes, result: info, info: now?.info ?? info, onlineOnly: false });
    } catch (e) {
      if ((e as Error | undefined)?.name === 'AbortError') return this.update(item.id, { status: 'waiting', progress: undefined });
      this.update(item.id, { status: 'error', error: e instanceof Error ? e.message : String(e), onlineOnly: e instanceof OnlineOnlyError });
      // A worker that ran out of memory is unusable: start a fresh one for the next file.
      if (/memory|stopped/i.test(String(e))) {
        this.workers[lane]?.terminate();
        this.workers[lane] = this.newEngine();
        if (lane === 0) this.inspector = this.workers[0];
      }
    } finally {
      this.stops.delete(stop);
    }
  }

  /** Lists a file as it was before a run: read, or to be read now as if just added. */
  private setBack(item: PackItem) {
    this.update(item.id, { ...UNPACKED, status: item.info ? 'ready' : 'inspecting' });
    if (!item.info) this.inspect(item.id);
  }

  /** Tries the failed ones among [ids] again: at once while a run goes on. */
  retry(ids: ReadonlySet<number>) {
    this.again(ids, 'error');
  }

  /** Lists packed files as still to be packed: the next run, or the one going on, writes them again under new names. */
  packAgain(ids: ReadonlySet<number>) {
    this.again(ids, 'done');
  }

  private again(ids: ReadonlySet<number>, status: ItemStatus) {
    const items = this.state.items.filter((it) => ids.has(it.id) && it.status === status);
    if (!items.length) return;
    if (this.joins) this.enqueue(items.map((it) => it.id));
    else for (const it of items) this.setBack(it);
  }

  /** Stops the run: files being packed are given up where the engine can, else they are the last. */
  cancel() {
    this.cancelled = true;
    if (this.state.running) this.set({ stopping: true });
    for (const stop of this.stops) stop.abort();
  }
}
