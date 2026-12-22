import type { FileHost } from '@rawboy/viewer/host';
import type { PickedRaws } from '../packer/PackerApp';
import { PathFile } from '../platform/PathFile';
import { isRawFileName } from '../ui/common/files';

/**
 * The raws among [paths] and in the folders among them, however deep, each with the folder it is in. Hidden ones are passed over,
 * and so are placeholders of a cloud sync folder: reading them would download them.
 */
export async function rawsIn(files: FileHost, paths: string[]): Promise<PickedRaws> {
  const found: { file: File; folder: string }[] = [];
  let skipped = 0;
  let onlineOnly = 0;
  const take = async (path: string, folder: string, isOnlineOnly: boolean) => {
    if (!isRawFileName(files.paths.name(path))) skipped++;
    else if (isOnlineOnly) onlineOnly++;
    else found.push({ file: await PathFile.open(files, path), folder });
  };
  const walk = async (folder: string) => {
    const entries = (await files.listFolder(folder)).filter((e) => !e.hidden);
    for (const e of entries) if (e.kind === 'file') await take(files.paths.join(folder, e.name), folder, e.onlineOnly);
    for (const e of entries) if (e.kind === 'folder') await walk(files.paths.join(folder, e.name));
  };
  for (const path of paths) {
    const { kind, onlineOnly: placeholder } = await files.stat(path);
    if (kind === 'folder') await walk(path);
    else await take(path, files.paths.parent(path) ?? path, placeholder);
  }
  return { files: found, skipped, onlineOnly };
}
