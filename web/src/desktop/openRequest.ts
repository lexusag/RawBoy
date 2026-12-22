import type { FileHost } from '@rawboy/viewer/host';
import type { ImportMode } from '../ui/auto/AutoStore';
import { isRawFileName, PHOTO_ACCEPT } from '../ui/common/files';
import type { TabId } from '../ui/common/tabs';

/** What the app does with paths it is given: "Open with", a drop, a second start, the command line. */
export type OpenAction =
  | { kind: 'pro'; path: string }
  | { kind: 'auto'; paths: string[]; mode?: ImportMode }
  | { kind: 'browser'; folder: string }
  | { kind: 'luts'; paths: string[] };

const LUTS = '.cube';
const MODES: ImportMode[] = ['looks', 'film', 'plain'];

/**
 * [paths] go by the tab on screen, as drops on the website do: with Auto open, photos and folders of photos join its
 * batch; else a folder opens in Browser and the first photo in RawBoy. `.cube` files go to Your LUTs. (A HaldCLUT is a PNG
 * like any other, so it is added in the LUTs tab.)
 *
 * [options] are the Mac's: `--open photo`, `--browse folder-or-photo`, `--auto photos and folders`, `--import-as
 * looks|film|plain` with it.
 */
export async function openActions(files: FileHost, tab: TabId, paths: string[], options: Record<string, string[]>): Promise<OpenAction[]> {
  const actions: OpenAction[] = [];
  const luts = paths.filter((p) => isRawFileName(p, LUTS));
  if (luts.length) actions.push({ kind: 'luts', paths: luts });

  const rest = paths.filter((p) => !luts.includes(p));
  if (tab === 'auto') {
    const photos = await photosIn(files, rest);
    if (photos.length) actions.push({ kind: 'auto', paths: photos });
  } else if (rest.length) {
    const folder = await first(rest, (p) => isFolder(files, p));
    if (folder) actions.push({ kind: 'browser', folder });
    else actions.push({ kind: 'pro', path: rest[0] });
  }

  if (options.open?.length) actions.push({ kind: 'pro', path: options.open[0] });
  if (options.browse?.length) {
    const [path] = options.browse;
    actions.push({ kind: 'browser', folder: (await isFolder(files, path)) ? path : files.paths.parent(path) ?? path });
  }
  if (options.auto) {
    const mode = MODES.find((m) => m === options['import-as']?.[0]);
    actions.push({ kind: 'auto', paths: await photosIn(files, options.auto), mode });
  }
  return actions;
}

const isFolder = async (files: FileHost, path: string) => (await files.stat(path)).kind === 'folder';

async function first(paths: string[], test: (path: string) => Promise<boolean>): Promise<string | null> {
  for (const path of paths) if (await test(path)) return path;
  return null;
}

/** The photos among [paths] and directly in the folders among them. */
async function photosIn(files: FileHost, paths: string[]): Promise<string[]> {
  const photos: string[] = [];
  for (const path of paths) {
    if (!(await isFolder(files, path))) photos.push(path);
    else {
      const inside = (await files.listFolder(path)).filter((e) => e.kind === 'file' && !e.hidden && isRawFileName(e.name, PHOTO_ACCEPT));
      photos.push(...inside.map((e) => files.paths.join(path, e.name)));
    }
  }
  return photos;
}
