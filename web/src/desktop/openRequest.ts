import type { FileHost } from '@rawboy/viewer/host';
import type { ImportMode } from '../ui/auto/AutoStore';
import { isRawFileName, PHOTO_ACCEPT } from '../ui/common/files';
import type { TabId } from '../ui/common/tabs';

/** What the app does with paths it is given: "Open with", a drop, a second start, the command line. */
export type OpenAction =
  | { kind: 'pro'; path: string }
  /** [sidecarOnly]: nothing but what is saved beside the photos, as Browse's As is means it. */
  | { kind: 'auto'; paths: string[]; mode?: ImportMode; sidecarOnly?: boolean; onlineOnly?: number }
  /** A folder, or a photo to show with its folder behind it. */
  | { kind: 'browser'; path: string }
  | { kind: 'pack'; paths: string[] }
  | { kind: 'luts'; paths: string[] };

const LUTS = '.cube';
const MODES: ImportMode[] = ['looks', 'film', 'plain'];

/**
 * [paths] go to [tab]: photos and folders of photos join Auto's batch or Pack's list, the first photo opens in Pro and a folder
 * in Browse, which takes either. Drops go to the tab on screen, whatever Explorer opens to Browse. `.cube` files go to Your LUTs.
 * (A HaldCLUT is a PNG like any other, so it is added in the LUTs tab.)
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
    if (rest.length) actions.push({ kind: 'auto', ...(await photosIn(files, rest)) });
  } else if (tab === 'pack') {
    if (rest.length) actions.push({ kind: 'pack', paths: rest });
  } else if (rest.length) {
    const folder = await first(rest, (p) => isFolder(files, p));
    if (folder != null || tab === 'browser') actions.push({ kind: 'browser', path: folder ?? rest[0] });
    else actions.push({ kind: 'pro', path: rest[0] });
  }

  for (const link of options.link ?? []) {
    const photos = handOff(link);
    if (photos) actions.push({ kind: 'auto', ...(await photosIn(files, photos.paths)), mode: photos.mode, sidecarOnly: photos.mode === 'plain' });
  }
  if (options.open?.length) actions.push({ kind: 'pro', path: options.open[0] });
  if (options.browse?.length) actions.push({ kind: 'browser', path: options.browse[0] });
  if (options.auto) {
    const mode = MODES.find((m) => m === options['import-as']?.[0]);
    actions.push({ kind: 'auto', ...(await photosIn(files, options.auto)), mode });
  }
  return actions;
}

/**
 * RawBoy Viewer's "Send to RawBoy Auto", which the installer registers as `--link`:
 * `rawboy-desktop://auto?as=looks|film|plain&path=<photo or folder>&path=…`. Null for any other link.
 *
 * Any website can open such a link, so only paths on a drive are taken: asking about `\\server\share` would already sign
 * in to that server with the user's Windows account.
 */
export function handOff(link: string): { paths: string[]; mode?: ImportMode } | null {
  if (!URL.canParse(link)) return null;
  const { protocol, host, searchParams } = new URL(link);
  if (protocol !== 'rawboy-desktop:' || host !== 'auto') return null;
  const paths = searchParams.getAll('path').filter((p) => /^[A-Za-z]:[\\/]/.test(p));
  return paths.length ? { paths, mode: MODES.find((m) => m === searchParams.get('as')) } : null;
}

const isFolder = async (files: FileHost, path: string) => (await files.stat(path)).kind === 'folder';

async function first(paths: string[], test: (path: string) => Promise<boolean>): Promise<string | null> {
  for (const path of paths) if (await test(path)) return path;
  return null;
}

/**
 * The photos among [paths] and directly in the folders among them; in a folder, those that are only in the cloud are counted
 * instead: developing them would download them all.
 */
export async function photosIn(files: FileHost, paths: string[]): Promise<{ paths: string[]; onlineOnly?: number }> {
  const photos: string[] = [];
  let onlineOnly = 0;
  const folders = await Promise.all(paths.map((path) => isFolder(files, path)));
  for (const [i, path] of paths.entries()) {
    if (!folders[i]) photos.push(path);
    else {
      const inside = (await files.listFolder(path)).filter((e) => e.kind === 'file' && !e.hidden && isRawFileName(e.name, PHOTO_ACCEPT));
      photos.push(...inside.filter((e) => !e.onlineOnly).map((e) => files.paths.join(path, e.name)));
      onlineOnly += inside.filter((e) => e.onlineOnly).length;
    }
  }
  return { paths: photos, ...(onlineOnly && { onlineOnly }) };
}
