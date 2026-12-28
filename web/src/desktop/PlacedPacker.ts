import type { FileHost } from '@rawboy/viewer/host';
import { cleanSubfolder } from '../engine/export/Subfolder';
import { OnlineOnlyError, type Output, type Packed, type PackerEngine, type PackRunning } from '../packer/PackerEngine';
import type { PackInfo, PackOptions } from '../packer/protocol';
import { PathFile } from '../platform/PathFile';
import type { Folder } from '../platform/platform';

type Placed = Extract<Output, { kind: 'placed' }>;

/**
 * A packer that knows where files are (port of the Mac's PackerModel.packOne): each DNG goes beside its raw or into a folder with
 * the raws' own folders in it, the sidecar goes with it, and the raw into the Recycle Bin if asked. Placeholders of a cloud sync
 * folder are never read, for that would download them.
 */
export class PlacedPacker implements PackerEngine {
  constructor(private readonly engine: PackerEngine, private readonly files: FileHost) {}

  get ready() {
    return this.engine.ready;
  }

  async inspect(file: File): Promise<PackInfo> {
    await this.mustBeHere(pathOf(file));
    return this.engine.inspect(file);
  }

  async pack(file: File, options: PackOptions, output: Output, nameFor: (counter: number) => string, running: PackRunning = {}): Promise<Packed> {
    if (output.kind !== 'placed') return this.engine.pack(file, options, output, nameFor, running);
    const source = pathOf(file);
    await this.mustBeHere(source);
    running.signal?.throwIfAborted();
    const folder = await this.folderFor(source, output, running.under);
    running.signal?.throwIfAborted();
    const packed = await this.engine.pack(file, options, { kind: 'folder', folder }, nameFor, running);
    const path = this.files.paths.join(folder.path, packed.name);
    const dng = await PathFile.open(this.files, path).catch(() => undefined);
    const notes = [output.copySidecars && (await this.copySidecar(source, path))];
    let recycled = false;
    if (output.recycleSources) {
      const problem = await this.recycle(source, packed.size > 0 && dng?.size === packed.size, running.signal);
      recycled = problem == null;
      notes.push(problem);
    }
    return { ...packed, path, dng, recycled, notes: notes.filter((n): n is string => !!n) };
  }

  terminate() {
    this.engine.terminate();
  }

  private async mustBeHere(path: string) {
    if ((await this.files.stat(path)).onlineOnly) throw new OnlineOnlyError();
  }

  /** Where the DNG of [source] goes, made if it isn't there. */
  private async folderFor(source: string, { root, subfolder }: Placed, under: readonly string[] = []): Promise<Folder> {
    const { paths } = this.files;
    const sub = cleanSubfolder(subfolder);
    const names = [...(root == null ? [] : under), ...(sub ? [sub] : [])];
    const path = names.reduce((folder, name) => paths.join(folder, name), root ?? paths.parent(source)!);
    await this.files.mkdir(path);
    return { path, name: paths.name(path) };
  }

  /** Copies NAME.xmp, else NAME.EXT.xmp, to beside [dng]; a sidecar that is there stays. Returns what the user should know. */
  private async copySidecar(source: string, dng: string): Promise<string | null> {
    for (const sidecar of [withoutType(source), source].map((name) => `${name}.xmp`)) {
      try {
        const { kind, onlineOnly } = await this.files.stat(sidecar);
        if (kind !== 'file') continue;
        if (onlineOnly) return 'its sidecar is only in the cloud and wasn’t copied';
        await this.files.copy(sidecar, `${withoutType(dng)}.xmp`);
        return null;
      } catch (e) {
        const { code } = e as { code?: string };
        if (code === 'exists') return null;
        if (code !== 'notFound') return `its sidecar wasn’t copied: ${reasonOf(e)}`;
      }
    }
    return null;
  }

  /** Moves [source] into the Recycle Bin, but only if its DNG is whole on the disk ([isSafe]) and nobody pressed Stop meanwhile. */
  private async recycle(source: string, isSafe: boolean, signal?: AbortSignal): Promise<string | null> {
    if (!isSafe) return 'the raw stayed: its DNG couldn’t be checked';
    if (signal?.aborted) return 'the raw stayed: packing was stopped';
    try {
      const { failed: [failed] } = await this.files.recycle([source]);
      if (!failed) return null;
      return (failed.error as { code?: string }).code === 'noRecycleBin' ? 'the raw stayed: there is no Recycle Bin here' : `the raw stayed: ${failed.error.message}`;
    } catch (e) {
      return `the raw stayed: ${reasonOf(e)}`;
    }
  }
}

const reasonOf = (e: unknown) => (e instanceof Error ? e.message : String(e));

/** [path] without the ending of its last part. */
const withoutType = (path: string) => path.replace(/\.[^.\\/]*$/, '');

export function pathOf(file: File): string {
  if (file instanceof PathFile) return file.path;
  throw new Error(`${file.name} is not a file on disk`);
}
