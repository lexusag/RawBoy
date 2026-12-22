import type { LutData, LutEntry } from './LutData';
import { loadLut } from './LutLoader';
import { RetiredLooks } from '../auto/looks/RetiredLooks';
import { platform, type Folder } from '../../platform/platform';

/**
 * Finds LUTs (port of LutRepository.kt): bundled ones from <repo>/luts, and the user's own from files or a folder
 * they pick. Ids match Android's for bundled LUTs ("asset:luts/<file>"), so looks and carried-over edits agree.
 */
const ASSET_PREFIX = 'asset:';
const USER_PREFIX = 'user:';
const EXTENSIONS = ['cube', 'png'];

const bundledUrls = import.meta.glob('../../../../luts/*.{png,cube,PNG,CUBE}', { query: '?url', import: 'default', eager: true }) as Record<string, string>;

const fileNameOf = (path: string) => path.substring(path.lastIndexOf('/') + 1);
const displayName = (fileName: string) => {
  const dot = fileName.lastIndexOf('.');
  return (dot > 0 ? fileName.substring(0, dot) : fileName).trim();
};
const isLut = (name: string) => EXTENSIONS.includes(name.substring(name.lastIndexOf('.') + 1).toLowerCase());
const byName = (a: LutEntry, b: LutEntry) => a.name.toLowerCase().localeCompare(b.name.toLowerCase());

const bundledById = new Map<string, string>();
for (const [path, url] of Object.entries(bundledUrls)) bundledById.set(`${ASSET_PREFIX}luts/${fileNameOf(path)}`, url);

/** User LUT files by id (this session, plus the remembered folder when the browser supports it). */
const userFiles = new Map<string, File>();
const listeners = new Set<() => void>();
let folderName: string | null = null;

export interface LutLibrary {
  bundled: LutEntry[];
  user: LutEntry[];
  /** Name of the picked LUT folder, if any. */
  folder: string | null;
}

let library: LutLibrary = { bundled: bundledEntries(), user: [], folder: null };

function bundledEntries(): LutEntry[] {
  return [...bundledById.keys()].map((id) => ({ id, name: displayName(fileNameOf(id)), bundled: true })).sort(byName);
}

function publish() {
  library = {
    bundled: library.bundled,
    user: [...userFiles.entries()].map(([id, f]) => ({ id, name: displayName(f.name), bundled: false })).sort(byName),
    folder: folderName,
  };
  for (const l of listeners) l();
}

export const LutRepository = {
  library: () => library,

  subscribe(listener: () => void): () => void {
    listeners.add(listener);
    return () => listeners.delete(listener);
  },

  /** Adds LUT files the user picked or dropped. */
  addFiles(files: Iterable<File>) {
    for (const f of files) if (isLut(f.name)) userFiles.set(`${USER_PREFIX}${f.name}`, f);
    publish();
  },

  /** Picks a LUT folder where the browser can; remembered across visits where the browser allows it. */
  async chooseFolder(): Promise<boolean> {
    const folder = await platform().pickFolder('luts', { write: false });
    if (!folder) return false;
    await scanFolder(folder);
    await platform().remember('lutFolder', folder);
    return true;
  },

  /** Rescans the remembered folder, if permission is still granted (called when the LUTs tab opens). */
  async rescan() {
    const { result, folder } = await platform().reopen('lutFolder', { write: false, ask: false });
    if (result === 'opened') await scanFolder(folder);
  },

  async open(id: string): Promise<Blob> {
    const url = bundledById.get(RetiredLooks.lut(id));
    if (url) {
      const res = await fetch(url);
      if (!res.ok) throw new Error(`Cannot load LUT (${res.status})`);
      return res.blob();
    }
    const file = userFiles.get(id);
    if (file) return file;
    throw new Error(`Unknown LUT ${id}`);
  },
};

async function scanFolder(folder: Folder) {
  const { files } = platform();
  const found = (await files.listFolder(folder.path)).filter((entry) => entry.kind === 'file' && isLut(entry.name));
  const luts = await Promise.all(found.map(async ({ name }) => [name, await platform().file(files.paths.join(folder.path, name))] as const));
  for (const id of [...userFiles.keys()]) if (id.startsWith(`${USER_PREFIX}folder/`)) userFiles.delete(id);
  for (const [name, lut] of luts) userFiles.set(`${USER_PREFIX}folder/${name}`, lut);
  folderName = folder.name;
  publish();
}

/** Recently used LUTs, shared by every session, with in-flight loads deduplicated (see CLAUDE.md: LUT loading). */
const CACHE_SIZE = 6;
const cache = new Map<string, Promise<LutData>>();

export function loadLutCached(id: string): Promise<LutData> {
  const hit = cache.get(id);
  if (hit) {
    cache.delete(id);
    cache.set(id, hit); // most recent last
    return hit;
  }
  const load = LutRepository.open(id).then((blob) => loadLut(id, blob));
  cache.set(id, load);
  load.catch(() => cache.delete(id));
  while (cache.size > CACHE_SIZE) cache.delete(cache.keys().next().value!);
  return load;
}
