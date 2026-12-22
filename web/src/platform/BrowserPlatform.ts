import { BrowserFileHost, type CacheKind } from '@rawboy/viewer/host';
import { deleteHandle, loadHandle, saveHandle } from './handles';
import type { DiskCache, Folder, FolderPurpose, OutputFile, Platform, RememberedFolder, Reopened } from './platform';

type Mode = { mode: 'read' | 'readwrite' };

/** File System Access as Chrome and Edge have it; TypeScript's DOM types leave these out. */
interface Pickers {
  showDirectoryPicker?(options: Mode & { id: string; startIn?: FileSystemHandle }): Promise<FileSystemDirectoryHandle>;
  showSaveFilePicker?(options: { id: string; suggestedName: string; types: object[] }): Promise<FileSystemFileHandle>;
}
interface Permissions {
  queryPermission?(mode: Mode): Promise<PermissionState>;
  requestPermission?(mode: Mode): Promise<PermissionState>;
}
type DroppedItem = DataTransferItem & { getAsFileSystemHandle?: () => Promise<FileSystemHandle | null> };

const pickers = () => window as unknown as Pickers;
const errorName = (e: unknown) => (e as Error | null)?.name;

/** How long a permission request may stay unanswered before RawBoy assumes the browser didn't show its prompt (Arc). */
const PROMPT_WAIT_MS = 3000;

/** null when the user closed the picker. */
async function unlessCancelled<T>(picked: Promise<T>): Promise<T | null> {
  try {
    return await picked;
  } catch (e) {
    if (errorName(e) === 'AbortError') return null;
    throw e;
  }
}

/**
 * Opens the file picker. iOS Safari and home-screen PWAs can garbage-collect an input that only a local variable holds
 * once the picker is up, so its change event never fires and "nothing happens" after choosing a photo. The input is
 * therefore attached to the document (hidden) and kept in a module-level set until it reports a choice or a cancel.
 */
const livePickers = new Set<HTMLInputElement>();

/** A tab's files: File System Access where the browser has it (Chrome, Edge), else picked files and downloads. */
export class BrowserPlatform implements Platform {
  readonly files = new BrowserFileHost();

  get canPickFolders(): boolean {
    return 'showDirectoryPicker' in window;
  }

  async pickFolder(purpose: FolderPurpose, { write, startIn }: { write: boolean; startIn?: Folder }): Promise<Folder | null> {
    const { showDirectoryPicker } = pickers();
    if (!showDirectoryPicker) throw new Error('This browser can’t open folders');
    const start = startIn ? { startIn: await this.files.folderHandle(startIn.path) } : {};
    const dir = await unlessCancelled(
      showDirectoryPicker.call(window, { id: `rawboy-${purpose}`, mode: write ? 'readwrite' : 'read', ...start }));
    return dir && this.folder(dir);
  }

  pickFiles(multiple: boolean, accept: string): Promise<File[]> {
    return new Promise((resolve) => {
      const input = document.createElement('input');
      input.type = 'file';
      input.multiple = multiple;
      input.accept = accept;
      input.style.cssText = 'position:fixed;left:-9999px;top:0;width:1px;height:1px;opacity:0;pointer-events:none';
      input.tabIndex = -1;
      const done = () => {
        // Read the files before removing the input: some WebKit versions empty `files` on removal.
        const files = Array.from(input.files ?? []);
        livePickers.delete(input);
        input.remove();
        resolve(files);
      };
      input.addEventListener('change', done);
      input.addEventListener('cancel', done);
      livePickers.add(input);
      document.body.appendChild(input);
      input.click();
    });
  }

  async droppedFolder(data: DataTransfer | null): Promise<Folder | null> {
    // All asked for before the first await: the items are gone after the event.
    const handles = await Promise.all(Array.from(data?.items ?? [], (item: DroppedItem) => item.getAsFileSystemHandle?.()));
    const dir = handles.find((h): h is FileSystemDirectoryHandle => h?.kind === 'directory');
    return dir ? this.folder(dir) : null;
  }

  file(path: string): Promise<File> {
    return this.files.file(path);
  }

  /** Streamed from the blob: an export can be hundreds of MB, which `writeFileAtomic` would need in memory as well. */
  async write(path: string, contents: Blob): Promise<void> {
    const { paths } = this.files;
    const dir = await this.files.folderHandle(paths.parent(path) ?? path);
    const name = paths.name(path);
    const isNew = !(await dir.getFileHandle(name).then(() => true, () => false));
    try {
      const file = await dir.getFileHandle(name, { create: true });
      await contents.stream().pipeTo(await file.createWritable());
    } catch (e) {
      // Making the handle made an empty file.
      if (isNew) await dir.removeEntry(name).catch(() => undefined);
      throw e;
    }
  }

  async remember(key: RememberedFolder, folder: Folder | null): Promise<void> {
    if (folder) await saveHandle(key, await this.files.folderHandle(folder.path));
    else await deleteHandle(key);
  }

  async reopen(key: RememberedFolder, { write, ask }: { write: boolean; ask: boolean }): Promise<Reopened> {
    const dir = await loadHandle<FileSystemDirectoryHandle>(key);
    if (!dir) return { result: 'gone', folder: null };
    const access = await this.access(dir, { mode: write ? 'readwrite' : 'read' }, ask);
    if (access === 'unanswered') return { result: 'unanswered', folder: null };
    if (access === 'denied') return { result: 'denied', folder: await this.folder(dir) };
    try {
      // A handle to a folder that is gone still exists; listing it is what fails (NotFoundError).
      await dir.keys().next();
    } catch (e) {
      const denied = errorName(e) === 'NotAllowedError' || errorName(e) === 'SecurityError';
      return denied ? { result: 'denied', folder: await this.folder(dir) } : { result: 'gone', folder: null };
    }
    return { result: 'opened', folder: await this.folder(dir) };
  }

  async createOutput(folder: Folder, name: string): Promise<OutputFile> {
    const dir = await this.files.folderHandle(folder.path);
    return { name, handle: await dir.getFileHandle(name, { create: true }), discard: () => dir.removeEntry(name) };
  }

  async pickVideoOutput(suggestedName: string): Promise<OutputFile | null | undefined> {
    const { showSaveFilePicker } = pickers();
    if (!showSaveFilePicker) return undefined;
    const types = [{ description: 'MP4 video', accept: { 'video/mp4': ['.mp4'] } }];
    const handle = await unlessCancelled(showSaveFilePicker.call(window, { suggestedName, id: 'rawboy-video-export', types }));
    // The user may have chosen a file to replace, so it isn't ours to take away.
    return handle && { name: handle.name, handle, discard: async () => undefined };
  }

  async openCache(kind: CacheKind): Promise<DiskCache | null> {
    try {
      const storage = await navigator.storage.getDirectory();
      const name = `auto-${kind}`;
      await storage.removeEntry(name, { recursive: true }).catch(() => undefined);
      const dir = await storage.getDirectoryHandle(name, { create: true });
      const probe = await dir.getFileHandle('probe', { create: true });
      await dir.removeEntry('probe');
      return typeof probe.createWritable === 'function' ? diskCache(dir) : null;
    } catch {
      return null;
    }
  }

  private async folder(dir: FileSystemDirectoryHandle): Promise<Folder> {
    // Two folders of one name get different paths, but each keeps its name.
    return { path: await this.files.addFolder(dir), name: dir.name };
  }

  private async access(dir: FileSystemDirectoryHandle, mode: Mode, ask: boolean): Promise<'granted' | 'denied' | 'unanswered'> {
    const handle: Permissions = dir as Permissions;
    try {
      if ((await handle.queryPermission?.(mode)) === 'granted') return 'granted';
      if (!ask) return 'denied';
      // A browser that doesn't show its prompt never answers: stop waiting.
      const unanswered = new Promise<'unanswered'>((resolve) => setTimeout(() => resolve('unanswered'), PROMPT_WAIT_MS));
      const answer = await Promise.race([handle.requestPermission?.(mode) ?? Promise.resolve('granted' as const), unanswered]);
      return answer === 'prompt' ? 'denied' : answer;
    } catch {
      return 'denied';
    }
  }
}

const diskCache = (dir: FileSystemDirectoryHandle): DiskCache => ({
  async write(name, parts) {
    try {
      const w = await (await dir.getFileHandle(name, { create: true })).createWritable();
      for (const part of parts) await w.write(part);
      await w.close();
    } catch (e) {
      await dir.removeEntry(name).catch(() => undefined);
      throw e;
    }
  },
  read: async (name) => (await (await dir.getFileHandle(name)).getFile()).arrayBuffer(),
  remove: (name) => dir.removeEntry(name).catch(() => undefined),
});
