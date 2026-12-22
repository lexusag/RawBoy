import type { Output, Packed, PackerEngine } from '../packer/PackerEngine';
import type { PackInfo, PackOptions } from '../packer/protocol';
import { PathFile } from '../platform/PathFile';
import type { Platform } from '../platform/platform';
import { keep, type Written } from './NativeImages';
import { call } from './photos';

/** RawBoy Packer on the native engine: it reads each file itself and writes the DNG straight into its folder. */
export class NativePacker implements PackerEngine {
  readonly ready = call<{ dngSdk: boolean }>('engine').then(({ dngSdk }) => {
    if (!dngSdk) throw new Error('This build has no Adobe DNG SDK');
    return { dngSdk, threads: true };
  });

  constructor(private readonly platform: Platform) {}

  async inspect(file: File): Promise<PackInfo> {
    await this.ready;
    return call('inspect_raw', { path: pathOf(file) });
  }

  async pack(file: File, options: PackOptions, output: Output, nameFor: (counter: number) => string): Promise<Packed> {
    await this.ready;
    const folder = output.kind === 'folder' ? output.folder : await this.platform.downloads?.();
    if (!folder) throw new Error('There is no Downloads folder');
    const { size, info, ...written } = await call<Written & Omit<Packed, 'name'>>('pack_raw', { path: pathOf(file), folder: folder.path, options });
    try {
      return { name: await keep(this.platform.files, folder, nameFor, written), size, info };
    } catch (e) {
      await call('drop_file', { file: written.file });
      throw e;
    }
  }

  terminate() {}
}

function pathOf(file: File): string {
  if (file instanceof PathFile) return file.path;
  throw new Error(`${file.name} is not a file on disk`);
}
