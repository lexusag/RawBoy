import { MemoryFileHost } from '@rawboy/viewer/host';
import type { DiskCache, Folder, OutputFile, Platform, RememberedFolder, Reopened } from '../platform';

/** A platform on a disk in memory, for tests of the stores. */
export class MemoryPlatform implements Platform {
  readonly files: MemoryFileHost;
  readonly canPickFolders = true;
  readonly remembered = new Map<RememberedFolder, Folder>();
  /** What the next folder picker answers; null = cancelled. */
  picks: Folder | null = null;
  /** What [reopen] answers instead of opening the remembered folder. */
  refuse: 'denied' | 'unanswered' | null = null;

  constructor(options: { windows?: boolean } = {}) {
    this.files = new MemoryFileHost(options);
  }

  /** Makes the folder [name] at the top, holding [files] (name or subfolder/name → text). */
  async folder(name: string, files: Record<string, string>): Promise<Folder> {
    const { paths, root } = this.files;
    const folder = { path: paths.join(root, name), name };
    await this.files.mkdir(folder.path);
    for (const [file, text] of Object.entries(files)) {
      const parts = file.split('/');
      const path = parts.reduce((p, part) => paths.join(p, part), folder.path);
      await this.files.mkdir(paths.parent(path)!);
      await this.files.writeFileAtomic(path, new TextEncoder().encode(text));
    }
    return folder;
  }

  /** The names in [folder], subfolders with their contents, sorted. */
  async tree(folder: Folder): Promise<string[]> {
    const names: string[] = [];
    for (const e of await this.files.listFolder(folder.path)) {
      if (e.kind === 'file') names.push(e.name);
      else names.push(...(await this.tree({ path: this.files.paths.join(folder.path, e.name), name: e.name })).map((n) => `${e.name}/${n}`));
    }
    return names.sort();
  }

  async text(folder: Folder, name: string): Promise<string> {
    return new TextDecoder().decode(await this.files.readFile(this.files.paths.join(folder.path, name)));
  }

  async pickFolder(): Promise<Folder | null> {
    return this.picks;
  }

  async pickFiles(): Promise<File[]> {
    return [];
  }

  async droppedFolder(): Promise<Folder | null> {
    return null;
  }

  async file(path: string): Promise<File> {
    const { modified } = await this.files.stat(path);
    return new File([await this.files.readFile(path)], this.files.paths.name(path), { lastModified: modified ?? 0 });
  }

  async write(path: string, contents: Blob): Promise<void> {
    await this.files.writeFileAtomic(path, new Uint8Array(await contents.arrayBuffer()));
  }

  async remember(key: RememberedFolder, folder: Folder | null): Promise<void> {
    if (folder) this.remembered.set(key, folder);
    else this.remembered.delete(key);
  }

  async reopen(key: RememberedFolder): Promise<Reopened> {
    const folder = this.remembered.get(key);
    if (!folder) return { result: 'gone', folder: null };
    if (this.refuse === 'denied') return { result: 'denied', folder };
    if (this.refuse) return { result: this.refuse, folder: null };
    return { result: 'opened', folder };
  }

  createOutput(): Promise<OutputFile> {
    throw new Error('not in memory');
  }

  async pickVideoOutput(): Promise<undefined> {
    return undefined;
  }

  async openCache(): Promise<DiskCache | null> {
    const kept = new Map<string, ArrayBuffer>();
    return {
      write: async (name, parts) => void kept.set(name, await new Blob(parts).arrayBuffer()),
      read: async (name) => kept.get(name)!,
      remove: async (name) => void kept.delete(name),
    };
  }
}
