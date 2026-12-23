import type { CacheKind, FileHost, ShellHost } from '@rawboy/viewer/host';
import { BrowserPlatform } from './BrowserPlatform';
import { PathFile } from './PathFile';
import type { DiskCache, Folder, FolderPurpose, OutputFile, Platform, RememberedFolder, Reopened } from './platform';

const folderKey = (key: RememberedFolder) => `rawboy.desktop.${key}`;

/** The Windows app: files by their paths, with no permission to ask for. */
export class DesktopPlatform implements Platform {
  readonly canPickFolders = true;
  /** Set once the native engine is there. */
  newImage?: Platform['newImage'];

  constructor(readonly files: FileHost, private readonly shell: ShellHost) {}

  /** The folder at [path], called by its name (a drive by its path). */
  folder(path: string): Folder {
    return { path, name: this.files.paths.name(path) || path };
  }

  folderOf(file: File): Folder | null {
    const path = file instanceof PathFile ? this.files.paths.parent(file.path) : null;
    return path == null ? null : this.folder(path);
  }

  async pickFolder(purpose: FolderPurpose): Promise<Folder | null> {
    const path = await (purpose === 'export' ? this.shell.pickSaveFolder() : this.shell.pickFolder());
    return path == null ? null : this.folder(path);
  }

  async pickFiles(multiple: boolean, accept: string): Promise<File[]> {
    // `accept` may name MIME types too, which the Windows dialog doesn't know.
    const extensions = accept.split(',').map((a) => a.trim()).filter((a) => a.startsWith('.')).map((a) => a.slice(1));
    const name = extensions.includes('dng') ? 'Photos' : extensions.map((e) => e.toUpperCase()).join(', ');
    const paths = await this.shell.pickFiles(extensions.length ? [{ name, extensions }] : [], { multiple });
    return Promise.all(paths.map((p) => this.file(p)));
  }

  /** Drops come from the shell, with their paths (src/desktop/openRequest.ts). */
  async droppedFolder(): Promise<Folder | null> {
    return null;
  }

  file(path: string): Promise<File> {
    return PathFile.open(this.files, path);
  }

  async write(path: string, contents: Blob): Promise<void> {
    await this.files.writeFileAtomic(path, new Uint8Array(await contents.arrayBuffer()));
  }

  async downloads(): Promise<Folder | null> {
    const place = (await this.files.places()).find((p) => p.kind === 'downloads');
    return place ? { path: place.path, name: place.name } : null;
  }

  async remember(key: RememberedFolder, folder: Folder | null): Promise<void> {
    if (folder) localStorage.setItem(folderKey(key), folder.path);
    else localStorage.removeItem(folderKey(key));
  }

  async reopen(key: RememberedFolder): Promise<Reopened> {
    const path = localStorage.getItem(folderKey(key));
    if (!path) return { result: 'gone', folder: null };
    const folder = this.folder(path);
    try {
      const { kind } = await this.files.stat(path);
      return kind === 'folder' ? { result: 'opened', folder } : { result: 'gone', folder: null };
    } catch (e) {
      return (e as { code?: string }).code === 'notFound' ? { result: 'gone', folder: null } : { result: 'denied', folder };
    }
  }

  createOutput(): Promise<OutputFile> {
    throw new Error('The Windows app has no video exports yet');
  }

  async pickVideoOutput(): Promise<undefined> {
    return undefined;
  }

  openCache(kind: CacheKind): Promise<DiskCache | null> {
    return new BrowserPlatform().openCache(kind);
  }
}
