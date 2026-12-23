import { useEffect } from 'react';
import { LocalStorageSettings, type CrashReports, type ShellHost } from '@rawboy/viewer/host';
import { TauriPictures } from '@rawboy/viewer/host-tauri';
import { AppModel, BrowserRoot, type HelpSection, type PhotoHandOff } from '@rawboy/viewer/ui';
import type { DesktopPlatform } from '../platform/DesktopPlatform';
import { AppSwitcher } from '../ui/common/AppNav';
import { sharedBuffers } from './photos';
import { RawPictures } from './RawPictures';

/** Mode › Full-Screen Viewer in Browse; the Mac app's name for it. */
const IMMERSIVE = 'viewer.immersive';

/** Photos over the whole display, as in RawBoy Viewer, or in the app's window. */
export const isImmersive = (browse: AppModel) => browse.hosts.settings.bool(IMMERSIVE);

const optionsOf = (immersive: boolean) => ({ viewerInHostWindow: !immersive });

/** The other way from the next photo on. */
export function toggleImmersive(browse: AppModel): void {
  const immersive = !isImmersive(browse);
  browse.hosts.settings.set(IMMERSIVE, immersive);
  browse.options = { ...browse.options, ...optionsOf(immersive) };
}

/** Browse mode's model: RawBoy Viewer, with Pro and Auto beside it and RawBoy's own decoder. */
export function browseModel(
  { shell, platform, handOff, crashes, version, help }:
  { shell: ShellHost; crashes: CrashReports; platform: DesktopPlatform; handOff: PhotoHandOff; version: string; help: readonly HelpSection[] },
): AppModel {
  const settings = new LocalStorageSettings('desktop.browse.');
  const pictures = new TauriPictures(sharedBuffers());
  const raws = new RawPictures((path) => platform.file(path));
  return new AppModel({ files: platform.files, pictures, settings, shell, raws, handOff, crashes, version, help }, optionsOf(settings.bool(IMMERSIVE)));
}

/** Browse mode. [isShown]: it is the mode on screen; [isActive]: and nothing of RawBoy's is over it. */
export function BrowsePage({ browse, isShown, isActive }: { browse: AppModel; isShown: boolean; isActive: boolean }) {
  useEffect(() => {
    // Pro and Auto need the processor and the memory for themselves.
    if (browse.hosts.raws instanceof RawPictures) browse.hosts.raws.queue.isPaused = !isShown;
    if (isShown) return;
    if (browse.fillsScreen) browse.closeViews();
    browse.images.clear();
    // Pro and Auto write into the same sidecars.
    void browse.culling.finishWrites();
  }, [browse, isShown]);

  // Set after the browser's own keys, which come first: Ctrl+F goes to its search field, and is never the page's.
  useEffect(() => {
    if (!isActive) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.defaultPrevented || !e.ctrlKey || e.altKey || e.shiftKey) return;
      if (e.code === 'KeyF') e.preventDefault();
      else if (e.code === 'Enter' && !e.repeat && !browse.isAsking) {
        e.preventDefault();
        void browse.actions.openInEditor();
      }
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [browse, isActive]);

  return (
    <div className="browse-mode">
      <header className="toolbar"><AppSwitcher /></header>
      <div className="browse-space"><BrowserRoot app={browse} isActive={isActive} /></div>
    </div>
  );
}
