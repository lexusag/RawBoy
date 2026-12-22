import { TauriFileHost, TauriShellHost } from '@rawboy/viewer/host-tauri';
import { DesktopPlatform } from '../platform/DesktopPlatform';
import { setPlatform } from '../platform/platform';
import { rawWorker, setRawWorker } from '../engine/raw/RawWorker';
import { compareDecoders } from './compareDecoders';
import { NativeDecoder } from './NativeDecoder';

// Imported before App, whose stores use the platform as they are made.
export const shell = new TauriShellHost();
export const platform = new DesktopPlatform(new TauriFileHost(), shell);
setPlatform(platform);

/** Photos decode in WebAssembly until the native engine does everything the worker does (WN.4 of docs/windows-port.md). */
export const NATIVE_ENGINE_KEY = 'rawboy.desktop.nativeEngine';
if (localStorage.getItem(NATIVE_ENGINE_KEY) === 'on') setRawWorker(new NativeDecoder(rawWorker()));

// For the console and windows/tools/smoke.mjs: await rawboyCompareDecoders('C:\\Photos\\IMG_1.CR3')
Object.assign(globalThis, { rawboyCompareDecoders: (path: string) => compareDecoders(platform, path) });
