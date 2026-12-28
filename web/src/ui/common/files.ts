import { zipSync } from 'fflate';
import { blobImage, type NewImage } from '../../engine/export/ImageFile';
import { exists, platform, type Folder } from '../../platform/platform';

/** Raw extensions the decoders handle (LibRaw's common ones plus DNG); anything else is still tried when picked. */
export const RAW_ACCEPT = '.dng,.cr2,.cr3,.crw,.nef,.nrw,.arw,.srf,.sr2,.raf,.rw2,.orf,.pef,.srw,.x3f,.3fr,.fff,.iiq,.mos,.mrw,.erf,.kdc,.dcr,.rwl,.raw';

const rawExtensionSet = (accept: string) => new Set(accept.split(',').map((e) => e.trim().toLowerCase()));
const RAW_EXTENSIONS = rawExtensionSet(RAW_ACCEPT);

/** Checks whether a file name ends in one of the raw / DNG extensions. */
export function isRawFileName(name: string, accept = RAW_ACCEPT): boolean {
  const dot = name.lastIndexOf('.');
  if (dot <= 0) return false;
  const ext = name.slice(dot).toLowerCase();
  const set = accept === RAW_ACCEPT ? RAW_EXTENSIONS : rawExtensionSet(accept);
  return set.has(ext);
}

/** RawBoy's and Auto's picker: raws plus JPEG, HEIC, PNG and TIFF (decoded as display sources; HEIC needs Safari). */
export const PHOTO_ACCEPT = `${RAW_ACCEPT},.jpg,.jpeg,.heic,.heif,.png,.tif,.tiff`;

/** Folder inputs with their picker open: kept here so they aren't garbage-collected meanwhile (as BrowserPlatform's). */
const livePickers = new Set<HTMLInputElement>();

/** Asks for photos (or whatever [accept] lists); none when cancelled. */
export const pickFiles = (multiple: boolean, accept = RAW_ACCEPT): Promise<File[]> => platform().pickFiles(multiple, accept);

/** Whether the browser supports picking a folder via an <input> element (webkitdirectory). */
export const canPickFolder = (): boolean =>
  typeof HTMLInputElement !== 'undefined' && 'webkitdirectory' in HTMLInputElement.prototype;

export interface PickFolderResult {
  files: File[];
  skipped: number;
}

/** Opens the folder picker to select files within a folder. */
export function pickFolderFiles(accept = RAW_ACCEPT): Promise<PickFolderResult> {
  return new Promise((resolve) => {
    const input = document.createElement('input');
    input.type = 'file';
    (input as unknown as { webkitdirectory: boolean }).webkitdirectory = true;
    input.multiple = true;
    livePickers.add(input);
    input.onchange = () => {
      livePickers.delete(input);
      const all = Array.from(input.files ?? []);
      const nonHidden = all.filter((f) => !f.name.startsWith('.'));
      const files = accept ? nonHidden.filter((f) => isRawFileName(f.name, accept)) : nonHidden;
      const skipped = nonHidden.length - files.length;
      resolve({ files, skipped });
    };
    input.click();
  });
}

export interface DroppedFilesResult {
  files: { file: File; folder?: string }[];
  skipped: number;
}

/**
 * Reads files from a drop event, traversing directories recursively if folders were dropped.
 * Preserves the relative folder path for items inside directories.
 */
export async function readDroppedFiles(dt: DataTransfer | null, accept = RAW_ACCEPT): Promise<DroppedFilesResult> {
  if (!dt) return { files: [], skipped: 0 };
  const files: { file: File; folder?: string }[] = [];
  let skipped = 0;

  const items = Array.from(dt.items ?? []);
  const entries: FileSystemEntry[] = [];
  for (const item of items) {
    if (item.kind !== 'file') continue;
    const entry = item.webkitGetAsEntry?.();
    if (entry) entries.push(entry);
  }

  const isHidden = (name: string) => name.startsWith('.');
  const isMatch = (name: string) => !accept || isRawFileName(name, accept);

  if (!entries.length) {
    for (const file of Array.from(dt.files ?? [])) {
      if (isHidden(file.name)) continue;
      if (isMatch(file.name)) {
        files.push({ file });
      } else {
        skipped++;
      }
    }
    return { files, skipped };
  }

  async function traverse(entry: FileSystemEntry, path: string): Promise<void> {
    if (isHidden(entry.name)) return;
    if (entry.isFile) {
      if (!isMatch(entry.name)) {
        skipped++;
        return;
      }
      const file = await new Promise<File | null>((res) => {
        (entry as FileSystemFileEntry).file(res, () => res(null));
      });
      if (file && isMatch(file.name)) {
        files.push({ file, folder: path || undefined });
      } else if (file) {
        skipped++;
      }
    } else if (entry.isDirectory) {
      const dirReader = (entry as FileSystemDirectoryEntry).createReader();
      const readAll = async (): Promise<FileSystemEntry[]> => {
        const batch: FileSystemEntry[] = [];
        while (true) {
          const chunk = await new Promise<FileSystemEntry[]>((res) => {
            dirReader.readEntries(res, () => res([]));
          });
          if (!chunk || !chunk.length) break;
          batch.push(...chunk);
        }
        return batch;
      };
      const children = await readAll();
      for (const child of children) {
        await traverse(child, child.isDirectory ? `${path}/${child.name}` : path);
      }
    }
  }

  const seenRoots = new Map<string, number>();
  for (const entry of entries) {
    if (entry.isDirectory) {
      let rootPath = entry.fullPath ? entry.fullPath.replace(/^\//, '') : entry.name;
      const count = (seenRoots.get(rootPath) ?? 0) + 1;
      seenRoots.set(rootPath, count);
      if (count > 1) rootPath = `${rootPath} (${count})`;
      await traverse(entry, rootPath);
    } else {
      await traverse(entry, '');
    }
  }

  return { files, skipped };
}

/** Hands a file to the browser as a download. */
export function saveBlob(name: string, blob: Blob) {
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = name;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 60_000);
}

/**
 * iPhone and iPad Safari (and the home-screen app) put downloads in Files, so exports go through the share sheet
 * there instead, whose Save Image puts them in Photos. iPadOS reports itself as a Mac; touch tells them apart.
 */
export const savesToPhotos = (() => {
  let cached: boolean | undefined;
  return () => (cached ??= (() => {
    if (typeof navigator === 'undefined' || typeof navigator.canShare !== 'function') return false;
    const ios = /iPhone|iPad|iPod/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
    try {
      return ios && navigator.canShare({ files: [new File([''], 'photo.jpg', { type: 'image/jpeg' })] });
    } catch {
      return false;
    }
  })());
})();

/** Exports waiting for the tap that opens the share sheet (SaveToPhotosSheet): iOS only lets a tap open it. */
let pendingExports: File[] | null = null;
const pendingListeners = new Set<() => void>();

export const pendingPhotos = {
  get: () => pendingExports,
  subscribe: (l: () => void) => {
    pendingListeners.add(l);
    return () => pendingListeners.delete(l);
  },
  set(files: File[] | null) {
    pendingExports = files;
    pendingListeners.forEach((l) => l());
  },
};

/**
 * Saves exported photos: on iOS they wait for Save to Photos (pendingPhotos), elsewhere one is a download and
 * several are one ZIP named [zipName].
 */
export async function saveExports(files: { name: string; blob: Blob }[], zipName: string) {
  if (!files.length) return;
  if (savesToPhotos()) {
    pendingPhotos.set([...(pendingExports ?? []), ...files.map((f) => new File([f.blob], f.name, { type: f.blob.type }))]);
    return;
  }
  await downloadExports(files, zipName);
}

/** One file as a download, several as one ZIP. */
export async function downloadExports(files: { name: string; blob: Blob }[], zipName: string) {
  if (files.length === 1) saveBlob(files[0].name, files[0].blob);
  else saveBlob(zipName, await zipFiles(files));
}

/** One ZIP of already-compressed files (stored, not deflated again). */
export async function zipFiles(files: { name: string; blob: Blob }[]): Promise<Blob> {
  const entries: Record<string, [Uint8Array, { level: 0 }]> = {};
  for (const f of files) entries[f.name] = [new Uint8Array(await f.blob.arrayBuffer()), { level: 0 }];
  return new Blob([zipSync(entries)], { type: 'application/zip' });
}

/** Asks for a folder to export into, or null when cancelled or where the browser can't write to folders. */
export const pickOutputFolder = async (): Promise<Folder | null> =>
  (canPickOutputFolder() ? platform().pickFolder('export', { write: true }) : null);

export const canPickOutputFolder = () => platform().canPickFolders;

/** Where exports are written: a folder on this device or in Google Drive. */
export interface OutputFolder {
  name: string;
  /** Writes [blob] under the first free name from [nameFor] (counter 0, 1, ...); returns the name used. */
  write(nameFor: (counter: number) => string, blob: Blob): Promise<string>;
  /** Makes exports that go straight to disk under such a name, several at once too; only where the platform can. */
  image?(nameFor: (counter: number) => string): NewImage<string>;
  /** The folder named [name] inside this one, made if missing (one level; [name] is already clean). */
  child(name: string): Promise<OutputFolder>;
  /** Exports beside the photos: the folder that [photo] goes to, in place of this one. */
  forPhoto?(photo: File): Promise<OutputFolder>;
}

/** [folder], or its subfolder [name] (cleaned by cleanSubfolder; "" = the folder itself). */
export const intoSubfolder = (folder: OutputFolder, name: string): Promise<OutputFolder> =>
  name ? folder.child(name) : Promise.resolve(folder);

/** Exports with [run] into [folder], under the first free name from [nameFor]; returns the name used. */
export const exportInto = async (
  folder: OutputFolder, nameFor: (counter: number) => string, run: <T>(newImage: NewImage<T>) => Promise<T>,
): Promise<string> => (folder.image ? run(folder.image(nameFor)) : folder.write(nameFor, await run(blobImage)));

/** A folder picked on this device as an OutputFolder. */
export const localFolder = (folder: Folder): OutputFolder => ({
  name: folder.name,
  ...(platform().newImage && { image: (nameFor) => platform().newImage!(folder, nameFor) }),
  write: (nameFor, blob) => writeUnique(folder, nameFor, blob),
  child: async (name) => {
    const { files } = platform();
    const path = files.paths.join(folder.path, name);
    await files.mkdir(path);
    return localFolder({ path, name });
  },
});

/** Each photo's own folder, or [subfolder] in it (the Windows app, which knows where photos are; [like]: one of the folders). */
export const besidePhotos = (like: Folder, subfolder: string): OutputFolder => ({
  ...localFolder(like),
  name: 'each photo’s folder',
  forPhoto: (photo) => intoSubfolder(localFolder(platform().folderOf!(photo)!), subfolder),
});

/** The paths [writeUnique] is looking at or writing, in lower case: Windows and macOS tell no names apart by case. */
const beingWritten = new Set<string>();

/**
 * Writes [blob] into [folder] under the first free name from [nameFor] (counter 0, 1, ...), like MediaStoreOutput. Several can write
 * at once: a name one of them has taken is not free for the others, though no file is there yet.
 */
export async function writeUnique(folder: Folder, nameFor: (counter: number) => string, blob: Blob): Promise<string> {
  const { files } = platform();
  for (let counter = 0; counter <= 999; counter++) {
    const name = nameFor(counter);
    const path = files.paths.join(folder.path, name);
    const key = path.toLowerCase();
    if (beingWritten.has(key)) continue;
    beingWritten.add(key);
    try {
      if (await exists(files, path)) continue;
      await platform().write(path, blob);
      return name;
    } finally {
      beingWritten.delete(key);
    }
  }
  throw new Error(`Too many files named ${nameFor(0)}`);
}

/** An ImageData as an object URL (JPEG), for <img> thumbnails. */
export async function imageUrl(image: ImageData): Promise<string> {
  const canvas = new OffscreenCanvas(image.width, image.height);
  canvas.getContext('2d')!.putImageData(image, 0, 0);
  return URL.createObjectURL(await canvas.convertToBlob({ type: 'image/jpeg', quality: 0.9 }));
}
