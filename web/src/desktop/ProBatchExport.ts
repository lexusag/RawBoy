import type { DevelopParams } from '../engine/develop/DevelopParams';
import { effectiveParams } from '../engine/develop/EditSections';
import { EXTENSIONS, ExportSettingsStore, baseNameOf, fileName, type ExportSettings } from '../engine/export/ExportSettings';
import { PhotoSession } from '../engine/session/PhotoSession';
import type { DesktopPlatform } from '../platform/DesktopPlatform';
import { PathFile } from '../platform/PathFile';
import type { Folder } from '../platform/platform';
import type { BatchState } from '../ui/common/BatchProgress';
import { exportInto, intoSubfolder, localFolder, type OutputFolder } from '../ui/common/files';
import type { PickedPhotos } from '../ui/pro/ProApp';
import type { ProStore } from '../ui/pro/ProStore';
import type { Filmstrip } from './Filmstrip';

type Pro = Pick<ProStore, 'file' | 'editsOf' | 'keptByExport' | 'showMessage'>;
type Strip = Pick<Filmstrip, 'batch' | 'subscribe'>;

/** Develops [file] with its edits into [folder]. */
export type ExportPhoto = (
  file: File, edits: (defaults: DevelopParams, orientation: number) => DevelopParams, settings: ExportSettings, folder: OutputFolder, onProgress: (f: number) => void,
) => Promise<void>;

/**
 * Exports the photos picked in the strip one after another, each with its own edits (port of the Mac's
 * ProBatchExport.swift). The photo open in Pro stays there and can be worked on meanwhile; it goes with its edits as they
 * stand when its turn comes. A failure skips to the next photo, and Stop ends it after the one being exported.
 */
export class ProBatchExport implements PickedPhotos {
  progress: BatchState | null = null;
  private readonly listeners = new Set<() => void>();

  constructor(
    private readonly pro: Pro, private readonly strip: Strip, private readonly platform: Pick<DesktopPlatform, 'files' | 'folderOf'>,
    private readonly exportPhoto: ExportPhoto = exportOnItsOwn,
  ) {}

  get count() {
    return this.strip.batch.length;
  }

  get exporting() {
    return this.progress != null;
  }

  subscribe = (l: () => void) => {
    this.listeners.add(l);
    const stop = this.strip.subscribe(l);
    return () => {
      this.listeners.delete(l);
      stop();
    };
  };

  private set(progress: BatchState | null) {
    this.progress = progress;
    for (const l of this.listeners) l();
  }

  stop = () => {
    if (this.progress) this.set({ ...this.progress, stopping: true });
  };

  export(settings: ExportSettings, folder: Folder | null, subfolder: string) {
    void this.run(settings, folder, subfolder);
  }

  async run(settings: ExportSettings, folder: Folder | null, subfolder: string): Promise<void> {
    const paths = this.strip.batch;
    if (this.progress || !paths.length) return;
    ExportSettingsStore.save(settings);
    this.set({ done: 0, total: paths.length, current: 0, startedAt: Date.now() });
    const errors: string[] = [];
    let done = 0;
    for (const path of paths) {
      if (this.progress!.stopping) break;
      try {
        await this.exportOne(path, { ...settings, frameNumber: done + 1 }, folder, subfolder);
      } catch (e) {
        errors.push(`${this.platform.files.paths.name(path)}: ${e instanceof Error ? e.message : String(e)}`);
      }
      this.set({ ...this.progress!, done: ++done, current: 0 });
    }
    const saved = done - errors.length;
    const place = [folder?.name ?? 'each photo’s folder', subfolder].filter(Boolean).join(' › ');
    this.pro.showMessage(
      `${done < paths.length ? 'Stopped · ' : ''}Saved ${saved} ${saved === 1 ? 'photo' : 'photos'} to ${place}${errors.length ? ` · ${errors.length} failed (${errors[0]})` : ''}`,
    );
    this.set(null);
  }

  private async exportOne(path: string, settings: ExportSettings, folder: Folder | null, subfolder: string) {
    const { files } = this.platform;
    const file = await PathFile.open(files, path);
    const open = this.pro.file instanceof PathFile && files.paths.same(this.pro.file.path, path);
    const edits = await this.pro.editsOf(file, open);
    const target = await intoSubfolder(localFolder(folder ?? this.platform.folderOf(file)!), subfolder);
    let developed: DevelopParams | null = null;
    await this.exportPhoto(
      file, (d, orientation) => (developed = edits(d, orientation)), settings, target, (f) => this.set({ ...this.progress!, current: f }),
    );
    if (open && developed) this.pro.keptByExport(developed);
  }
}

/** In a session of its own, as the editor's export does it, but for a Lensfun profile, which is no part of the edits. */
const exportOnItsOwn: ExportPhoto = async (file, edits, settings, folder, onProgress) => {
  let problem: string | null = null;
  const session = new PhotoSession((m) => (problem ??= m));
  try {
    const opened = await session.open(file, (d) => effectiveParams(edits(d, session.state.lensInfo?.orientation ?? 1), d));
    let { params } = opened;
    // As in the editor: an estimated depth map brings its own focus, unless one was chosen.
    session.onDepthEstimated = (focus) => {
      if (params.depthFocus === opened.defaults.depthFocus) params = { ...params, depthFocus: focus };
    };
    await session.settled();
    // The editor says so and goes on; a file without its retouching would go unnoticed here.
    if (problem) throw new Error(problem);
    await exportInto(
      folder, (counter) => fileName(baseNameOf(file.name), EXTENSIONS[settings.format], counter, { suffix: 'rawboy' }),
      (newImage) => session.export(params, opened.defaults, settings, onProgress, newImage),
    );
  } finally {
    session.close();
  }
};
