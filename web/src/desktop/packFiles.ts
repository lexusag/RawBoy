import type { FileHost } from '@rawboy/viewer/host';
import type { PickedRaws } from '../packer/PackerApp';
import { PathFile } from '../platform/PathFile';
import { isRawFileName } from '../ui/common/files';

/**
 * The raws among [paths] and in the folders among them, however deep, each with the folder it is in and, for an output that keeps
 * the folders, their names from the given one on. Hidden ones are passed over. Nothing is read: placeholders of a cloud sync
 * folder are only marked, for reading them would download them.
 */
export async function rawsIn(files: FileHost, paths: string[]): Promise<PickedRaws> {
  const found: PickedRaws['files'] = [];
  let skipped = 0;
  const take = async (path: string, folder: string, under: string[], onlineOnly: boolean) => {
    if (!isRawFileName(files.paths.name(path))) skipped++;
    else found.push({ file: await PathFile.open(files, path), folder, under, onlineOnly });
  };
  const walk = async (folder: string, under: string[]) => {
    const entries = (await files.listFolder(folder)).filter((e) => !e.hidden);
    for (const e of entries) if (e.kind === 'file') await take(files.paths.join(folder, e.name), folder, under, e.onlineOnly);
    for (const e of entries) if (e.kind === 'folder') await walk(files.paths.join(folder, e.name), [...under, e.name]);
  };
  for (const path of paths) {
    const { kind, onlineOnly } = await files.stat(path);
    const parent = files.paths.parent(path);
    // A whole drive has no name for a folder.
    if (kind === 'folder') await walk(path, parent == null ? [] : [files.paths.name(path)]);
    else await take(path, parent!, [], onlineOnly);
  }
  return { files: found, skipped };
}
