import { TauriFileHost, TauriShellHost } from '@rawboy/viewer/host-tauri';
import { DesktopPlatform } from '../platform/DesktopPlatform';
import { setPlatform } from '../platform/platform';

// Imported before App, whose stores use the platform as they are made.
export const shell = new TauriShellHost();
export const platform = new DesktopPlatform(new TauriFileHost(), shell);
setPlatform(platform);
