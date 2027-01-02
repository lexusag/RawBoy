import { TauriCrashReports, TauriFileHost, TauriShellHost } from '@rawboy/viewer/host-tauri';
import { DesktopPlatform } from '../platform/DesktopPlatform';
import { noteLowMemory } from '../engine/util/lowMemory';
import { commandsFor, hotkeys } from '../hotkeys/Hotkeys';
import { setPlatform } from '../platform/platform';
import { RawWorker, setRawWorker } from '../engine/raw/RawWorker';
import { setAiHost } from '../engine/retouch/AiHost';
import { PackerStore } from '../packer/PackerStore';
import { compareAi } from './compareAi';
import { compareDecoders } from './compareDecoders';
import { compareExports, comparePacked } from './compareExports';
import { NativeAi } from './NativeAi';
import { interfaceSize, setInterfaceSize } from './interfaceSize';
import { NativeDecoder } from './NativeDecoder';
import { nativeImage } from './NativeImages';
import { packerEngine } from './NativePacker';

/** What went wrong, for a report the user can hand on. */
export const crashes = new TauriCrashReports();
crashes.catchErrors();
// Imported before App, whose stores use the platform as they are made.
export const shell = new TauriShellHost();
export const platform = new DesktopPlatform(new TauriFileHost(), shell);
setPlatform(platform);
hotkeys.useCommands(commandsFor('win'));
shell.onLowMemory(noteLowMemory);
// Before anything is drawn. WebView2 starts at 100 % every time.
if (interfaceSize() !== 1) void setInterfaceSize(interfaceSize());

/** 'off' does everything in the page, to tell whether a problem is the native engine's. */
export const NATIVE_ENGINE_KEY = 'rawboy.desktop.nativeEngine';
let nativeEngine = Promise.resolve(false);
if (localStorage.getItem(NATIVE_ENGINE_KEY) !== 'off') {
  const decoder = new NativeDecoder(() => new RawWorker());
  setRawWorker(decoder);
  setAiHost(new NativeAi());
  nativeEngine = decoder.ready.then(({ native }) => native ?? false, () => false);
  void nativeEngine.then((native) => {
    if (native) platform.newImage = (folder, nameFor) => nativeImage(platform.files, folder, nameFor);
  });
}

export const packer = new PackerStore(() => packerEngine(nativeEngine, platform), true);

// For the console and windows/tools/smoke.mjs: await rawboyCompareDecoders('C:\\Photos\\IMG_1.CR3'); the last two write files into a folder
Object.assign(globalThis, {
  rawboyCompareDecoders: (path: string) => compareDecoders(platform, path),
  rawboyCompareAi: (path: string) => compareAi(platform, path),
  rawboyCompareExports: (path: string, folder: string) => compareExports(platform, path, platform.folder(folder)),
  rawboyComparePacked: (path: string, folder: string) => comparePacked(platform, path, platform.folder(folder)),
});
