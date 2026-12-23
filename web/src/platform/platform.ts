import type { CacheKind, FileHost } from '@rawboy/viewer/host';
import type { NewImage } from '../engine/export/ImageFile';
import { BrowserPlatform } from './BrowserPlatform';

/** A folder the user chose: its path in [Platform.files], and what to call it. */
export interface Folder {
  path: string;
  name: string;
}

/** Folders RawBoy opens again on later visits. */
export type RememberedFolder = 'browseFolder' | 'lutFolder' | 'exportFolder';

/** Where a folder picker starts; the browser keeps the last place of each. */
export type FolderPurpose = 'browse' | 'export' | 'luts' | 'video-takes' | 'video-export-folder';

/**
 * What became of a remembered folder:
 * - `denied`: it is (or may be) there, but RawBoy has no access; a picker can start in it.
 * - `gone`: moved, renamed, deleted, or never remembered.
 * - `unanswered`: the browser was asked for access and showed no prompt.
 */
export type Reopened = { result: 'opened' | 'denied'; folder: Folder } | { result: 'gone' | 'unanswered'; folder: null };

/** A file that is written piece by piece, in a worker too (video exports). */
export interface OutputFile {
  name: string;
  /** For the worker; goes through `postMessage`. */
  handle: FileSystemFileHandle;
  /** Takes the file away again (a cancelled export leaves an empty one). */
  discard(): Promise<void>;
}

/** Files RawBoy may throw away at any time. `FileHost` never deletes for good, so they have a place of their own. */
export interface DiskCache {
  write(name: string, parts: ArrayBufferView<ArrayBuffer>[]): Promise<void>;
  read(name: string): Promise<ArrayBuffer>;
  /** Does nothing when there is no such file. */
  remove(name: string): Promise<void>;
}

/**
 * Everything RawBoy's pages do with the user's files, in a browser tab or in the Windows app (`DesktopPlatform`).
 * Pages use this instead of File System Access or a desktop API.
 */
export interface Platform {
  /** The files themselves, by path. */
  readonly files: FileHost;

  /** Folders can be picked and written to. Without it (Safari, Firefox) files are picked one by one and saved as downloads. */
  readonly canPickFolders: boolean;
  /** Asks for a folder; null when cancelled. Call it from a click. */
  pickFolder(purpose: FolderPurpose, options: { write: boolean; startIn?: Folder }): Promise<Folder | null>;
  /** Asks for files with the extensions in [accept] (".dng,.cr3"); none when cancelled. Call it from a click. */
  pickFiles(multiple: boolean, accept: string): Promise<File[]>;
  /** The first folder dropped on the page, or null. Call it during the drop event, before anything is awaited. */
  droppedFolder(data: DataTransfer | null): Promise<Folder | null>;

  /** The file as the engine takes it; its contents aren't read until something asks for them. */
  file(path: string): Promise<File>;
  /** Writes a whole file, replacing one of that name. */
  write(path: string, contents: Blob): Promise<void>;

  /** Makes exports that go into [folder] as they are developed, under the first free name from [nameFor] (counter 0, 1, ...). */
  newImage?: (folder: Folder, nameFor: (counter: number) => string) => NewImage<string>;
  /** The folder [file] is in, where files have a place that is known (the Windows app). */
  folderOf?(file: File): Folder | null;
  /** Where files go when no folder is asked for, if the platform doesn't download them. */
  downloads?(): Promise<Folder | null>;

  /** Keeps [folder] for later visits, or forgets the kept one (null). */
  remember(key: RememberedFolder, folder: Folder | null): Promise<void>;
  /** The kept folder, once it is known to be usable. [ask]: may ask the user for access again (call it from a click). */
  reopen(key: RememberedFolder, options: { write: boolean; ask: boolean }): Promise<Reopened>;

  /** Makes a new file in [folder] to be written by a worker. */
  createOutput(folder: Folder, name: string): Promise<OutputFile>;
  /** Asks where to save an MP4. null when cancelled, undefined when this browser can't ask (then it's a download). */
  pickVideoOutput(suggestedName: string): Promise<OutputFile | null | undefined>;

  /** An empty cache for this visit, or null where nothing can be kept on disk. */
  openCache(kind: CacheKind): Promise<DiskCache | null>;
}

let active: Platform | null = null;

export const platform = (): Platform => (active ??= new BrowserPlatform());

/** Puts another platform in place, before anything uses one: tests, later the Windows app. */
export function setPlatform(p: Platform | null) {
  active = p;
}

/** Whether something called [path] is there. */
export async function exists(files: FileHost, path: string): Promise<boolean> {
  try {
    await files.stat(path);
    return true;
  } catch (e) {
    if ((e as { code?: string }).code === 'notFound') return false;
    throw e;
  }
}

/** The text of the file [path] (UTF-8), or null when there is none. */
export async function readText(files: FileHost, path: string): Promise<string | null> {
  try {
    return new TextDecoder().decode(await files.readFile(path));
  } catch (e) {
    if ((e as { code?: string }).code === 'notFound') return null;
    throw e;
  }
}

export const writeText = (files: FileHost, path: string, text: string): Promise<void> =>
  files.writeFileAtomic(path, new TextEncoder().encode(text));
